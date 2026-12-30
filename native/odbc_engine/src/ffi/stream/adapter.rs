//! Stream FFI adapter logic — keeps `mod.rs` validate→delegate→return.

use super::super::global::*;
use super::helpers::{parse_stream_sql, resolve_chunk_size, resolve_fetch_size};
use crate::engine::streaming::StreamingExecutor;
use crate::engine::{ResultEncoding, StreamState};
use crate::error::OdbcError;
use crate::ffi::state;
use std::os::raw::c_char;
use std::sync::Arc;

/// Validates a wire `result_encoding` code; records a connection error on failure.
pub(crate) fn parse_result_encoding(conn_id: u32, result_encoding: u32) -> Option<ResultEncoding> {
    match ResultEncoding::from_wire(result_encoding) {
        Some(encoding) => Some(encoding),
        None => {
            let mut gs = try_lock_global_state()?;
            set_connection_error(
                &mut gs,
                conn_id,
                format!("Invalid result_encoding: {result_encoding}"),
            );
            None
        }
    }
}

/// Buffer-mode streaming (`odbc_stream_start`).
pub(crate) fn stream_start(conn_id: u32, sql: *const c_char, chunk_size: u32) -> u32 {
    let Some(sql_str) = parse_stream_sql(conn_id, sql) else {
        return 0;
    };

    let chunk_size = resolve_chunk_size(chunk_size);
    let spill_threshold_mb = std::env::var("ODBC_STREAM_SPILL_THRESHOLD_MB")
        .ok()
        .and_then(|s| s.parse::<usize>().ok())
        .filter(|&t| t > 0);

    let Some(mut state) = try_lock_global_state() else {
        return 0;
    };
    state::ffi_audit_logger().log_query(conn_id, &sql_str);
    let mut target = match take_runnable_connection(&mut state, conn_id) {
        Ok(target) => target,
        Err(e) => {
            set_connection_structured_error(&mut state, conn_id, e.to_structured());
            return 0;
        }
    };
    drop(state);

    let executor = StreamingExecutor::new(chunk_size);
    let stream_state = match &mut target {
        RunnableConnection::Regular(conn_arc) => {
            let conn_guard = match conn_arc.lock() {
                Ok(g) => g,
                Err(_) => {
                    let Some(mut state) = try_lock_global_state() else {
                        return 0;
                    };
                    set_connection_error(
                        &mut state,
                        conn_id,
                        "Failed to lock connection".to_string(),
                    );
                    return 0;
                }
            };
            let _numeric = conn_guard.numeric_scope();
            conn_guard.checked_connection().and_then(|conn| {
                if let Some(threshold) = spill_threshold_mb {
                    executor.execute_streaming_with_spill(conn, &sql_str, Some(threshold))
                } else {
                    executor
                        .execute_streaming(conn, &sql_str)
                        .map(StreamState::InMemory)
                }
            })
        }
        RunnableConnection::Pooled { pooled, .. } => match pooled.lock() {
            Ok(conn_guard) => conn_guard.checked_connection().and_then(|conn| {
                if let Some(threshold) = spill_threshold_mb {
                    executor.execute_streaming_with_spill(conn, &sql_str, Some(threshold))
                } else {
                    executor
                        .execute_streaming(conn, &sql_str)
                        .map(StreamState::InMemory)
                }
            }),
            Err(_) => Err(OdbcError::InternalError(
                "Failed to lock pooled connection".to_string(),
            )),
        },
    };

    let Some(mut state) = try_lock_global_state() else {
        return 0;
    };
    restore_pooled_connection(&mut state, conn_id, target);

    match stream_state {
        Ok(stream_state) => {
            let stream_id = state::allocate_stream_id(conn_id);
            if stream_id == 0 {
                set_connection_error(
                    &mut state,
                    conn_id,
                    "Failed to allocate stream ID".to_string(),
                );
                return 0;
            }
            state::insert_stream(stream_id, conn_id, StreamKind::Buffer(stream_state));
            stream_id
        }
        Err(e) => {
            set_operation_error(&mut state, Some(conn_id), "odbc_stream_start", e);
            0
        }
    }
}

