use super::super::super::global::*;
use super::super::super::prelude::*;
use super::super::helpers::{
    parse_sql_ptr, report_invalid_param_buffer, require_query_output_ptrs,
};
use crate::ffi::state;

use std::os::raw::{c_char, c_int, c_uint};

/// Execute parameterized query and return binary buffer
/// conn_id: connection ID
/// sql: null-terminated UTF-8 SQL query
/// params_buffer: serialized ParamValue array (NULL = no parameters)
/// params_len: length of params_buffer in bytes
/// out_buffer: output buffer (pre-allocated)
/// buffer_len: buffer size
/// out_written: actual bytes written
/// Returns: 0 on success, -1 on error, -2 if buffer too small
#[no_mangle]
pub extern "C" fn odbc_exec_query_params(
    conn_id: c_uint,
    sql: *const c_char,
    params_buffer: *const u8,
    params_len: c_uint,
    out_buffer: *mut u8,
    buffer_len: c_uint,
    out_written: *mut c_uint,
) -> c_int {
    crate::ffi_guard_int!({
        if !require_query_output_ptrs(sql, out_buffer, out_written) {
            return -1;
        }

        // SAFETY: `sql` validated by `require_query_output_ptrs`; `parse_sql_ptr`
        // documents caller obligations for the NUL-terminated SQL pointer.
        let sql_str = match unsafe { parse_sql_ptr(sql) } {
            Some(s) => s,
            None => return -1,
        };

        let execute_with_params = |params_slice: &[u8]| {
            let pending_key = if state::pending_buffers_is_empty() {
                None
            } else {
                Some(state::PendingResultKey::ExecQueryParams {
                    conn_id,
                    sql_hash: state::hash_bytes(sql_str.as_bytes()),
                    params_hash: state::hash_bytes(params_slice),
                })
            };
            if let Some(key) = pending_key.as_ref() {
                if let Some(code) =
                    state::try_write_pending_result(key, out_buffer, buffer_len, out_written)
                {
                    return code;
                }
            }

            let Some(mut state) = try_lock_global_state() else {
                return -1;
            };

            let metrics = state::ffi_metrics();
            let start = Instant::now();

            let target = match take_runnable_connection(&mut state, conn_id) {
                Ok(target) => target,
                Err(e) => {
                    set_connection_structured_error(&mut state, conn_id, e.to_structured());
                    set_out_written_zero(out_written);
                    return -1;
                }
            };
            let mut target_guard = RunnableTargetGuard::new(conn_id, target);
            drop(state);

            // SAFETY: `out_buffer` is the Dart-owned output buffer for this FFI call.
            let mut writer = unsafe { CappedFfiWriter::new(out_buffer, buffer_len as usize) };
            let result = match target_guard.target_mut() {
                RunnableConnection::Regular(conn_arc) => {
                    let mut conn_guard = match conn_arc.lock() {
                        Ok(g) => g,
                        Err(_) => {
                            let error = "Failed to lock connection".to_string();
                            state::set_connection_error(conn_id, error.clone());
                            state::set_legacy_global_error(error);
                            set_out_written_zero(out_written);
                            return -1;
                        }
                    };
                    let _numeric = conn_guard.numeric_scope();
                    if params_slice.is_empty() {
                        execute_query_with_cached_connection_into(
                            &mut conn_guard,
                            sql_str,
                            &mut writer,
                        )
                    } else {
                        try_cached_params_with_encoding_into(
                            &mut conn_guard,
                            sql_str,
                            params_slice,
                            ResultEncoding::RowMajor,
                            None,
                            &mut writer,
                        )
                    }
                }
                RunnableConnection::Pooled { pooled, .. } => match pooled.lock() {
                    Ok(mut conn_guard) => {
                        if params_slice.is_empty() {
                            execute_query_with_cached_connection_into(
                                conn_guard.cached_mut(),
                                sql_str,
                                &mut writer,
                            )
                        } else {
                            try_cached_params_with_encoding_into(
                                conn_guard.cached_mut(),
                                sql_str,
                                params_slice,
                                ResultEncoding::RowMajor,
                                None,
                                &mut writer,
                            )
                        }
                    }
                    Err(_) => Err(OdbcError::InternalError(
                        "Failed to lock pooled connection".to_string(),
                    )),
                },
            };

            match result {
                Ok(()) => {
                    let elapsed = start.elapsed();
                    let status =
                        deliver_capped_outcome(conn_id, writer.finish(), out_written, || {
                            pending_key.unwrap_or_else(|| {
                                state::PendingResultKey::ExecQueryParams {
                                    conn_id,
                                    sql_hash: state::hash_bytes(sql_str.as_bytes()),
                                    params_hash: state::hash_bytes(params_slice),
                                }
                            })
                        });
                    if status == FFI_OK {
                        metrics.record_query(elapsed);
                    } else {
                        metrics.record_error();
                    }
                    status
                }
                Err(e) => {
                    metrics.record_error();
                    let structured = e.to_structured();
                    state::set_connection_structured_error(conn_id, structured.clone());
                    state::set_legacy_global_structured_error(structured);
                    set_out_written_zero(out_written);
                    -1
                }
            }
        };

        // SAFETY: FFI caller must keep `params_buffer` readable for this call.
        match unsafe { with_optional_param_buffer(params_buffer, params_len, execute_with_params) }
        {
            Ok(status) => status,
            Err(message) => report_invalid_param_buffer(conn_id, message, out_written),
        }
    })
}

