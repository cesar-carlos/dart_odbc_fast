//! FFI `xa` tests.

#![allow(unused_imports)]

use crate::ffi::bulk::row_chunk_ranges;
#[cfg(feature = "sqlserver-bcp")]
use crate::ffi::bulk::slice_payload_rows;
use crate::ffi::connection::validate_connection_string_format;
use crate::ffi::global::*;
use crate::ffi::prelude::*;
use crate::ffi::state;
use crate::ffi::xa::xa_read_buffer;
use crate::ffi::*;
use crate::protocol::{
    serialize_bulk_insert_payload, serialize_bulk_insert_payload_v2, serialize_params,
    BulkColumnData, BulkColumnSpec, BulkColumnType, BulkInsertPayload, ParamValue,
};
use serde_json::Value;
use serial_test::serial;
use std::ffi::CString;
use std::os::raw::{c_char, c_int, c_uint};
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::{Arc, Barrier, Mutex, OnceLock};
use std::time::Duration;

use super::support::{
    ffi_test_dsn, ffi_test_dsn_is_sql_server, get_last_error, next_test_invalid_id,
    structured_error_test_lock, trigger_structured_cancel_unsupported_error,
    with_structured_error_test_isolation, TEST_INVALID_ID,
};

#[test]
fn should_read_xa_buffer_as_empty_when_null_and_zero_length() {
    assert_eq!(xa_read_buffer(std::ptr::null(), 0), Some(Vec::new()));
    assert_eq!(xa_read_buffer(std::ptr::null(), 1), None);
}

#[test]
fn should_reject_xa_read_buffer_when_length_exceeds_max_component() {
    assert_eq!(
        xa_read_buffer(std::ptr::null(), crate::ffi::xa::XA_MAX_COMPONENT_LEN + 1),
        None
    );
    let data = [0u8; 8];
    assert_eq!(
        xa_read_buffer(data.as_ptr(), crate::ffi::xa::XA_MAX_COMPONENT_LEN + 1),
        None
    );
}

#[test]
fn should_copy_xa_buffer_bytes_when_pointer_valid() {
    let data = [1u8, 2, 3];
    assert_eq!(
        xa_read_buffer(data.as_ptr(), data.len() as c_uint),
        Some(vec![1, 2, 3])
    );
}

#[test]
#[serial(ffi_pool_txn)]
fn should_keep_xa_phase_handles_when_the_postgres_connection_is_lost() {
    if ffi_test_dsn().is_none() {
        eprintln!("Skipping: live tests disabled");
        return;
    }
    let Ok(dsn) = std::env::var("ODBC_TEST_PG_DSN") else {
        eprintln!("Skipping: ODBC_TEST_PG_DSN not set");
        return;
    };
    assert!(dsn.to_ascii_lowercase().contains("postgresql"));
    assert_eq!(odbc_init(), 0);
    let dsn = CString::new(dsn).expect("postgres dsn");
    for (phase, finish) in [
        ("active", odbc_xa_end as extern "C" fn(u32) -> i32),
        ("active", odbc_xa_rollback_active),
        ("active", odbc_xa_commit_one_phase),
        ("idle", odbc_xa_prepare),
        ("prepared", odbc_xa_commit_prepared),
        ("prepared", odbc_xa_rollback_prepared),
    ] {
        let conn = odbc_connect(dsn.as_ptr());
        assert_ne!(conn, 0);
        // A prepared branch may be adopted without submitting another PREPARE.
        // Use a unique absent XID so no durable transaction can be stranded.
        let xid = format!("lost-{conn}-{}", std::process::id());
        let start = if phase == "prepared" {
            odbc_xa_resume_prepared
        } else {
            odbc_xa_start
        };
        let id = start(
            conn,
            42,
            xid.as_ptr(),
            xid.len() as u32,
            std::ptr::null(),
            0,
        );
        assert_ne!(id, 0);
        if phase == "idle" {
            assert_eq!(odbc_xa_end(id), 0);
        }
        assert_eq!(odbc_disconnect(conn), 0);
        assert_eq!(finish(id), 1);
        match phase {
            "prepared" => assert!(state::remove_prepared(id).is_some()),
            "idle" => assert!(state::remove_preparing(id).is_some()),
            _ => assert!(state::remove_active(id).is_some()),
        }
    }
}