fn finish_stream_start(
    conn_id: u32,
    reservation: StreamReservation,
    result: Result<StreamKind>,
    operation: &str,
) -> u32 {
    match result {
        Ok(kind) => {
            let Some(mut state) = try_lock_global_state() else {
                return 0;
            };
            insert_stream(&mut state, reservation.stream_id, conn_id, kind)
        }
        Err(error) => {
            release_pooled_stream_reservation(conn_id, &reservation.target);
            if let Some(mut state) = try_lock_global_state() {
                set_operation_error(&mut state, Some(conn_id), operation, error);
            }
            0
        }
    }
}

fn start_batched_stream_common(
    conn_id: u32,
    sql: *const c_char,
    fetch_size: u32,
    chunk_size: u32,
    encoding: ResultEncoding,
    error_prefix: &str,
) -> u32 {
    start_batched_stream_common_with_params(
        conn_id,
        sql,
        std::ptr::null(),
        0,
        fetch_size,
        chunk_size,
        encoding,
        error_prefix,
    )
}

#[allow(
    clippy::too_many_arguments,
    reason = "FFI start helper mirrors C ABI: sql, params buffer/len, fetch/chunk, encoding, error_prefix"
)]
fn start_batched_stream_common_with_params(
    conn_id: u32,
    sql: *const c_char,
    params_buffer: *const u8,
    params_len: u32,
    fetch_size: u32,
    chunk_size: u32,
    encoding: ResultEncoding,
    error_prefix: &str,
) -> u32 {
    let Some(sql_str) = parse_stream_sql(conn_id, sql) else {
        return 0;
    };

    // SAFETY: the FFI buffer is borrowed only while decoding owned values.
    let params = match unsafe {
        with_optional_param_buffer(
            params_buffer,
            params_len,
            crate::protocol::input_params_from_buffer,
        )
    } {
        Ok(Ok(params)) => params,
        Ok(Err(e)) => {
            let Some(mut state) = try_lock_global_state() else {
                return 0;
            };
            set_connection_structured_error(&mut state, conn_id, e.to_structured());
            return 0;
        }
        Err(message) => {
            let Some(mut state) = try_lock_global_state() else {
                return 0;
            };
            set_connection_error(&mut state, conn_id, message.to_string());
            return 0;
        }
    };

    let Some(mut state) = try_lock_global_state() else {
        return 0;
    };

    state::ffi_audit_logger().log_query(conn_id, &sql_str);

    let reservation = match reserve_stream_start(&mut state, conn_id) {
        Ok(reservation) => reservation,
        Err(e) => {
            set_connection_structured_error(&mut state, conn_id, e.to_structured());
            return 0;
        }
    };

    let fetch_size = resolve_fetch_size(fetch_size);
    let chunk_size = resolve_chunk_size(chunk_size);

    drop(state);

    let executor = StreamingExecutor::new(chunk_size);
    let start_result = match &reservation.target {
        StreamStartTarget::Regular { handles } => executor.start_batched_stream_with_params(
            handles.clone(),
            conn_id,
            sql_str,
            params,
            fetch_size,
            chunk_size,
            encoding,
        ),
        StreamStartTarget::Pooled { pool_id, pooled } => executor
            .start_batched_stream_pooled_with_params(
                Arc::clone(pooled),
                sql_str,
                params,
                fetch_size,
                chunk_size,
                Some(pooled_stream_completion(conn_id, *pool_id)),
                encoding,
            ),
    };

    finish_stream_start(
        conn_id,
        reservation,
        start_result.map(StreamKind::Batched),
        error_prefix,
    )
}

/// Batched streaming with row-major encoding.
pub(crate) fn stream_start_batched(
    conn_id: u32,
    sql: *const c_char,
    fetch_size: u32,
    chunk_size: u32,
) -> u32 {
    start_batched_stream_common(
        conn_id,
        sql,
        fetch_size,
        chunk_size,
        ResultEncoding::RowMajor,
        "odbc_stream_start_batched",
    )
}

/// Batched streaming with explicit wire encoding.
pub(crate) fn stream_start_batched_options(
    conn_id: u32,
    sql: *const c_char,
    fetch_size: u32,
    chunk_size: u32,
    result_encoding: u32,
) -> u32 {
    let Some(encoding) = parse_result_encoding(conn_id, result_encoding) else {
        return 0;
    };

    start_batched_stream_common(
        conn_id,
        sql,
        fetch_size,
        chunk_size,
        encoding,
        "odbc_stream_start_batched_options",
    )
}

