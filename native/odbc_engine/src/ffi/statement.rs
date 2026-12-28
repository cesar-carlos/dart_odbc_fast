// Allow FFI functions to dereference raw pointers without being marked unsafe
// This is expected and safe for extern "C" FFI boundaries
#![allow(clippy::not_unsafe_ptr_arg_deref)]

use super::global::*;
use super::prelude::*;
use crate::ffi::state;

use std::ffi::CStr;
use std::os::raw::{c_char, c_int, c_uint};

/// Prepare a statement with optional timeout.
#[no_mangle]
pub extern "C" fn odbc_prepare(conn_id: c_uint, sql: *const c_char, timeout_ms: c_uint) -> c_uint {
    crate::ffi_guard_id!(c_uint, {
        if sql.is_null() {
            return 0;
        }

        // SAFETY: `sql` is non-null (checked above); caller guarantees a valid
        // NUL-terminated C string for the duration of this call.
        let c_str = unsafe { CStr::from_ptr(sql) };
        let sql_str = match c_str.to_str() {
            Ok(s) => s.to_string(),
            Err(_) => return 0,
        };

        let Some(mut state) = try_lock_global_state() else {
            return 0;
        };

        if !state::contains_connection(conn_id) && !state::contains_pooled_connection(conn_id) {
            set_connection_error(
                &mut state,
                conn_id,
                format!("Invalid connection ID: {}", conn_id),
            );
            return 0;
        }
        // Drop the outer mutex before allocating into the dedicated
        // statements map so prepare does not hold GLOBAL_STATE across
        // the statement-maps lock (ordering: outer → statements).
        drop(state);

        let stmt = StatementHandle::new(conn_id, sql_str, timeout_ms);
        let stmt_id = state::allocate_statement_id();
        if stmt_id == 0 {
            let Some(mut state) = try_lock_global_state() else {
                return 0;
            };
            set_connection_error(
                &mut state,
                conn_id,
                "Failed to allocate statement ID".to_string(),
            );
            return 0;
        }
        state::insert_statement(stmt_id, stmt);
        stmt_id
    })
}

/// Execute a prepared statement. Encoding stays row-major.
/// [`odbc_execute_options`] selects the wire encoding.
#[no_mangle]
pub extern "C" fn odbc_execute(
    stmt_id: c_uint,
    params_buffer: *const u8,
    params_len: c_uint,
    timeout_override_ms: c_uint,
    fetch_size: c_uint,
    out_buffer: *mut u8,
    buffer_len: c_uint,
    out_written: *mut c_uint,
) -> c_int {
    execute_prepared_ffi(
        stmt_id,
        params_buffer,
        params_len,
        timeout_override_ms,
        fetch_size,
        ResultEncoding::RowMajor,
        out_buffer,
        buffer_len,
        out_written,
    )
}

/// Same contract as [`odbc_execute`] plus `result_encoding`.
/// Invalid codes return -1.
#[no_mangle]
pub extern "C" fn odbc_execute_options(
    stmt_id: c_uint,
    params_buffer: *const u8,
    params_len: c_uint,
    timeout_override_ms: c_uint,
    fetch_size: c_uint,
    result_encoding: c_uint,
    out_buffer: *mut u8,
    buffer_len: c_uint,
    out_written: *mut c_uint,
) -> c_int {
    let Some(encoding) = ResultEncoding::from_wire(result_encoding) else {
        set_out_written_zero(out_written);
        return -1;
    };
    execute_prepared_ffi(
        stmt_id,
        params_buffer,
        params_len,
        timeout_override_ms,
        fetch_size,
        encoding,
        out_buffer,
        buffer_len,
        out_written,
    )
}

