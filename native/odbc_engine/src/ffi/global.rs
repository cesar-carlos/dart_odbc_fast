//! Shared FFI globals: re-exports from [`global_state`] and [`runnable`], plus
//! async-request management and parameter-buffer helpers.

use crate::async_bridge;
use crate::engine::ResultEncoding;
pub(crate) use crate::error::{OdbcError, Result};
use std::collections::HashMap;
use std::os::raw::{c_int, c_uint};
use std::sync::atomic::{AtomicBool, Ordering};
pub(crate) use std::sync::Arc;
use std::sync::{Mutex, OnceLock};
use std::time::UNIX_EPOCH;
use tokio::task::JoinHandle;

pub(crate) use super::global_state::*;
pub(crate) use super::runnable::*;

/// Max concurrent async execute requests.
const MAX_ASYNC_REQUESTS: usize = 64;

/// Poll status codes for async execute.
pub(crate) const ASYNC_STATUS_PENDING: c_int = 0;
pub(crate) const ASYNC_STATUS_READY: c_int = 1;
pub(crate) const ASYNC_STATUS_ERROR: c_int = -1;
pub(crate) const ASYNC_STATUS_CANCELLED: c_int = -2;

pub(crate) enum AsyncPollOutcome {
    Status(c_int),
    Failed(u32, crate::error::StructuredError),
}

pub(crate) enum AsyncRequestOutcome {
    Pending,
    Ready(Result<Vec<u8>>),
    Cancelled,
    Consumed,
}

// The VM owns the function for its lifetime. A fresh Dart port identifies
// one wait, so a late message cannot complete a different request.
type PostObject = unsafe extern "C" fn(i64, *mut std::ffi::c_void) -> bool;

#[derive(Clone, Copy)]
struct Wakeup(i64, PostObject);

impl Wakeup {
    fn send(self) {
        // Dart_CObject_kNull is tag zero with no payload. Reserve aligned
        // storage for the union too. Dart_PostCObject copies synchronously.
        let mut message = [0_u64; 16];
        // SAFETY: registration requires the VM's thread-safe Dart_PostCObject
        // and message is a live, writable null object for the entire call.
        unsafe { (self.1)(self.0, message.as_mut_ptr().cast()) };
    }
}

pub(crate) struct AsyncRequestSlot {
    wakeup: Mutex<Option<Wakeup>>,
    pub(crate) conn_id: u32,
    pub(crate) cancelled: AtomicBool,
    pub(crate) outcome: Mutex<AsyncRequestOutcome>,
    pub(crate) join_handle: Mutex<Option<JoinHandle<()>>>,
}

impl AsyncRequestSlot {
    pub(crate) fn new(conn_id: u32) -> Self {
        Self {
            conn_id,
            wakeup: Mutex::new(None),
            cancelled: AtomicBool::new(false),
            outcome: Mutex::new(AsyncRequestOutcome::Pending),
            join_handle: Mutex::new(None),
        }
    }

    /// # Safety
    /// The callback must remain valid for the process lifetime and accept a
    /// Dart null object on any worker thread, even if the port has closed.
    pub(crate) unsafe fn subscribe(&self, port: i64, post: PostObject) -> bool {
        // Hold outcome until registration is visible to the producer.
        let Ok(outcome) = self.outcome.lock() else {
            return false;
        };
        if !matches!(*outcome, AsyncRequestOutcome::Pending) {
            return false;
        }
        let Ok(mut wakeup) = self.wakeup.lock() else {
            return false;
        };
        *wakeup = Some(Wakeup(port, post));
        true
    }

    fn notify(&self) {
        let pending = self.wakeup.lock().ok().and_then(|mut slot| slot.take());
        if let Some(wakeup) = pending {
            wakeup.send();
        }
    }

    fn finish(&self, result: Result<Vec<u8>>) {
        if let Ok(mut outcome) = self.outcome.lock() {
            // Cancellation can win while the driver is still running. Never
            // revive a terminal or already-consumed request on late completion.
            if !matches!(*outcome, AsyncRequestOutcome::Pending) {
                return;
            }
            *outcome = if self.cancelled.load(Ordering::SeqCst) {
                AsyncRequestOutcome::Cancelled
            } else {
                AsyncRequestOutcome::Ready(result)
            };
        }
        self.notify();
    }