/// Batched streaming with a parameter buffer (legacy or DRT1 Input-only).
pub(crate) fn stream_start_batched_params(
    conn_id: u32,
    sql: *const c_char,
    params_buffer: *const u8,
    params_len: u32,
    fetch_size: u32,
    chunk_size: u32,
) -> u32 {
    start_batched_stream_common_with_params(
        conn_id,
        sql,
        params_buffer,
        params_len,
        fetch_size,
        chunk_size,
        ResultEncoding::RowMajor,
        "odbc_stream_start_batched_params",
    )
}

/// Batched streaming with parameters and an explicit wire encoding.
pub(crate) fn stream_start_batched_params_options(
    conn_id: u32,
    sql: *const c_char,
    params_buffer: *const u8,
    params_len: u32,
    fetch_size: u32,
    chunk_size: u32,
    result_encoding: u32,
) -> u32 {
    let Some(encoding) = parse_result_encoding(conn_id, result_encoding) else {
        return 0;
    };

    start_batched_stream_common_with_params(
        conn_id,
        sql,
        params_buffer,
        params_len,
        fetch_size,
        chunk_size,
        encoding,
        "odbc_stream_start_batched_params_options",
    )
}

fn start_async_stream_common(
    conn_id: u32,
    sql: *const c_char,
    fetch_size: u32,
    chunk_size: u32,
    encoding: ResultEncoding,
    error_prefix: &str,
) -> u32 {
    start_async_stream_common_with_params(
        conn_id,
        sql,
        std::ptr::null(),
        0,
        fetch_size,
        chunk_size,
        encoding,
        error_prefix,
    )
}

#[allow(
    clippy::too_many_arguments,
    reason = "FFI start helper mirrors C ABI: sql, params buffer/len, fetch/chunk, encoding, error_prefix"
)]
fn start_async_stream_common_with_params(
    conn_id: u32,
    sql: *const c_char,
    params_buffer: *const u8,
    params_len: u32,
    fetch_size: u32,
    chunk_size: u32,
    encoding: ResultEncoding,
    error_prefix: &str,
) -> u32 {
    let Some(sql_str) = parse_stream_sql(conn_id, sql) else {
        return 0;
    };

    // SAFETY: the FFI buffer is borrowed only while decoding owned values.
    let params = match unsafe {
        with_optional_param_buffer(
            params_buffer,
            params_len,
            crate::protocol::input_params_from_buffer,
        )
    } {
        Ok(Ok(params)) => params,
        Ok(Err(e)) => {
            let Some(mut state) = try_lock_global_state() else {
                return 0;
            };
            set_connection_structured_error(&mut state, conn_id, e.to_structured());
            return 0;
        }
        Err(message) => {
            let Some(mut state) = try_lock_global_state() else {
                return 0;
            };
            set_connection_error(&mut state, conn_id, message.to_string());
            return 0;
        }
    };

    let Some(mut state) = try_lock_global_state() else {
        return 0;
    };

    state::ffi_audit_logger().log_query(conn_id, &sql_str);

    let reservation = match reserve_stream_start(&mut state, conn_id) {
        Ok(reservation) => reservation,
        Err(e) => {
            set_connection_structured_error(&mut state, conn_id, e.to_structured());
            return 0;
        }
    };

    let fetch_size = resolve_fetch_size(fetch_size);
    let chunk_size = resolve_chunk_size(chunk_size);

    drop(state);

    let executor = StreamingExecutor::new(chunk_size);
    let start_result = match &reservation.target {
        StreamStartTarget::Regular { handles } => executor.start_async_stream_with_params(
            handles.clone(),
            conn_id,
            sql_str,
            params,
            fetch_size,
            chunk_size,
            encoding,
        ),
        StreamStartTarget::Pooled { pool_id, pooled } => executor
            .start_async_stream_pooled_with_params(
                Arc::clone(pooled),
                sql_str,
                params,
                fetch_size,
                chunk_size,
                Some(pooled_stream_completion(conn_id, *pool_id)),
                encoding,
            ),
    };

    finish_stream_start(
        conn_id,
        reservation,
        start_result.map(StreamKind::AsyncBatched),
        error_prefix,
    )
}

/// Async batched streaming with row-major encoding.
pub(crate) fn stream_start_async(
    conn_id: u32,
    sql: *const c_char,
    fetch_size: u32,
    chunk_size: u32,
) -> u32 {
    start_async_stream_common(
        conn_id,
        sql,
        fetch_size,
        chunk_size,
        ResultEncoding::RowMajor,
        "odbc_stream_start_async",
    )
}