/// Execute parameterized query with an explicit result encoding.
///
/// result_encoding: 0=row-major v1, 1=columnar v2, 2=columnar v2 compressed.
/// Older Dart runtimes use `odbc_exec_query_params`; this additive symbol is
/// resolved dynamically by newer clients. Block-fetch batch stays at the
/// process default; [`odbc_exec_query_params_fetch`] overrides it.
#[no_mangle]
pub extern "C" fn odbc_exec_query_params_options(
    conn_id: c_uint,
    sql: *const c_char,
    params_buffer: *const u8,
    params_len: c_uint,
    result_encoding: c_uint,
    out_buffer: *mut u8,
    buffer_len: c_uint,
    out_written: *mut c_uint,
) -> c_int {
    exec_query_params_encoded(
        conn_id,
        sql,
        params_buffer,
        params_len,
        result_encoding,
        None,
        out_buffer,
        buffer_len,
        out_written,
    )
}

/// Same as [`odbc_exec_query_params_options`] plus a per-call block-fetch batch.
/// `fetch_size` of 0 keeps the process default.
#[no_mangle]
pub extern "C" fn odbc_exec_query_params_fetch(
    conn_id: c_uint,
    sql: *const c_char,
    params_buffer: *const u8,
    params_len: c_uint,
    result_encoding: c_uint,
    fetch_size: c_uint,
    out_buffer: *mut u8,
    buffer_len: c_uint,
    out_written: *mut c_uint,
) -> c_int {
    exec_query_params_encoded(
        conn_id,
        sql,
        params_buffer,
        params_len,
        result_encoding,
        crate::engine::core::execution::result_encoding::fetch_size_from_wire(fetch_size),
        out_buffer,
        buffer_len,
        out_written,
    )
}