    fn set_join_handle(&self, handle: JoinHandle<()>) {
        if let Ok(mut h) = self.join_handle.lock() {
            *h = Some(handle);
        }
    }

    fn poll_status(&self) -> AsyncPollOutcome {
        let Ok(outcome) = self.outcome.lock() else {
            return AsyncPollOutcome::Status(ASYNC_STATUS_ERROR);
        };
        let status = match &*outcome {
            AsyncRequestOutcome::Pending => ASYNC_STATUS_PENDING,
            AsyncRequestOutcome::Ready(Ok(_)) => ASYNC_STATUS_READY,
            AsyncRequestOutcome::Ready(Err(error)) => {
                return AsyncPollOutcome::Failed(self.conn_id, error.to_structured());
            }
            AsyncRequestOutcome::Cancelled => ASYNC_STATUS_CANCELLED,
            AsyncRequestOutcome::Consumed => ASYNC_STATUS_ERROR,
        };
        AsyncPollOutcome::Status(status)
    }
}

pub(crate) struct AsyncRequestManager {
    pub(crate) next_request_id: u32,
    pub(crate) requests: HashMap<u32, Arc<AsyncRequestSlot>>,
}

impl AsyncRequestManager {
    pub(crate) fn new() -> Self {
        Self {
            next_request_id: 1,
            requests: HashMap::new(),
        }
    }

    pub(crate) fn allocate_request_id(&mut self) -> Option<u32> {
        if self.requests.len() >= MAX_ASYNC_REQUESTS {
            return None;
        }

        for _ in 0..MAX_ID_ALLOC_ATTEMPTS {
            let id = self.next_request_id;
            self.next_request_id = self.next_request_id.wrapping_add(1);
            if id != 0 && !self.requests.contains_key(&id) {
                return Some(id);
            }
        }
        None
    }

    pub(crate) fn start_request(
        &mut self,
        conn_id: u32,
        sql: String,
        params: Option<Vec<u8>>,
        result_encoding: u32,
        fetch_size: u32,
    ) -> Option<u32> {
        let request_id = self.allocate_request_id()?;
        let slot = Arc::new(AsyncRequestSlot::new(conn_id));
        let slot_for_worker = Arc::clone(&slot);
        let fetch_override =
            crate::engine::core::execution::result_encoding::fetch_size_from_wire(fetch_size);

        let handle = match async_bridge::spawn_blocking_task(move || {
            let result = std::panic::catch_unwind(|| {
                run_async_query(
                    conn_id,
                    &sql,
                    params.as_deref(),
                    result_encoding,
                    fetch_override,
                )
            })
            .unwrap_or_else(|_| {
                Err(OdbcError::InternalError(
                    "Async request task panicked".to_string(),
                ))
            });
            slot_for_worker.finish(result);
        }) {
            Ok(h) => h,
            Err(_) => return None,
        };

        slot.set_join_handle(handle);
        self.requests.insert(request_id, slot);
        Some(request_id)
    }

    pub(crate) fn poll(&self, request_id: u32) -> Option<AsyncPollOutcome> {
        self.requests
            .get(&request_id)
            .map(|slot| slot.poll_status())
    }

    pub(crate) fn cancel(&self, request_id: u32) -> bool {
        let Some(slot) = self.requests.get(&request_id) else {
            return false;
        };
        slot.cancelled.store(true, Ordering::SeqCst);
        if let Ok(handle) = slot.join_handle.lock() {
            if let Some(h) = handle.as_ref() {
                h.abort();
            }
        }
        if let Ok(mut outcome) = slot.outcome.lock() {
            if matches!(*outcome, AsyncRequestOutcome::Pending) {
                *outcome = AsyncRequestOutcome::Cancelled;
            }
        }
        slot.notify();
        true
    }