/// Async batched streaming with explicit wire encoding.
pub(crate) fn stream_start_async_options(
    conn_id: u32,
    sql: *const c_char,
    fetch_size: u32,
    chunk_size: u32,
    result_encoding: u32,
) -> u32 {
    let Some(encoding) = parse_result_encoding(conn_id, result_encoding) else {
        return 0;
    };

    start_async_stream_common(
        conn_id,
        sql,
        fetch_size,
        chunk_size,
        encoding,
        "odbc_stream_start_async_options",
    )
}

/// Async batched streaming with a parameter buffer.
pub(crate) fn stream_start_async_params(
    conn_id: u32,
    sql: *const c_char,
    params_buffer: *const u8,
    params_len: u32,
    fetch_size: u32,
    chunk_size: u32,
) -> u32 {
    start_async_stream_common_with_params(
        conn_id,
        sql,
        params_buffer,
        params_len,
        fetch_size,
        chunk_size,
        ResultEncoding::RowMajor,
        "odbc_stream_start_async_params",
    )
}

/// Async batched streaming with parameters and an explicit wire encoding.
pub(crate) fn stream_start_async_params_options(
    conn_id: u32,
    sql: *const c_char,
    params_buffer: *const u8,
    params_len: u32,
    fetch_size: u32,
    chunk_size: u32,
    result_encoding: u32,
) -> u32 {
    let Some(encoding) = parse_result_encoding(conn_id, result_encoding) else {
        return 0;
    };

    start_async_stream_common_with_params(
        conn_id,
        sql,
        params_buffer,
        params_len,
        fetch_size,
        chunk_size,
        encoding,
        "odbc_stream_start_async_params_options",
    )
}

fn start_multi_batched_common(
    conn_id: u32,
    sql: *const c_char,
    fetch_size: u32,
    chunk_size: u32,
    async_mode: bool,
    result_encoding: ResultEncoding,
    error_prefix: &str,
) -> u32 {
    let Some(sql_str) = parse_stream_sql(conn_id, sql) else {
        return 0;
    };
    let Some(mut state) = try_lock_global_state() else {
        return 0;
    };
    state::ffi_audit_logger().log_query(conn_id, &sql_str);
    let reservation = match reserve_stream_start(&mut state, conn_id) {
        Ok(reservation) => reservation,
        Err(e) => {
            set_connection_structured_error(&mut state, conn_id, e.to_structured());
            return 0;
        }
    };
    let fetch_size = resolve_fetch_size(fetch_size);
    let chunk_size = resolve_chunk_size(chunk_size);
    drop(state);

    let start_result = if async_mode {
        match &reservation.target {
            StreamStartTarget::Regular { handles } => crate::engine::start_multi_async_stream(
                handles.clone(),
                conn_id,
                sql_str,
                chunk_size,
                fetch_size,
                result_encoding,
            )
            .map(StreamKind::AsyncBatched),
            StreamStartTarget::Pooled { pool_id, pooled } => {
                crate::engine::start_multi_async_stream_pooled(
                    Arc::clone(pooled),
                    sql_str,
                    chunk_size,
                    fetch_size,
                    result_encoding,
                    Some(pooled_stream_completion(conn_id, *pool_id)),
                )
                .map(StreamKind::AsyncBatched)
            }
        }
    } else {
        match &reservation.target {
            StreamStartTarget::Regular { handles } => crate::engine::start_multi_batched_stream(
                handles.clone(),
                conn_id,
                sql_str,
                chunk_size,
                fetch_size,
                result_encoding,
            )
            .map(StreamKind::Batched),
            StreamStartTarget::Pooled { pool_id, pooled } => {
                crate::engine::start_multi_batched_stream_pooled(
                    Arc::clone(pooled),
                    sql_str,
                    chunk_size,
                    fetch_size,
                    result_encoding,
                    Some(pooled_stream_completion(conn_id, *pool_id)),
                )
                .map(StreamKind::Batched)
            }
        }
    };

    finish_stream_start(conn_id, reservation, start_result, error_prefix)
}

/// Multi-result batched streaming.
pub(crate) fn stream_multi_start_batched(conn_id: u32, sql: *const c_char, chunk_size: u32) -> u32 {
    start_multi_batched_common(
        conn_id,
        sql,
        0,
        chunk_size,
        false,
        ResultEncoding::RowMajor,
        "odbc_stream_multi_start_batched",
    )
}