#[allow(
    clippy::too_many_arguments,
    reason = "Private adapter mirrors the fixed FFI argument list"
)]
fn exec_query_params_encoded(
    conn_id: c_uint,
    sql: *const c_char,
    params_buffer: *const u8,
    params_len: c_uint,
    result_encoding: c_uint,
    fetch_size: Option<u32>,
    out_buffer: *mut u8,
    buffer_len: c_uint,
    out_written: *mut c_uint,
) -> c_int {
    crate::ffi_guard_int!({
        if !require_query_output_ptrs(sql, out_buffer, out_written) {
            return -1;
        }

        let encoding = match ResultEncoding::from_wire(result_encoding) {
            Some(encoding) => encoding,
            None => {
                set_out_written_zero(out_written);
                return -1;
            }
        };

        // SAFETY: `sql` validated by `require_query_output_ptrs`; `parse_sql_ptr`
        // documents caller obligations for the NUL-terminated SQL pointer.
        let sql_str = match unsafe { parse_sql_ptr(sql) } {
            Some(s) => s,
            None => return -1,
        };

        let execute_with_params = |params_slice: &[u8]| {
            let pending_key = if state::pending_buffers_is_empty() {
                None
            } else {
                Some(state::PendingResultKey::ExecQueryParams {
                    conn_id,
                    sql_hash: state::hash_bytes(sql_str.as_bytes()),
                    params_hash: state::hash_bytes(params_slice),
                })
            };
            if let Some(key) = pending_key.as_ref() {
                if let Some(code) =
                    state::try_write_pending_result(key, out_buffer, buffer_len, out_written)
                {
                    return code;
                }
            }

            let Some(mut state) = try_lock_global_state() else {
                return -1;
            };

            let metrics = state::ffi_metrics();
            let start = Instant::now();

            let target = match take_runnable_connection(&mut state, conn_id) {
                Ok(target) => target,
                Err(e) => {
                    set_connection_structured_error(&mut state, conn_id, e.to_structured());
                    set_out_written_zero(out_written);
                    return -1;
                }
            };
            let mut target_guard = RunnableTargetGuard::new(conn_id, target);
            drop(state);

            // SAFETY: `out_buffer` is the Dart-owned output buffer for this FFI call.
            let mut writer = unsafe { CappedFfiWriter::new(out_buffer, buffer_len as usize) };
            let result = match target_guard.target_mut() {
                RunnableConnection::Regular(conn_arc) => {
                    let mut conn_guard = match conn_arc.lock() {
                        Ok(g) => g,
                        Err(_) => {
                            let error = "Failed to lock connection".to_string();
                            state::set_connection_error(conn_id, error.clone());
                            state::set_legacy_global_error(error);
                            set_out_written_zero(out_written);
                            return -1;
                        }
                    };
                    let _numeric = conn_guard.numeric_scope();
                    if params_slice.is_empty() {
                        conn_guard.execute_with_encoding_into(
                            sql_str,
                            encoding,
                            fetch_size,
                            &mut writer,
                        )
                    } else {
                        try_cached_params_with_encoding_into(
                            &mut conn_guard,
                            sql_str,
                            params_slice,
                            encoding,
                            fetch_size,
                            &mut writer,
                        )
                    }
                }
                RunnableConnection::Pooled { pooled, .. } => match pooled.lock() {
                    Ok(mut conn_guard) => {
                        if params_slice.is_empty() {
                            conn_guard.cached_mut().execute_with_encoding_into(
                                sql_str,
                                encoding,
                                fetch_size,
                                &mut writer,
                            )
                        } else {
                            try_cached_params_with_encoding_into(
                                conn_guard.cached_mut(),
                                sql_str,
                                params_slice,
                                encoding,
                                fetch_size,
                                &mut writer,
                            )
                        }
                    }
                    Err(_) => Err(OdbcError::InternalError(
                        "Failed to lock pooled connection".to_string(),
                    )),
                },
            };

            match result {
                Ok(()) => {
                    let elapsed = start.elapsed();
                    let status =
                        deliver_capped_outcome(conn_id, writer.finish(), out_written, || {
                            pending_key.unwrap_or_else(|| {
                                state::PendingResultKey::ExecQueryParams {
                                    conn_id,
                                    sql_hash: state::hash_bytes(sql_str.as_bytes()),
                                    params_hash: state::hash_bytes(params_slice),
                                }
                            })
                        });
                    if status == FFI_OK {
                        metrics.record_query(elapsed);
                    } else {
                        metrics.record_error();
                    }
                    status
                }
                Err(e) => {
                    metrics.record_error();
                    let structured = e.to_structured();
                    state::set_connection_structured_error(conn_id, structured.clone());
                    state::set_legacy_global_structured_error(structured);
                    set_out_written_zero(out_written);
                    -1
                }
            }
        };

        // SAFETY: FFI caller must keep `params_buffer` readable for this call.
        match unsafe { with_optional_param_buffer(params_buffer, params_len, execute_with_params) }
        {
            Ok(status) => status,
            Err(message) => report_invalid_param_buffer(conn_id, message, out_written),
        }
    })
}