    pub(crate) fn take_result(&self, request_id: u32) -> Option<(u32, Result<Vec<u8>>)> {
        let slot = self.requests.get(&request_id)?;
        let conn_id = slot.conn_id;
        let Ok(mut outcome) = slot.outcome.lock() else {
            return Some((
                conn_id,
                Err(OdbcError::InternalError(
                    "Async request outcome lock poisoned".to_string(),
                )),
            ));
        };

        let current = std::mem::replace(&mut *outcome, AsyncRequestOutcome::Consumed);
        match current {
            AsyncRequestOutcome::Ready(result) => Some((conn_id, result)),
            AsyncRequestOutcome::Cancelled => Some((
                conn_id,
                Err(OdbcError::InternalError(
                    "Async request cancelled".to_string(),
                )),
            )),
            AsyncRequestOutcome::Pending => {
                *outcome = AsyncRequestOutcome::Pending;
                None
            }
            AsyncRequestOutcome::Consumed => Some((
                conn_id,
                Err(OdbcError::InternalError(
                    "Async request result already consumed".to_string(),
                )),
            )),
        }
    }

    pub(crate) fn restore_result(&self, request_id: u32, result: Result<Vec<u8>>) -> bool {
        let Some(slot) = self.requests.get(&request_id) else {
            return false;
        };
        let Ok(mut outcome) = slot.outcome.lock() else {
            return false;
        };
        *outcome = AsyncRequestOutcome::Ready(result);
        true
    }

    pub(crate) fn free(&mut self, request_id: u32) -> bool {
        let Some(slot) = self.requests.remove(&request_id) else {
            return false;
        };
        slot.notify();
        if let Ok(mut handle) = slot.join_handle.lock() {
            if let Some(h) = handle.take() {
                h.abort();
            }
        }
        true
    }

    pub(crate) fn free_for_connection(&mut self, conn_id: u32) {
        let request_ids: Vec<u32> = self
            .requests
            .iter()
            .filter_map(|(request_id, slot)| (slot.conn_id == conn_id).then_some(*request_id))
            .collect();
        for request_id in request_ids {
            let _ = self.free(request_id);
        }
    }
}

/// Sprint 3 split: dedicated lock for the async-request subsystem.
/// Lives outside of `GlobalState` so polling, cancelling, and freeing
/// async requests no longer contends with the outer mutex used by the
/// rest of the FFI surface.
static ASYNC_REQUESTS: OnceLock<Mutex<AsyncRequestManager>> = OnceLock::new();

/// Returns the process-wide async-request manager mutex.
///
/// The `OnceLock::get_or_init` call is thread-safe — concurrent first
/// callers race on the init closure and only one runs; the others
/// observe the fully-initialised `Mutex<AsyncRequestManager>`. The
/// inner `Mutex` is freshly constructed inside the closure so the lock
/// is usable the instant `get_or_init` returns, with no separate
/// "ready" handshake required.
fn async_requests() -> &'static Mutex<AsyncRequestManager> {
    ASYNC_REQUESTS.get_or_init(|| Mutex::new(AsyncRequestManager::new()))
}

/// Acquire the async-request manager lock. Returns `None` only when the
/// inner mutex is poisoned (treated by FFI guards as an internal error).
/// First-access thread-safety is documented on [`async_requests`].
pub(crate) fn lock_async_requests() -> Option<std::sync::MutexGuard<'static, AsyncRequestManager>> {
    async_requests().lock().ok()
}

pub(crate) const CANCEL_UNSUPPORTED_NATIVE_CODE: i32 = 5001;

/// Sprint 4.2 helper: route a parameterised FFI call through the
/// per-connection `CachedConnection` cache when the parameter buffer
/// describes a plain legacy `ParamValue` list with no NULLs, falling
/// back to the raw-connection dispatcher otherwise.
///
/// The fallback covers:
///
/// - Any DRT1-directed parameter buffer (`OUT` / `INOUT` slots).
/// - Any legacy list that contains at least one `ParamValue::Null`,
///   because the existing `PreparedNullAware` plan needs descriptor
///   lookups (`stmt.parameter_descriptions()`) that the cached
///   prepared-handle path does not perform.
/// - Buffers that fail to deserialise (validation errors are surfaced
///   via the fallback so the existing error reporting path stays
///   responsible for them).
pub(crate) fn try_cached_legacy_params(
    cached: &mut crate::handles::CachedConnection,
    sql: &str,
    params_slice: &[u8],
) -> Result<Vec<u8>> {
    cached.try_execute_param_buffer_with_encoding(sql, params_slice, ResultEncoding::RowMajor, None)
}