/// Multi-result batched streaming with explicit wire encoding.
pub(crate) fn stream_multi_start_batched_options(
    conn_id: u32,
    sql: *const c_char,
    fetch_size: u32,
    chunk_size: u32,
    result_encoding: u32,
) -> u32 {
    let Some(encoding) = parse_result_encoding(conn_id, result_encoding) else {
        return 0;
    };

    start_multi_batched_common(
        conn_id,
        sql,
        fetch_size,
        chunk_size,
        false,
        encoding,
        "odbc_stream_multi_start_batched_options",
    )
}

/// Multi-result async batched streaming.
pub(crate) fn stream_multi_start_async(conn_id: u32, sql: *const c_char, chunk_size: u32) -> u32 {
    start_multi_batched_common(
        conn_id,
        sql,
        0,
        chunk_size,
        true,
        ResultEncoding::RowMajor,
        "odbc_stream_multi_start_async",
    )
}

pub(crate) fn stream_multi_start_batched_params_options(
    conn_id: u32,
    sql: *const c_char,
    params_buffer: *const u8,
    params_len: u32,
    fetch_size: u32,
    chunk_size: u32,
    result_encoding: u32,
) -> u32 {
    start_multi_with_params(
        conn_id,
        MultiParamStart {
            sql,
            params_buffer,
            params_len,
            fetch_size,
            chunk_size,
            async_mode: false,
            result_encoding,
        },
        "odbc_stream_multi_start_batched_params_options",
    )
}

pub(crate) fn stream_multi_start_async_params_options(
    conn_id: u32,
    sql: *const c_char,
    params_buffer: *const u8,
    params_len: u32,
    fetch_size: u32,
    chunk_size: u32,
    result_encoding: u32,
) -> u32 {
    start_multi_with_params(
        conn_id,
        MultiParamStart {
            sql,
            params_buffer,
            params_len,
            fetch_size,
            chunk_size,
            async_mode: true,
            result_encoding,
        },
        "odbc_stream_multi_start_async_params_options",
    )
}

struct MultiParamStart {
    sql: *const c_char,
    params_buffer: *const u8,
    params_len: u32,
    fetch_size: u32,
    chunk_size: u32,
    async_mode: bool,
    result_encoding: u32,
}

fn start_multi_with_params(conn_id: u32, start: MultiParamStart, error_prefix: &str) -> u32 {
    let MultiParamStart {
        sql,
        params_buffer,
        params_len,
        fetch_size,
        chunk_size,
        async_mode,
        result_encoding,
    } = start;
    let Some(encoding) = parse_result_encoding(conn_id, result_encoding) else {
        return 0;
    };
    let Some(sql_str) = parse_stream_sql(conn_id, sql) else {
        return 0;
    };
    // SAFETY: the caller supplies readable storage for this call. Validate
    // the pointer/length pair and copy before reserving a worker or stream.
    let params = match unsafe { read_param_buffer_owned(params_buffer, params_len) } {
        Ok(params) => params,
        Err(message) => {
            if let Some(mut state) = try_lock_global_state() {
                set_invalid_param_buffer_error(&mut state, conn_id, message);
            }
            return 0;
        }
    };
    let Some(mut state) = try_lock_global_state() else {
        return 0;
    };
    state::ffi_audit_logger().log_query(conn_id, &sql_str);
    let reservation = match reserve_stream_start(&mut state, conn_id) {
        Ok(reservation) => reservation,
        Err(e) => {
            set_connection_structured_error(&mut state, conn_id, e.to_structured());
            return 0;
        }
    };
    let fetch_size = resolve_fetch_size(fetch_size);
    let chunk_size = resolve_chunk_size(chunk_size);
    drop(state);
    let start_result = if async_mode {
        match &reservation.target {
            StreamStartTarget::Regular { handles } => {
                crate::engine::start_multi_async_stream_with_params(
                    handles.clone(),
                    conn_id,
                    sql_str,
                    chunk_size,
                    fetch_size,
                    encoding,
                    params,
                )
                .map(StreamKind::AsyncBatched)
            }
            StreamStartTarget::Pooled { pool_id, pooled } => {
                crate::engine::start_multi_async_stream_pooled_with_params(
                    Arc::clone(pooled),
                    sql_str,
                    chunk_size,
                    fetch_size,
                    encoding,
                    Some(pooled_stream_completion(conn_id, *pool_id)),
                    params,
                )
                .map(StreamKind::AsyncBatched)
            }
        }
    } else {
        match &reservation.target {
            StreamStartTarget::Regular { handles } => {
                crate::engine::start_multi_batched_stream_with_params(
                    handles.clone(),
                    conn_id,
                    sql_str,
                    chunk_size,
                    fetch_size,
                    encoding,
                    params,
                )
                .map(StreamKind::Batched)
            }
            StreamStartTarget::Pooled { pool_id, pooled } => {
                crate::engine::start_multi_batched_stream_pooled_with_params(
                    Arc::clone(pooled),
                    sql_str,
                    chunk_size,
                    fetch_size,
                    encoding,
                    Some(pooled_stream_completion(conn_id, *pool_id)),
                    params,
                )
                .map(StreamKind::Batched)
            }
        }
    };
    finish_stream_start(conn_id, reservation, start_result, error_prefix)
}