#[allow(
    clippy::too_many_arguments,
    reason = "Private adapter mirrors the fixed FFI argument list"
)]
fn execute_prepared_ffi(
    stmt_id: c_uint,
    params_buffer: *const u8,
    params_len: c_uint,
    timeout_override_ms: c_uint,
    fetch_size: c_uint,
    encoding: ResultEncoding,
    out_buffer: *mut u8,
    buffer_len: c_uint,
    out_written: *mut c_uint,
) -> c_int {
    crate::ffi_guard_int!({
        if out_buffer.is_null() || out_written.is_null() {
            set_out_written_zero(out_written);
            return -1;
        }

        let (conn_id, sql_str, stored_timeout_sec) = match state::get_statement_snapshot(stmt_id) {
            Some(snapshot) => snapshot,
            None => {
                let Some(mut s) = try_lock_global_state() else {
                    set_out_written_zero(out_written);
                    return -1;
                };
                set_error(&mut s, format!("Invalid statement ID: {}", stmt_id));
                set_out_written_zero(out_written);
                return -1;
            }
        };

        let pending_key = if state::pending_buffers_is_empty() {
            None
        } else {
            let params_hash = if params_buffer.is_null() || params_len == 0 {
                0
            } else {
                // SAFETY: FFI caller keeps `params_buffer` readable for this call.
                let raw = unsafe { std::slice::from_raw_parts(params_buffer, params_len as usize) };
                state::hash_bytes(raw)
            };
            Some(state::PendingResultKey::Execute {
                stmt_id,
                params_hash,
                timeout_override_ms,
                fetch_size,
            })
        };
        if let Some(key) = pending_key.as_ref() {
            if let Some(code) =
                state::try_write_pending_result(key, out_buffer, buffer_len, out_written)
            {
                return code;
            }
        }

        let timeout_sec = if timeout_override_ms > 0 {
            Some(((timeout_override_ms as usize) / 1000).max(1))
        } else {
            stored_timeout_sec
        };
        let fetch_size_opt = if fetch_size > 0 {
            Some(fetch_size)
        } else {
            None
        };

        let execute_with_params = |params_slice: &[u8]| {
            let Some(mut state) = try_lock_global_state() else {
                set_out_written_zero(out_written);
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
                    let conn_guard = match conn_arc.lock() {
                        Ok(g) => g,
                        Err(_) => {
                            let Some(mut state) = try_lock_global_state() else {
                                set_out_written_zero(out_written);
                                return -1;
                            };
                            set_connection_error(
                                &mut state,
                                conn_id,
                                "Failed to lock connection".to_string(),
                            );
                            set_out_written_zero(out_written);
                            return -1;
                        }
                    };
                    let _numeric = conn_guard.numeric_scope();
                    conn_guard.checked_connection().and_then(|conn| {
                        execute_query_with_param_buffer_timeout_encoding_into(
                            conn,
                            &sql_str,
                            params_slice,
                            timeout_sec,
                            fetch_size_opt,
                            encoding,
                            &mut writer,
                        )
                    })
                }
                RunnableConnection::Pooled { pooled, .. } => match pooled.lock() {
                    Ok(conn_guard) => conn_guard.checked_connection().and_then(|conn| {
                        execute_query_with_param_buffer_timeout_encoding_into(
                            conn,
                            &sql_str,
                            params_slice,
                            timeout_sec,
                            fetch_size_opt,
                            encoding,
                            &mut writer,
                        )
                    }),
                    Err(_) => Err(OdbcError::InternalError(
                        "Failed to lock pooled connection".to_string(),
                    )),
                },
            };

            let Some(mut state) = try_lock_global_state() else {
                set_out_written_zero(out_written);
                return -1;
            };
            restore_pooled_connection(&mut state, conn_id, target_guard.take_target());

            match result {
                Ok(()) => {
                    let elapsed = start.elapsed();
                    let status =
                        deliver_capped_outcome(conn_id, writer.finish(), out_written, || {
                            pending_key.clone().unwrap_or_else(|| {
                                let params_hash = if params_slice.is_empty() {
                                    0
                                } else {
                                    state::hash_bytes(params_slice)
                                };
                                state::PendingResultKey::Execute {
                                    stmt_id,
                                    params_hash,
                                    timeout_override_ms,
                                    fetch_size,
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
                    set_connection_structured_error(&mut state, conn_id, e.to_structured());
                    set_out_written_zero(out_written);
                    -1
                }
            }
        };

        // SAFETY: FFI caller must keep `params_buffer` readable for this call.
        // The borrowed slice is scoped to the callback and never stored.
        match unsafe { with_optional_param_buffer(params_buffer, params_len, execute_with_params) }
        {
            Ok(status) => status,
            Err(message) => {
                let Some(mut state) = try_lock_global_state() else {
                    set_out_written_zero(out_written);
                    return -1;
                };
                set_invalid_param_buffer_error(&mut state, conn_id, message);
                set_out_written_zero(out_written);
                -1
            }
        }
    })
}

/// Cancel a statement in execution.
/// stmt_id: from odbc_prepare
/// Returns: 0 on success, non-zero on failure
///
/// # Unsupported Feature
///
/// Statement cancellation is not currently supported. This feature requires:
/// - Background execution thread with active statement handle tracking
/// - SQLCancel() or SQLCancelHandle() call on the executing statement
/// - Proper synchronization between execution and cancellation threads
///
/// Workaround: Use query timeout at connection or statement level instead.
#[no_mangle]
pub extern "C" fn odbc_cancel(stmt_id: c_uint) -> c_int {
    crate::ffi_guard_int!({
        if let Some(connection_id) = state::statement_connection_id(stmt_id) {
            let Some(mut state) = try_lock_global_state() else {
                return -1;
            };
            set_connection_structured_error(
                &mut state,
                connection_id,
                StructuredError {
                    sqlstate: *b"0A000",
                    native_code: CANCEL_UNSUPPORTED_NATIVE_CODE,
                    message:
                        "Unsupported feature: Statement cancellation requires background execution. \
                    Use query timeout (login_timeout or statement timeout) instead. \
                    See project tracker for implementation status."
                            .to_string(),
                },
            );
            1
        } else {
            let Some(mut state) = try_lock_global_state() else {
                return -1;
            };
            set_error(&mut state, format!("Invalid statement ID: {}", stmt_id));
            1
        }
    })
}

/// Close a prepared statement and release resources.
/// stmt_id: from odbc_prepare
/// Returns: 0 on success, non-zero on failure
#[no_mangle]
pub extern "C" fn odbc_close_statement(stmt_id: c_uint) -> c_int {
    crate::ffi_guard_int!({
        if state::remove_statement(stmt_id).is_some() {
            0
        } else {
            let Some(mut state) = try_lock_global_state() else {
                return -1;
            };
            set_error(&mut state, format!("Invalid statement ID: {}", stmt_id));
            1
        }
    })
}

/// Close all prepared statements and release resources.
/// Returns: 0 on success, non-zero on failure
#[no_mangle]
pub extern "C" fn odbc_clear_all_statements() -> c_int {
    crate::ffi_guard_int!({
        state::clear_all_statements();
        0
    })
}