/// Cached counterpart of [`try_cached_legacy_params`] that honours the
/// requested wire encoding while reusing prepared handles when eligible.
pub(crate) fn try_cached_params_with_encoding(
    cached: &mut crate::handles::CachedConnection,
    sql: &str,
    params_slice: &[u8],
    encoding: ResultEncoding,
    fetch_size: Option<u32>,
) -> Result<Vec<u8>> {
    if encoding == ResultEncoding::RowMajor && fetch_size.is_none() {
        return try_cached_legacy_params(cached, sql, params_slice);
    }
    cached.try_execute_param_buffer_with_encoding(sql, params_slice, encoding, fetch_size)
}

pub(crate) fn try_cached_params_with_encoding_into<W: std::io::Write>(
    cached: &mut crate::handles::CachedConnection,
    sql: &str,
    params_slice: &[u8],
    encoding: ResultEncoding,
    fetch_size: Option<u32>,
    writer: &mut W,
) -> Result<()> {
    cached.try_execute_param_buffer_with_encoding_into(
        sql,
        params_slice,
        encoding,
        fetch_size,
        writer,
    )
}

/// Build a cache key of the form `"<conn_id>:<table>"` in a single
/// allocation. Replaces the previous `conn_id.to_string()` + `String`
/// concatenation that did two allocations per catalog lookup (sprint 1
/// follow-up B8).
pub(crate) fn build_catalog_cache_key(conn_id: u32, table: &str) -> String {
    use std::fmt::Write;
    // `u32::MAX` formats to 10 chars; the `+ 1` accounts for the colon
    // separator, and the `table.len()` reservation matches the worst
    // case so `write!` never needs to realloc.
    let mut key = String::with_capacity(10 + 1 + table.len());
    // `write!` on `String` is infallible (`fmt::Error` is impossible for
    // an in-memory writer); the `expect` documents that invariant.
    write!(&mut key, "{}:{}", conn_id, table).expect("formatting into String never fails");
    key
}

pub(crate) fn validate_param_buffer_shape(
    params_buffer: *const u8,
    params_len: c_uint,
) -> std::result::Result<(), &'static str> {
    if params_buffer.is_null() {
        if params_len > 0 {
            Err("params_buffer is null but params_len is greater than zero")
        } else {
            Ok(())
        }
    } else {
        Ok(())
    }
}

/// Borrows an optional FFI parameter buffer only for the callback duration.
///
/// # Safety
///
/// When `params_buffer` is non-null and `params_len > 0`, the caller must
/// guarantee the memory is valid for reads of `params_len` bytes for the full
/// duration of `callback`. The callback must not store the borrowed slice.
pub(crate) unsafe fn with_optional_param_buffer<R>(
    params_buffer: *const u8,
    params_len: c_uint,
    callback: impl FnOnce(&[u8]) -> R,
) -> std::result::Result<R, &'static str> {
    validate_param_buffer_shape(params_buffer, params_len)?;
    if params_buffer.is_null() || params_len == 0 {
        return Ok(callback(&[]));
    }

    // SAFETY: guaranteed by the caller contract above; the slice is scoped to
    // this function and cannot outlive the callback invocation.
    let params = unsafe { std::slice::from_raw_parts(params_buffer, params_len as usize) };
    Ok(callback(params))
}