/// Multi-result async batched streaming with explicit wire encoding.
pub(crate) fn stream_multi_start_async_options(
    conn_id: u32,
    sql: *const c_char,
    fetch_size: u32,
    chunk_size: u32,
    result_encoding: u32,
) -> u32 {
    let Some(encoding) = parse_result_encoding(conn_id, result_encoding) else {
        return 0;
    };

    start_multi_batched_common(
        conn_id,
        sql,
        fetch_size,
        chunk_size,
        true,
        encoding,
        "odbc_stream_multi_start_async_options",
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::engine::ResultEncoding;
    use crate::ffi::global_state::{DEFAULT_CHUNK_SIZE, DEFAULT_FETCH_SIZE};

    #[test]
    fn should_preserve_the_driver_error_when_start_fails_after_reservation() {
        let conn = u32::MAX - 3;
        let stream_id = state::allocate_stream_id(conn);
        assert_ne!(stream_id, 0);
        let reservation = StreamReservation {
            stream_id,
            target: StreamStartTarget::Regular {
                handles: Arc::new(std::sync::Mutex::new(crate::handles::HandleManager::new())),
            },
        };
        let failure = OdbcError::Structured {
            sqlstate: *b"08003",
            native_code: 17,
            message: "connection was closed".into(),
        };
        assert_eq!(
            finish_stream_start(conn, reservation, Err(failure), "odbc_stream_start_async"),
            0
        );
        let error = state::get_connection_structured_error(conn).expect("driver error");
        state::clear_connection_error(conn);
        assert_eq!((error.sqlstate, error.native_code), (*b"08003", 17));
        assert!(error.message.contains("odbc_stream_start_async"));
        assert_eq!(state::stream_connection_id(stream_id), None);
    }

    #[test]
    fn parse_result_encoding_accepts_wire_codes() {
        assert_eq!(ResultEncoding::from_wire(0), Some(ResultEncoding::RowMajor));
        assert_eq!(ResultEncoding::from_wire(1), Some(ResultEncoding::Columnar));
        assert_eq!(
            ResultEncoding::from_wire(2),
            Some(ResultEncoding::ColumnarCompressed)
        );
        assert!(ResultEncoding::from_wire(99).is_none());
    }

    #[test]
    fn parse_stream_sql_rejects_null_pointer() {
        assert!(parse_stream_sql(0, std::ptr::null()).is_none());
    }

    #[test]
    fn resolve_fetch_size_uses_default_when_zero() {
        assert_eq!(resolve_fetch_size(0), DEFAULT_FETCH_SIZE as usize);
    }

    #[test]
    fn resolve_chunk_size_uses_default_when_zero() {
        assert_eq!(resolve_chunk_size(0), DEFAULT_CHUNK_SIZE as usize);
    }

    #[test]
    fn streaming_params_decode_from_borrowed_ffi_bytes_and_own_values() {
        use crate::protocol::{serialize_params, ParamValue};

        let expected = vec![
            ParamValue::String("ação".to_string()),
            ParamValue::Binary(vec![9; 1024 * 1024]),
            ParamValue::Null,
        ];
        let wire = serialize_params(&expected);
        let source = wire.as_ptr();
        // SAFETY: the wire allocation remains live for the scoped callback.
        let (borrowed, decoded) = unsafe {
            with_optional_param_buffer(wire.as_ptr(), wire.len() as u32, |bytes| {
                (
                    bytes.as_ptr(),
                    crate::protocol::input_params_from_buffer(bytes),
                )
            })
        }
        .expect("valid FFI shape");
        assert_eq!(borrowed, source);
        drop(wire);
        assert_eq!(decoded.expect("valid parameters"), expected);
    }
}
