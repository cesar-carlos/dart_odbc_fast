use std::sync::Arc;

use super::super::global::*;
use super::super::prelude::*;
use crate::ffi::state;

pub(super) fn pool_health_check(pool_id: c_uint) -> c_int {
    let Some(pool) = state::with_pool_maps_mut(|maps| maps.reserve_checkout(pool_id)).flatten()
    else {
        if let Some(mut gs) = try_lock_global_state() {
            set_error(&mut gs, format!("Invalid pool ID: {}", pool_id));
        }
        return -1;
    };
    let _checkout = super::checkout_checkin::PendingCheckoutGuard(pool_id);

    match pool.check_health() {
        Ok(()) => 1,
        Err(error) => {
            if let Some(mut gs) = try_lock_global_state() {
                set_operation_error(&mut gs, None, "odbc_pool_health_check", error);
            }
            0
        }
    }
}

pub(super) fn pool_get_state(
    pool_id: c_uint,
    out_size: *mut c_uint,
    out_idle: *mut c_uint,
) -> c_int {
    if out_size.is_null() || out_idle.is_null() {
        return -1;
    }

    let Some(pool) = state::get_pool(pool_id) else {
        if let Some(mut gs) = try_lock_global_state() {
            set_error(&mut gs, format!("Invalid pool ID: {}", pool_id));
        }
        // SAFETY: `out_size` and `out_idle` are non-null (checked above).
        unsafe {
            *out_size = 0;
            *out_idle = 0;
        }
        return -1;
    };

    let pool_state = pool.state();
    let max_size = pool.max_size();

    // `out_size` reports configured capacity; `out_idle` matches r2d2 idle count
    // (same source as `odbc_pool_get_state_json`'s `idle_connections` field).
    let idle = pool_state.idle;

    // SAFETY: `out_size` and `out_idle` are non-null (checked above); each
    // write covers a single `c_uint`-sized slot as guaranteed by the caller.
    unsafe {
        *out_size = max_size;
        *out_idle = idle;
    }

    0
}

pub(super) fn pool_get_state_json(
    pool_id: c_uint,
    buffer: *mut u8,
    buffer_len: c_uint,
    out_written: *mut c_uint,
) -> c_int {
    if buffer.is_null() || out_written.is_null() {
        return -1;
    }

    let Some(pool) = state::get_pool(pool_id) else {
        if let Some(mut gs) = try_lock_global_state() {
            set_error(&mut gs, format!("Invalid pool ID: {}", pool_id));
        }
        set_out_written_zero(out_written);
        return -1;
    };

    let pool_state = pool.state();
    let total = pool_state.size;
    let idle = pool_state.idle;
    let active = total.saturating_sub(idle);
    let max_size = pool.max_size();

    let Some(lifecycle) = state::with_pool_maps_mut(|maps| {
        (
            maps.pooled_connection_ids_for_pool(pool_id).len(),
            maps.has_pending_checkout(pool_id),
            maps.has_pending_release(pool_id),
        )
    }) else {
        set_out_written_zero(out_written);
        return -1;
    };
    let json = format!(
        r#"{{"total_connections":{},"idle_connections":{},"active_connections":{},"max_size":{},"wait_count":0,"wait_time_ms":0,"max_wait_time_ms":0,"avg_wait_time_ms":0,"checked_out_count":{},"checkout_pending":{},"release_pending":{}}}"#,
        total, idle, active, max_size, lifecycle.0, lifecycle.1, lifecycle.2
    );

    let bytes = json.as_bytes();
    let needed = bytes.len() + 1;

    if (buffer_len as usize) < needed {
        set_out_written_needed(out_written, needed);
        return -2;
    }

    // SAFETY: `buffer` and `out_written` are non-null (checked above);
    // `bytes.len() + 1 <= buffer_len` (checked above); `buffer.add(bytes.len())`
    // points to the null-terminator slot which is within the allocation.
    unsafe {
        std::ptr::copy_nonoverlapping(bytes.as_ptr(), buffer, bytes.len());
        *buffer.add(bytes.len()) = 0;
        *out_written = bytes.len() as c_uint;
    }

    0
}