/// Copies an optional FFI parameter buffer for work that outlives the FFI call.
///
/// # Safety
///
/// Same caller obligations as [`with_optional_param_buffer`].
pub(crate) unsafe fn read_param_buffer_owned(
    params_buffer: *const u8,
    params_len: c_uint,
) -> std::result::Result<Vec<u8>, &'static str> {
    // SAFETY: forwarded from this function's safety contract. The callback
    // copies immediately, so no borrowed FFI pointer escapes.
    unsafe { with_optional_param_buffer(params_buffer, params_len, |params| params.to_vec()) }
}

pub(crate) fn set_invalid_param_buffer_error(state: &mut GlobalState, conn_id: u32, message: &str) {
    set_connection_error(state, conn_id, message.to_string());
}

pub(crate) fn serialize_audit_events(
    events: Vec<crate::security::audit::AuditEvent>,
) -> Result<Vec<u8>> {
    let serialized_events: Vec<serde_json::Value> = events
        .into_iter()
        .map(|event| {
            let timestamp_ms = event
                .timestamp
                .duration_since(UNIX_EPOCH)
                .map(|duration| duration.as_millis() as u64)
                .unwrap_or(0);

            serde_json::json!({
                "timestamp_ms": timestamp_ms,
                "event_type": event.event_type,
                "connection_id": event.connection_id,
                "query": event.query,
                "metadata": event.metadata,
            })
        })
        .collect();

    serde_json::to_vec(&serialized_events).map_err(|error| {
        OdbcError::InternalError(format!("Failed to serialize audit events: {}", error))
    })
}

pub(crate) fn serialize_audit_status(
    audit_logger: &crate::security::AuditLogger,
) -> Result<Vec<u8>> {
    let payload = serde_json::json!({
        "enabled": audit_logger.is_enabled(),
        "event_count": audit_logger.event_count(),
    });

    serde_json::to_vec(&payload).map_err(|error| {
        OdbcError::InternalError(format!("Failed to serialize audit status: {}", error))
    })
}

#[cfg(test)]
mod notification_tests {
    use super::*;
    use std::sync::atomic::AtomicUsize;
    static NOTICES: AtomicUsize = AtomicUsize::new(0);
    extern "C" fn dropped_notice(_port: i64, _message: *mut std::ffi::c_void) -> bool {
        NOTICES.fetch_add(1, Ordering::SeqCst);
        false
    }

    #[test]
    fn should_not_restore_a_consumed_cancellation_when_the_worker_finishes_late() {
        let mut manager = AsyncRequestManager::new();
        let slot = Arc::new(AsyncRequestSlot::new(42));
        manager.requests.insert(1, Arc::clone(&slot));
        assert!(manager.cancel(1));
        assert!(manager.take_result(1).unwrap().1.is_err());
        slot.finish(Ok(vec![1]));
        assert!(matches!(
            *slot.outcome.lock().unwrap(),
            AsyncRequestOutcome::Consumed
        ));
    }

    #[test]
    fn should_keep_result_pollable_after_failed_delivery_and_cancel_once() {
        let mut manager = AsyncRequestManager::new();
        let slot = Arc::new(AsyncRequestSlot::new(42));
        manager.requests.insert(1, Arc::clone(&slot));
        // SAFETY: the static stub ignores its arguments and uses an atomic.
        assert!(unsafe { slot.subscribe(7, dropped_notice) });
        assert!(manager.cancel(1));
        // SAFETY: the static stub ignores its arguments and uses an atomic.
        assert!(!unsafe { slot.subscribe(8, dropped_notice) });
        assert!(matches!(
            manager.poll(1),
            Some(AsyncPollOutcome::Status(ASYNC_STATUS_CANCELLED))
        ));
        assert!(manager.free(1));
        assert_eq!(NOTICES.load(Ordering::SeqCst), 1);
        let ready = AsyncRequestSlot::new(42);
        *ready.outcome.lock().unwrap() = AsyncRequestOutcome::Ready(Ok(vec![2]));
        // SAFETY: the static stub ignores its arguments and uses an atomic.
        assert!(!unsafe { ready.subscribe(7, dropped_notice) });
        assert!(matches!(
            ready.poll_status(),
            AsyncPollOutcome::Status(ASYNC_STATUS_READY)
        ));
    }
}