pub(super) fn pool_set_size(pool_id: c_uint, new_max_size: c_uint) -> c_int {
    if new_max_size == 0 {
        if let Some(mut gs) = try_lock_global_state() {
            set_error(&mut gs, "Pool size must be positive".into());
        }
        return -1;
    }

    let pool = {
        // Lock order: transactions → pools.
        let Some(result) = state::with_transaction_maps_mut(|txn_maps| {
            let begins = txn_maps.begins_snapshot();
            state::with_pool_maps_mut(|maps| {
                let Some(pool) = maps.get_pool(pool_id).cloned() else {
                    return Err("invalid");
                };
                if maps.has_checked_out(pool_id) {
                    return Err("checked_out");
                }
                if maps.pool_busy_count(pool_id) > 0 {
                    return Err("busy");
                }
                if maps.has_pending_checkout(pool_id) || maps.has_pending_release(pool_id) {
                    return Err("busy");
                }
                if maps.has_begin_in_progress(pool_id, &begins)
                    || maps
                        .pooled_connection_ids_for_pool(pool_id)
                        .iter()
                        .any(|&cid| txn_maps.operation_in_progress(cid))
                {
                    return Err("begin");
                }
                if !maps.reserve_resize(pool_id) {
                    return Err("busy");
                }
                Ok(pool)
            })
            .unwrap_or(Err("gone"))
        }) else {
            return -1;
        };
        match result {
            Ok(pool) => pool,
            Err("invalid") => {
                if let Some(mut gs) = try_lock_global_state() {
                    set_error(&mut gs, format!("Invalid pool ID: {}", pool_id));
                }
                return -1;
            }
            Err("checked_out") => {
                if let Some(mut gs) = try_lock_global_state() {
                    set_error(
                        &mut gs,
                        "Cannot resize pool while connections are checked out".to_string(),
                    );
                }
                return -1;
            }
            Err("begin") => {
                if let Some(mut gs) = try_lock_global_state() {
                    set_error(
                        &mut gs,
                        "Cannot resize pool while transaction begin is in progress".to_string(),
                    );
                }
                return -1;
            }
            Err(_) => {
                if let Some(mut gs) = try_lock_global_state() {
                    set_error(
                        &mut gs,
                        "Cannot resize pool while connections are executing".to_string(),
                    );
                }
                return -1;
            }
        }
    };
    let _resize = super::checkout_checkin::ResizeGuard(pool_id);

    let replacement = match pool.recreate_with_max_size(new_max_size) {
        Ok(pool) => pool,
        Err(e) => {
            if let Some(mut gs) = try_lock_global_state() {
                set_operation_error(&mut gs, None, "odbc_pool_set_size", e);
            }
            return -1;
        }
    };

    // Lock order: transactions → pools.
    let Some(result) = state::with_transaction_maps_mut(|txn_maps| {
        let begins = txn_maps.begins_snapshot();
        state::with_pool_maps_mut(|maps| {
            if maps.has_checked_out(pool_id)
                || maps.pool_busy_count(pool_id) > 0
                || maps.has_pending_checkout(pool_id)
                || maps.has_pending_release(pool_id)
            {
                return Err("busy");
            }
            if maps.has_begin_in_progress(pool_id, &begins)
                || maps
                    .pooled_connection_ids_for_pool(pool_id)
                    .iter()
                    .any(|&cid| txn_maps.operation_in_progress(cid))
            {
                return Err("begin");
            }
            if !maps
                .get_pool(pool_id)
                .is_some_and(|current| Arc::ptr_eq(current, &pool))
            {
                return Err("closed");
            }
            Ok(maps.insert_pool(pool_id, Arc::new(replacement)))
        })
        .unwrap_or(Err("gone"))
    }) else {
        return -1;
    };
    match result {
        Ok(previous) => {
            drop(previous);
            0
        }
        Err("busy") => {
            if let Some(mut gs) = try_lock_global_state() {
                set_error(
                    &mut gs,
                    "Cannot resize pool while connections are checked out or executing".to_string(),
                );
            }
            -1
        }
        Err("begin") => {
            if let Some(mut gs) = try_lock_global_state() {
                set_error(
                    &mut gs,
                    "Cannot resize pool while transaction begin is in progress".to_string(),
                );
            }
            -1
        }
        Err(_) => {
            // Pool was closed or invalidated between the two lock acquisitions.
            // The newly-recreated pool object is discarded here; the resize is
            // effectively a no-op because the pool no longer exists.
            if let Some(mut gs) = try_lock_global_state() {
                set_error(
                    &mut gs,
                    format!(
                        "Pool {} was closed while resize was in progress; resize aborted",
                        pool_id
                    ),
                );
            }
            -1
        }
    }
}
