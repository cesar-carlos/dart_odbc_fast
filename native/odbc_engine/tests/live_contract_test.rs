//! Strict driver contracts. Run serially against a disposable database only.
//! Unlike optional smoke tests, an explicit run fails on missing prerequisites.
use odbc_engine::ffi::*;
use odbc_engine::protocol::{serialize_params, ParamValue};
use std::ffi::CString;
use std::time::{SystemTime, UNIX_EPOCH};

struct Session(u32);

impl Session {
    fn open() -> Self {
        assert_eq!(std::env::var("ENABLE_E2E_TESTS").as_deref(), Ok("1"));
        let dsn = std::env::var("ODBC_TEST_DSN").expect("disposable ODBC_TEST_DSN");
        assert!(!dsn.is_empty());
        let conn = CString::new(dsn).expect("DSN without interior NUL");
        assert_eq!(odbc_init(), 0);
        let id = odbc_connect(conn.as_ptr());
        assert_ne!(id, 0, "live ODBC connection required");
        Self(id)
    }
}

impl Drop for Session {
    fn drop(&mut self) {
        let status = odbc_disconnect(self.0);
        if !std::thread::panicking() {
            assert_eq!(status, 0, "release live session");
        }
    }
}

#[test]
#[ignore = "requires disposable SQL Server"]
fn should_not_execute_multi_stream_when_parameter_storage_is_missing() {
    let session = Session::open();
    for start in [
        odbc_stream_multi_start_batched_params_options,
        odbc_stream_multi_start_async_params_options,
    ] {
        let stream = start(
            session.0,
            c"SELECT 1".as_ptr(),
            std::ptr::null(),
            4,
            1,
            64,
            0,
        );
        if stream != 0 {
            drain(stream, false);
        }
        assert_eq!(
            stream, 0,
            "a missing buffer must not become a parameterless query"
        );
        let empty = start(
            session.0,
            c"SELECT 1".as_ptr(),
            std::ptr::null(),
            0,
            1,
            64,
            0,
        );
        assert!(!drain(empty, false).is_empty());
    }
}

#[test]
#[ignore = "requires disposable SQL Server"]
fn should_preserve_driver_fields_when_buffered_stream_start_fails() {
    let session = Session::open();
    assert_eq!(
        odbc_stream_start(
            session.0,
            c"SELECT * FROM #missing_stream_source".as_ptr(),
            64
        ),
        0
    );
    let mut bytes = [0_u8; 4096];
    let mut written = 0;
    assert_eq!(
        odbc_get_structured_error_for_connection(
            session.0,
            bytes.as_mut_ptr(),
            bytes.len() as u32,
            &mut written
        ),
        0
    );
    let diagnostic = odbc_engine::StructuredError::deserialize(&bytes[..written as usize])
        .expect("structured SQL Server diagnostic");
    assert_eq!(&diagnostic.sqlstate, b"42S02");
    assert_eq!(diagnostic.native_code, 208);
}

#[test]
fn should_reject_invalid_xa_inputs_without_creating_a_handle() {
    let null = std::ptr::null();
    for start in [odbc_xa_start, odbc_xa_resume_prepared] {
        assert_eq!(start(0, 42, null, 1, null, 0), 0);
        assert_eq!(start(0, 42, b"x".as_ptr(), 1, null, 1), 0);
        assert_eq!(start(0, 42, b"x".as_ptr(), 1, null, 0), 0);
    }
    assert_eq!(odbc_xa_recover_count(0), -1);
    for finish in [
        odbc_xa_end,
        odbc_xa_prepare,
        odbc_xa_commit_one_phase,
        odbc_xa_rollback_active,
        odbc_xa_commit_prepared,
        odbc_xa_rollback_prepared,
    ] {
        assert_ne!(finish(0), 0);
    }
}

#[test]
#[ignore = "requires isolated PostgreSQL with max_prepared_transactions > 0"]
fn should_recover_only_the_prepared_branch_when_postgres_reconnects() {
    let session = Session::open();
    let conn = session.0;
    let initial = odbc_xa_recover_count(conn);
    assert!(initial >= 0);
    let seed = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .expect("clock")
        .as_nanos();
    let xid = format!("odbc-{seed}");
    let len = xid.len() as u32;
    let branch = b"abc";
    let start = || {
        let id = odbc_xa_start(conn, 42, xid.as_ptr(), len, branch.as_ptr(), 3);
        assert_ne!(id, 0);
        id
    };
    for finish in [odbc_xa_commit_one_phase, odbc_xa_rollback_active] {
        let id = start();
        assert_ne!(odbc_xa_prepare(id), 0);
        assert_eq!(finish(id), 0);
        assert_ne!(finish(id), 0);
        assert_eq!(odbc_xa_recover_count(conn), initial);
    }
    let prepare = || {
        let id = start();
        assert_eq!(odbc_xa_end(id), 0);
        assert_ne!(odbc_xa_end(id), 0);
        assert_eq!(odbc_xa_prepare(id), 0);
        id
    };
    let first = prepare();
    assert_eq!(odbc_xa_commit_prepared(first), 0);
    assert_ne!(odbc_xa_commit_prepared(first), 0);
    let _second = prepare();
    drop(session);
    let next = Session::open();
    let count = odbc_xa_recover_count(next.0);
    assert_eq!(count, initial + 1);
    let mut found = false;
    for i in 0..count as u32 {
        let (mut fmt, mut global_len, mut branch_len) = (0, 0, 0);
        let mut global = [0; 64];
        let mut qualifier = [0; 64];
        let mut read = |g, b| {
            odbc_xa_recover_get(
                i,
                &mut fmt,
                global.as_mut_ptr(),
                g,
                &mut global_len,
                qualifier.as_mut_ptr(),
                b,
                &mut branch_len,
            )
        };
        assert_eq!(read(64, 64), 0);
        if &global[..global_len as usize] == xid.as_bytes() {
            assert_eq!(fmt, 42);
            assert_eq!(&qualifier[..branch_len as usize], branch);
            for (g, b) in [(len - 1, 64), (64, 2)] {
                assert_ne!(
                    odbc_xa_recover_get(
                        i,
                        &mut fmt,
                        global.as_mut_ptr(),
                        g,
                        &mut global_len,
                        qualifier.as_mut_ptr(),
                        b,
                        &mut branch_len
                    ),
                    0
                );
                assert_eq!((global_len, branch_len), (len, 3));
            }
            found = true;
        }
    }
    assert!(found);
    let adopted = odbc_xa_resume_prepared(next.0, 42, xid.as_ptr(), len, branch.as_ptr(), 3);
    assert_ne!(adopted, 0);
    assert_eq!(odbc_xa_rollback_prepared(adopted), 0);
    assert_ne!(odbc_xa_rollback_prepared(adopted), 0);
    assert_eq!(odbc_xa_recover_count(next.0), initial);
}

#[test]
#[ignore = "requires a disposable SQL Server"]
fn should_preserve_stream_payload_when_ffi_caller_resizes_the_buffer() {
    let session = Session::open();
    let sql = c"SELECT CAST(? AS INT) AS n UNION ALL SELECT 82";
    let multi = c"SELECT CAST(? AS INT) AS n; SELECT 82 AS n";
    let params = serialize_params(&[ParamValue::Integer(41)]);
    for (start, query) in [
        (
            odbc_stream_start_batched_params_options as extern "C" fn(_, _, _, _, _, _, _) -> _,
            sql,
        ),
        (odbc_stream_start_async_params_options, sql),
        (odbc_stream_multi_start_batched_params_options, multi),
        (odbc_stream_multi_start_async_params_options, multi),
    ] {
        for encoding in 0..=2 {
            let open = || {
                start(
                    session.0,
                    query.as_ptr(),
                    params.as_ptr(),
                    params.len() as u32,
                    1,
                    4096,
                    encoding,
                )
            };
            let expected = drain(open(), false);
            assert!(!expected.is_empty());
            assert_eq!(drain(open(), true), expected);
        }
    }
}

fn drain(stream: u32, small_first: bool) -> Vec<u8> {
    assert_ne!(stream, 0);
    let mut data = Vec::new();
    let (mut size, mut more) = (0, 1);
    let mut buf = [0; 8192];
    if small_first {
        assert_eq!(
            odbc_stream_fetch(stream, buf.as_mut_ptr(), 1, &mut size, &mut more),
            0
        );
        assert_eq!(size, 1);
        data.push(buf[0]);
        assert_eq!(more, 1);
    }
    for _ in 0..100 {
        assert_eq!(
            odbc_stream_fetch(
                stream,
                buf.as_mut_ptr(),
                buf.len() as u32,
                &mut size,
                &mut more
            ),
            0
        );
        data.extend_from_slice(&buf[..size as usize]);
        if more == 0 {
            break;
        }
    }
    assert_eq!(more, 0);
    assert_eq!(odbc_stream_close(stream), 0);
    assert_ne!(odbc_stream_close(stream), 0);
    data
}

fn directed_integer(direction: u8, value: i32) -> Vec<u8> {
    let mut data = b"DRT1".to_vec();
    data.extend_from_slice(&1u32.to_le_bytes());
    data.push(direction);
    data.extend(ParamValue::Integer(value).serialize());
    data
}

#[test]
#[ignore = "requires disposable SQL Server"]
fn should_accept_only_input_parameters_in_buffered_and_streamed_multi_results() {
    let session = Session::open();
    let sql = c"SELECT CAST(? AS int) AS n; SELECT 7 AS other";
    let legacy = serialize_params(&[ParamValue::Integer(42)]);
    let input = directed_integer(0, 42);
    let output = directed_integer(1, 42);
    let inout = directed_integer(2, 42);
    let malformed = &input[..input.len() - 1];
    let buffered = |params: &[u8]| {
        let mut bytes = [0; 4096];
        let mut written = 0;
        let rc = odbc_exec_query_multi_params(
            session.0,
            sql.as_ptr(),
            params.as_ptr(),
            params.len() as u32,
            bytes.as_mut_ptr(),
            bytes.len() as u32,
            &mut written,
        );
        (rc, bytes[..written as usize].to_vec())
    };
    let (rc, expected) = buffered(&legacy);
    assert_eq!(rc, 0);
    assert!(!expected.is_empty());
    assert_eq!(buffered(&input), (0, expected));
    for invalid in [&output[..], &inout, malformed] {
        assert_eq!(buffered(invalid), (-1, vec![]));
    }
    for start in [
        odbc_stream_multi_start_batched_params_options,
        odbc_stream_multi_start_async_params_options,
    ] {
        let open = |params: &[u8]| {
            start(
                session.0,
                sql.as_ptr(),
                params.as_ptr(),
                params.len() as u32,
                1,
                64,
                0,
            )
        };
        let expected = drain(open(&legacy), false);
        for invalid in [&output[..], &inout, malformed] {
            let stream = open(invalid);
            assert_ne!(stream, 0, "decoding is performed in the worker");
            let (mut buf, mut size, mut more) = ([0; 128], 0, 0);
            let rc = odbc_stream_fetch(stream, buf.as_mut_ptr(), 128, &mut size, &mut more);
            assert_eq!(odbc_stream_close(stream), 0);
            assert_eq!((rc, size), (-1, 0));
        }
        assert_eq!(drain(open(&input), false), expected);
    }
}

#[test]
#[ignore = "requires disposable SQL Server"]
fn should_keep_row_counts_and_continuation_batches_in_multi_stream_order() {
    let session = Session::open();
    let sql = c"DECLARE @t TABLE(n int); INSERT INTO @t VALUES (1),(2); SELECT n FROM @t ORDER BY n; UPDATE @t SET n=3 WHERE n=1; SELECT COUNT(*) AS n FROM @t";
    for start in [
        odbc_stream_multi_start_batched_options,
        odbc_stream_multi_start_async_options,
    ] {
        let bytes = drain(start(session.0, sql.as_ptr(), 1, 64, 0), false);
        let mut frames = Vec::new();
        let mut remaining = &bytes[..];
        while !remaining.is_empty() {
            let len = u32::from_le_bytes(remaining[1..5].try_into().expect("frame size")) as usize;
            let payload = &remaining[5..5 + len];
            let count = (remaining[0] == 1)
                .then(|| i64::from_le_bytes(payload.try_into().expect("row count")));
            frames.push((remaining[0], count));
            remaining = &remaining[5 + len..];
        }
        assert_eq!(
            frames,
            [(1, Some(2)), (0, None), (2, None), (1, Some(1)), (0, None)]
        );
    }
}

#[test]
#[ignore = "requires disposable SQL Server"]
fn should_propagate_late_sql_server_errors_after_delivering_a_result_set() {
    let session = Session::open();
    for start in [
        odbc_stream_multi_start_batched,
        odbc_stream_multi_start_async,
    ] {
        let stream = start(
            session.0,
            c"SELECT 1 AS n; RAISERROR('stream rejected', 16, 1)".as_ptr(),
            4096,
        );
        assert_ne!(stream, 0);
        let (mut buf, mut size, mut more) = ([0; 4096], 0, 0);
        assert_eq!(
            odbc_stream_fetch(stream, buf.as_mut_ptr(), 4096, &mut size, &mut more),
            0
        );
        assert!(size > 5);
        assert_eq!((buf[0], more), (0, 1));
        let rc = odbc_stream_fetch(stream, buf.as_mut_ptr(), 4096, &mut size, &mut more);
        assert_eq!(odbc_stream_close(stream), 0);
        assert_eq!(rc, -1);
        assert_eq!(
            (size, more),
            (0, 0),
            "a failed fetch must not report the previous frame"
        );
        let mut written = 0;
        assert_eq!(
            odbc_get_structured_error_for_connection(
                session.0,
                buf.as_mut_ptr(),
                4096,
                &mut written
            ),
            0
        );
        let error = odbc_engine::StructuredError::deserialize(&buf[..written as usize])
            .expect("late diagnostic");
        assert_eq!(error.native_code, 50000);
        assert!(error.message.contains("stream rejected"));
    }
}

#[test]
#[ignore = "requires disposable SQL Server"]
fn should_preserve_per_chunk_diagnostics_when_parallel_pool_writes_fail() {
    use odbc_engine::protocol::{
        serialize_bulk_insert_payload_v2, BulkColumnData, BulkColumnSpec, BulkColumnType,
        BulkInsertPayload,
    };

    assert_eq!(std::env::var("ENABLE_E2E_TESTS").as_deref(), Ok("1"));
    let dsn =
        CString::new(std::env::var("ODBC_TEST_DSN").expect("SQL Server DSN")).expect("test DSN");
    assert_eq!(odbc_init(), 0);
    let pool = odbc_pool_create(dsn.as_ptr(), 2);
    assert_ne!(pool, 0);
    let seed = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .expect("clock")
        .as_nanos();
    let mut payload = BulkInsertPayload {
        table: format!("missing_bulk_{seed}"),
        columns: vec![BulkColumnSpec {
            name: "id".into(),
            col_type: BulkColumnType::I32,
            nullable: false,
            max_len: 0,
        }],
        row_count: 2,
        column_data: vec![BulkColumnData::I32 {
            values: vec![1, 2],
            null_bitmap: None,
        }],
    };
    let wire = serialize_bulk_insert_payload_v2(&payload).expect("valid two-row batch");
    let mut rows = u32::MAX;
    let mut report = [0; 4096];
    let insert = |data: &[u8], rows: &mut u32, report: &mut [u8]| {
        odbc_bulk_insert_parallel_v2(
            pool,
            data.as_ptr(),
            data.len() as u32,
            2,
            rows,
            report.as_mut_ptr(),
            report.len() as u32,
        )
    };
    assert_eq!(insert(&wire[..wire.len() - 1], &mut rows, &mut report), -1);
    let written = insert(&wire, &mut rows, &mut report);
    assert!(written > 25, "expected chunk diagnostics");
    assert_eq!(rows, 0);
    assert_eq!(&report[..4], &2u32.to_le_bytes());
    let mut records = &report[4..written as usize];
    for chunk in 0..2u32 {
        assert_eq!(&records[..4], &chunk.to_le_bytes());
        let len = u32::from_le_bytes(records[13..17].try_into().expect("message length")) as usize;
        let diagnostic = odbc_engine::StructuredError::deserialize(&records[4..17 + len])
            .expect("structured chunk diagnostic");
        assert_eq!(diagnostic.native_code, 208);
        assert_eq!(&diagnostic.sqlstate, b"42S02");
        records = &records[17 + len..];
    }
    assert!(records.is_empty());
    assert_eq!(
        odbc_bulk_insert_parallel(
            pool,
            std::ptr::null(),
            std::ptr::null(),
            0,
            wire.as_ptr(),
            wire.len() as u32,
            2,
            &mut rows
        ),
        -1
    );
    let mut text = [0u8; 2048];
    let length = odbc_get_error(text.as_mut_ptr().cast(), text.len() as u32);
    assert!(length > 0);
    let message = String::from_utf8_lossy(&text[..length as usize]);
    assert!(message.contains("chunk[0]") && message.contains("chunk[1]"));
    payload.row_count = 0;
    payload.column_data.clear();
    let empty = serialize_bulk_insert_payload_v2(&payload).expect("schema only");
    rows = 42;
    assert_eq!(insert(&empty, &mut rows, &mut report), 0);
    assert_eq!(rows, 0);
    assert_eq!(odbc_pool_close(pool), 0);
}

#[test]
#[ignore = "requires disposable SQL Server"]
fn should_return_pool_capacity_after_batched_and_async_streams() {
    assert_eq!(std::env::var("ENABLE_E2E_TESTS").as_deref(), Ok("1"));
    let dsn =
        CString::new(std::env::var("ODBC_TEST_DSN").expect("SQL Server DSN")).expect("valid DSN");
    assert_eq!(odbc_init(), 0);
    let pool = odbc_pool_create(dsn.as_ptr(), 1);
    assert_ne!(pool, 0);
    let connection = odbc_pool_get_connection(pool);
    assert_ne!(connection, 0);
    assert_ne!(odbc_pool_set_size(pool, 2), 0);
    // Unread batches hold the reservation until the caller starts draining.
    let stream = odbc_stream_start_async(
        connection,
        c"SELECT 1 AS n UNION ALL SELECT 2 UNION ALL SELECT 3".as_ptr(),
        1,
        4096,
    );
    assert_ne!(stream, 0);
    assert_ne!(odbc_pool_close(pool), 0);
    assert_ne!(odbc_pool_release_connection(connection), 0);
    assert!(!drain(stream, false).is_empty());
    let direct = Session::open();
    let params = serialize_params(&[ParamValue::Integer(12)]);
    for (start, query) in [
        (
            odbc_stream_start_batched_params_options as extern "C" fn(_, _, _, _, _, _, _) -> _,
            c"SELECT CAST(? AS INT) AS n",
        ),
        (
            odbc_stream_start_async_params_options,
            c"SELECT CAST(? AS INT) AS n",
        ),
        (
            odbc_stream_multi_start_batched_params_options,
            c"SELECT CAST(? AS INT) AS n; SELECT 55 AS n",
        ),
        (
            odbc_stream_multi_start_async_params_options,
            c"SELECT CAST(? AS INT) AS n; SELECT 55 AS n",
        ),
    ] {
        let open = |conn| {
            start(
                conn,
                query.as_ptr(),
                params.as_ptr(),
                params.len() as u32,
                1,
                4096,
                0,
            )
        };
        let expected = drain(open(direct.0), false);
        assert!(!expected.is_empty());
        assert_eq!(drain(open(connection), true), expected);
    }
    for (start, query) in [
        (
            odbc_stream_start_batched_options as extern "C" fn(_, _, _, _, _) -> _,
            c"SELECT 33 AS n",
        ),
        (odbc_stream_start_async_options, c"SELECT 33 AS n"),
        (
            odbc_stream_multi_start_batched_options,
            c"SELECT 33 AS n; SELECT 44 AS n",
        ),
        (
            odbc_stream_multi_start_async_options,
            c"SELECT 33 AS n; SELECT 44 AS n",
        ),
    ] {
        let open = |conn| start(conn, query.as_ptr(), 1, 4096, 1);
        assert_eq!(drain(open(connection), false), drain(open(direct.0), false));
    }
    assert_eq!(odbc_pool_release_connection(connection), 0);
    assert_ne!(odbc_pool_release_connection(connection), 0);
    let (mut size, mut idle) = (0, 0);
    assert_eq!(odbc_pool_get_state(pool, &mut size, &mut idle), 0);
    assert_eq!((size, idle), (1, 1));
    assert_eq!(odbc_pool_close(pool), 0);
}

#[test]
fn should_reject_malformed_stream_params_and_bad_encoding_before_dispatch() {
    assert_eq!(odbc_init(), 0);
    let malformed = [0xff, 0, 0xfe];
    for start in [
        odbc_stream_start_batched_params_options,
        odbc_stream_start_async_params_options,
        odbc_stream_multi_start_batched_params_options,
        odbc_stream_multi_start_async_params_options,
    ] {
        for (ptr, size, encoding) in [
            (std::ptr::null(), 1, 0),
            (malformed.as_ptr(), 3, 0),
            (std::ptr::null(), 0, 99),
        ] {
            assert_eq!(start(0, c"SELECT 1".as_ptr(), ptr, size, 1, 1, encoding), 0);
        }
    }
}

#[cfg(feature = "block-cursor-fetch")]
#[test]
#[ignore = "requires disposable SQL Server"]
fn should_keep_column_types_and_null_positions_when_fetch_spans_blocks() {
    use odbc_api::{buffers::BufferDesc, ConnectionOptions, Environment};
    use odbc_engine::engine::core::columnar_fetch::fetch_columnar_into;
    use odbc_engine::protocol::{
        columnar::{ColumnData, ColumnMetadata},
        OdbcType,
    };
    assert_eq!(std::env::var("ENABLE_E2E_TESTS").as_deref(), Ok("1"));
    let env = Environment::new().expect("ODBC environment");
    let dsn = std::env::var("ODBC_TEST_DSN").expect("SQL Server DSN");
    let conn = env
        .connect_with_connection_string(&dsn, ConnectionOptions::default())
        .expect("disposable SQL Server");
    let cursor=conn.execute("SELECT 12, CAST(5000000000 AS bigint), CAST(2.5 AS float),
      CAST('2026-01-02' AS date), CAST('12:13:14' AS time(0)), CAST('2026-01-02T12:13:14' AS datetime2),
      N'ODBC', 0x0041, CAST(1 AS bit) UNION ALL SELECT NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL",(),None)
      .expect("select scalar types").expect("cursor");
    let types = [
        OdbcType::Integer,
        OdbcType::BigInt,
        OdbcType::Double,
        OdbcType::Date,
        OdbcType::Time,
        OdbcType::Timestamp,
        OdbcType::NVarchar,
        OdbcType::Binary,
        OdbcType::Boolean,
    ];
    let descs = vec![
        BufferDesc::I32 { nullable: true },
        BufferDesc::I64 { nullable: true },
        BufferDesc::F64 { nullable: true },
        BufferDesc::Date { nullable: true },
        BufferDesc::Time { nullable: true },
        BufferDesc::Timestamp { nullable: true },
        BufferDesc::WText { max_str_len: 8 },
        BufferDesc::Binary { length: 2 },
        BufferDesc::Bit { nullable: true },
    ];
    let meta = types
        .iter()
        .map(|&odbc_type| ColumnMetadata {
            name: format!("{odbc_type:?}"),
            odbc_type,
        })
        .collect();
    let (_, rows) = fetch_columnar_into(cursor, meta, &types, descs, 1).expect("two blocks");
    assert_eq!(rows.row_count, 2);
    assert_eq!(rows.columns.len(), 9);
    for (index, col) in rows.columns.into_iter().enumerate() {
        match col.data {
            ColumnData::Integer(v) => assert_eq!(v, [Some(12), None]),
            ColumnData::BigInt(v) => assert_eq!(v, [Some(5000000000), None]),
            ColumnData::Binary(v) => assert_eq!(v, [Some(vec![0, 65]), None]),
            ColumnData::Varchar(v) if index == 8 => assert_eq!(v, [Some(vec![1]), None]),
            ColumnData::Varchar(v) if index == 2 => {
                assert_eq!(v, [Some(2.5_f64.to_le_bytes().to_vec()), None])
            }
            ColumnData::Varchar(v) => {
                assert_eq!(v.len(), 2);
                let text =
                    std::str::from_utf8(v[0].as_ref().expect("first value")).expect("valid text");
                assert!(
                    text.starts_with(["2026-01-02", "12:13:14", "2026-01-02", "ODBC"][index - 3])
                );
                assert!(v[1].is_none());
            }
        }
    }
}

fn read_resized(mut execute: impl FnMut(*mut u8, u32, *mut u32) -> i32) -> Vec<u8> {
    let mut size = 0;
    let mut sentry = [0xad];
    assert_eq!(execute(sentry.as_mut_ptr(), 1, &mut size), -2);
    assert!(size > 1);
    assert_eq!(sentry, [0xad]);
    let mut buffer = vec![0; size as usize];
    assert_eq!(execute(buffer.as_mut_ptr(), size, &mut size), 0);
    assert_eq!(size as usize, buffer.len());
    buffer
}

#[test]
#[ignore = "requires disposable SQL Server"]
fn should_keep_pending_result_for_prepared_and_pooled_fetch_retries() {
    let direct = Session::open();
    let dsn =
        CString::new(std::env::var("ODBC_TEST_DSN").expect("SQL Server DSN")).expect("valid DSN");
    let pool = odbc_pool_create(dsn.as_ptr(), 2);
    assert_ne!(pool, 0);
    let pooled = odbc_pool_get_connection(pool);
    assert_ne!(pooled, 0);
    for conn in [direct.0, pooled] {
        let query = c"SELECT CAST(? AS INT) AS answer";
        let params = serialize_params(&[ParamValue::Integer(42)]);
        let len = params.len() as u32;
        let stmt = odbc_prepare(conn, query.as_ptr(), 0);
        assert_ne!(stmt, 0);
        for encoding in 0..=2 {
            let ordinary = read_resized(|buf, cap, written| {
                odbc_exec_query_params_fetch(
                    conn,
                    query.as_ptr(),
                    params.as_ptr(),
                    len,
                    encoding,
                    32,
                    buf,
                    cap,
                    written,
                )
            });
            let prepared = read_resized(|buf, cap, written| {
                odbc_execute_options(
                    stmt,
                    params.as_ptr(),
                    len,
                    0,
                    32,
                    encoding,
                    buf,
                    cap,
                    written,
                )
            });
            assert_eq!(ordinary, prepared);
        }
        let mut buf = [0; 64];
        let mut written = 0;
        assert_eq!(
            odbc_execute_options(
                stmt,
                params.as_ptr(),
                len,
                0,
                32,
                99,
                buf.as_mut_ptr(),
                64,
                &mut written
            ),
            -1
        );
        assert_eq!(odbc_close_statement(stmt), 0);
        let multi = c"SELECT CAST(? AS INT) AS n; SELECT 33 AS m";
        let batch = read_resized(|buf, cap, written| {
            odbc_exec_query_multi_params_fetch(
                conn,
                multi.as_ptr(),
                params.as_ptr(),
                len,
                32,
                buf,
                cap,
                written,
            )
        });
        let reference = read_resized(|buf, cap, written| {
            odbc_exec_query_multi_fetch(
                conn,
                c"SELECT 42 AS n; SELECT 33 AS m".as_ptr(),
                32,
                buf,
                cap,
                written,
            )
        });
        assert_eq!(batch, reference);
        let query = c"SELECT 33 AS m";
        let stream = odbc_stream_start(conn, query.as_ptr(), 4096);
        assert_ne!(stream, 0);
        let mut more = 0;
        let bytes = read_resized(|buf, cap, written| {
            odbc_stream_fetch(stream, buf, cap, written, &mut more)
        });
        assert_eq!(odbc_stream_close(stream), 0);
        assert!(!bytes.is_empty());
        assert_eq!(
            odbc_stream_start(
                conn,
                c"SELECT * FROM missing_stream_table_531".as_ptr(),
                4096
            ),
            0
        );
    }
    assert_eq!(odbc_pool_release_connection(pooled), 0);
    assert_eq!(odbc_pool_close(pool), 0);
}

#[test]
#[ignore = "requires a disposable SQLite database"]
fn should_reject_xa_without_losing_the_sqlite_connection() {
    let session = Session::open();
    let id = session.0;
    assert_eq!(
        odbc_xa_start(id, 1, b"test".as_ptr(), 4, std::ptr::null(), 0),
        0
    );
    assert_eq!(odbc_xa_recover_count(id), -1);
    let tx = odbc_transaction_begin(id, 0, 0);
    assert_ne!(tx, 0);
    assert_eq!(odbc_savepoint_create(tx, c"sp1".as_ptr()), 0);
    assert_eq!(odbc_savepoint_rollback(tx, c"sp1".as_ptr()), 0);
    assert_eq!(odbc_savepoint_release(tx, c"sp1".as_ptr()), 0);
    assert_eq!(odbc_transaction_rollback(tx), 0);
}

#[test]
#[ignore = "requires disposable SQL Server"]
fn should_keep_encoded_rows_consistent_across_cache_and_timeout_paths() {
    use odbc_engine::engine::{
        query, OdbcConnection, OdbcEnvironment, ResultEncoding, StreamingExecutor,
    };
    assert_eq!(std::env::var("ENABLE_E2E_TESTS").as_deref(), Ok("1"));
    let dsn = std::env::var("ODBC_TEST_DSN").expect("SQL Server DSN");
    let env = OdbcEnvironment::new();
    env.init().expect("ODBC init");
    let db = OdbcConnection::connect(env.get_handles(), &dsn).expect("SQL Server connection");
    let handles = db.get_handles();
    let id = db.get_connection_id();
    let sql = "SELECT CAST(? AS INT) AS n";
    let params = [ParamValue::Integer(123)];
    let bytes = serialize_params(&params);
    {
        let entry = handles
            .lock()
            .expect("handles")
            .get_connection(id)
            .expect("registered session");
        let mut cached = entry.lock().expect("session");
        let expected =
            query::execute_query_with_cached_connection_params(&mut cached, sql, &params)
                .expect("cached rows");
        assert!(
            query::execute_query_with_cached_connection_params(&mut cached, " ", &params).is_err()
        );
        let raw = cached.connection();
        assert_eq!(
            query::execute_query_with_params(raw, sql, &params).expect("direct"),
            expected
        );
        assert_eq!(
            query::execute_query_with_param_buffer(raw, sql, &bytes).expect("wire"),
            expected
        );
        assert_eq!(
            query::execute_query_with_param_buffer_and_timeout(raw, sql, &bytes, Some(5), Some(1))
                .expect("timeout"),
            expected
        );
        let columnar = ResultEncoding::Columnar;
        let typed = query::execute_query_with_param_buffer_encoding(raw, sql, &bytes, columnar)
            .expect("typed");
        assert_ne!(typed, expected);
        assert_eq!(
            query::execute_query_with_param_buffer_timeout_encoding(
                raw,
                sql,
                &bytes,
                Some(5),
                Some(1),
                columnar
            )
            .expect("typed with timeout"),
            typed
        );
        assert_eq!(
            query::execute_multi_result_with_params(raw, sql, &params).expect("bound multi"),
            query::execute_multi_result(raw, "SELECT 123 AS n").expect("literal multi")
        );
    }
    let executor = StreamingExecutor::new(128);
    let encoding = ResultEncoding::RowMajor;
    let mut a = executor
        .start_batched_stream(
            handles.clone(),
            id,
            "SELECT 1 AS n".into(),
            1,
            128,
            encoding,
        )
        .expect("batched");
    let first = a.fetch_next_chunk().expect("first batch");
    assert!(first.is_some());
    assert!(a.fetch_next_chunk().expect("end").is_none());
    let mut b = executor
        .start_async_stream(handles, id, "SELECT 1 AS n".into(), 1, 128, encoding)
        .expect("async");
    assert_eq!(b.fetch_next_chunk().expect("first async batch"), first);
    assert!(b.fetch_next_chunk().expect("end").is_none());
    db.disconnect().expect("disconnect");
}

#[test]
#[ignore = "requires disposable SQL Server"]
fn should_release_active_transaction_and_reject_stale_pool_handles() {
    let _session = Session::open();
    let dsn =
        CString::new(std::env::var("ODBC_TEST_DSN").expect("SQL Server DSN")).expect("valid DSN");
    let pool = odbc_pool_create(dsn.as_ptr(), 1);
    assert_ne!(pool, 0);
    let conn = odbc_pool_get_connection(pool);
    assert_ne!(conn, 0);
    let tx = odbc_transaction_begin(conn, 0, 1);
    assert_ne!(tx, 0);
    let mut length = 0;
    let mut byte = 0;
    assert_eq!(
        odbc_pool_get_state_json(pool, &mut byte, 1, &mut length),
        -2
    );
    let mut json = vec![0; length as usize];
    assert_eq!(
        odbc_pool_get_state_json(pool, json.as_mut_ptr(), length, &mut length),
        0
    );
    assert_eq!(json.len(), length as usize + 1);
    assert_eq!(json[length as usize], 0);
    assert!(std::str::from_utf8(&json)
        .expect("pool metrics")
        .contains("\"checked_out_count\":1"));
    assert_eq!(odbc_pool_release_connection(conn), 0);
    assert_ne!(odbc_transaction_commit(tx), 0);
    let new_conn = odbc_pool_get_connection(pool);
    assert_ne!(new_conn, 0);
    let tx = odbc_transaction_begin(new_conn, 0, 1);
    assert_ne!(tx, 0);
    assert_eq!(odbc_pool_close(pool), 0);
    assert_ne!(odbc_transaction_rollback(tx), 0);
    assert_ne!(odbc_pool_release_connection(new_conn), 0);
    assert_eq!(odbc_pool_get_connection(pool), 0);
}

fn live_pool() -> std::sync::Arc<odbc_engine::pool::ConnectionPool> {
    assert_eq!(std::env::var("ENABLE_E2E_TESTS").as_deref(), Ok("1"));
    let dsn = std::env::var("ODBC_TEST_DSN").expect("disposable SQL Server");
    std::sync::Arc::new(odbc_engine::pool::ConnectionPool::new(&dsn, 4).expect("pool"))
}

#[test]
#[ignore = "requires disposable SQL Server"]
fn should_execute_outer_output_for_insert_update_and_delete() {
    use odbc_engine::plugins::{
        capabilities::{returning::DmlVerb, Returnable},
        sqlserver::SqlServerPlugin,
    };
    use odbc_engine::{execute_query_with_connection, BinaryProtocolDecoder};

    let pool = live_pool();
    let lease = pool.get().expect("SQL Server connection");
    let conn = lease.get_connection();
    let read = |query: &str| {
        let bytes = execute_query_with_connection(conn, query).expect("execute DML");
        BinaryProtocolDecoder::parse(&bytes)
            .expect("output rows")
            .rows
    };
    for (verb, sql, expected) in [
        (
            DmlVerb::Insert,
            "INSERT INTO @t(id) SELECT 1 UNION ALL SELECT 2",
            "SELECT 1 UNION ALL SELECT 2",
        ),
        (
            DmlVerb::Update,
            "UPDATE t SET id = (SELECT 42 /* WHERE */) FROM @t AS t WHERE id = 0",
            "SELECT 42",
        ),
        (
            DmlVerb::Delete,
            "DELETE t FROM @t AS t WHERE id = 0",
            "SELECT 0",
        ),
    ] {
        let statement = SqlServerPlugin::new()
            .append_returning_clause(sql, verb, &["id"])
            .unwrap();
        let mut actual = read(&format!(
            "SET NOCOUNT ON; DECLARE @t TABLE (id int); INSERT @t VALUES (0); {statement}"
        ));
        actual.sort();
        assert_eq!(actual, read(expected));
    }
}

#[test]
#[ignore = "requires disposable SQL Server"]
fn should_rollback_callback_error_and_restore_connection_for_reuse() {
    use odbc_engine::engine::{IsolationLevel, OdbcConnection, OdbcEnvironment, Transaction};
    use odbc_engine::{execute_query_with_connection, BinaryProtocolDecoder, OdbcError};
    assert_eq!(std::env::var("ENABLE_E2E_TESTS").as_deref(), Ok("1"));
    let dsn = std::env::var("ODBC_TEST_DSN").expect("SQL Server DSN");
    let env = OdbcEnvironment::new();
    env.init().unwrap();
    let db = OdbcConnection::connect(env.get_handles(), &dsn).expect("SQL Server connection");
    let handles = db.get_handles();
    let id = db.get_connection_id();
    handles
        .lock()
        .unwrap()
        .with_connection(id, |conn| {
            conn.execute("CREATE TABLE #rollback_probe (id int)", (), None)?;
            Ok(())
        })
        .unwrap();
    let failed = Transaction::execute(handles.clone(), id, IsolationLevel::ReadCommitted, |tx| {
        tx.execute_sql("INSERT INTO #rollback_probe VALUES (1)")?;
        Err::<(), _>(OdbcError::ValidationError("abort callback".into()))
    });
    assert!(
        matches!(&failed, Err(OdbcError::ValidationError(m)) if m == "abort callback"),
        "{failed:?}"
    );
    Transaction::execute(handles.clone(), id, IsolationLevel::ReadCommitted, |tx| {
        tx.execute_sql("INSERT INTO #rollback_probe VALUES (2)")
    })
    .expect("connection remains reusable");
    let rows = handles
        .lock()
        .unwrap()
        .with_connection(id, |conn| {
            execute_query_with_connection(conn, "SELECT id FROM #rollback_probe")
        })
        .unwrap();
    assert_eq!(
        BinaryProtocolDecoder::parse(&rows).unwrap().rows,
        vec![vec![Some(2i32.to_le_bytes().to_vec())]]
    );
}

#[test]
#[ignore = "requires disposable SQL Server"]
fn should_release_managed_pools_and_reject_closed_ids() {
    use odbc_engine::engine::ConnectionManager;
    assert_eq!(std::env::var("ENABLE_E2E_TESTS").as_deref(), Ok("1"));
    let manager = ConnectionManager::new();
    let dsn = std::env::var("ODBC_TEST_DSN").expect("SQL Server DSN");
    let id = manager.create_pool(dsn.clone(), 1).expect("pool");
    let pool = manager.get_pool(id).unwrap();
    let lease = pool.lock().unwrap().get().expect("one connection");
    assert_eq!(manager.get_pool_state(id).unwrap().idle, 0);
    drop(lease);
    assert_eq!(manager.get_pool_state(id).unwrap().idle, 1);
    manager.close_pool(id).unwrap();
    assert!(manager.get_pool_state(id).is_err());
    assert!(manager.get_pool(id).is_err());
    assert!(manager.close_pool(id).is_err());
    let next = manager.create_pool(dsn, 1).unwrap();
    assert_ne!(next, id);
    manager.close_pool(next).unwrap();
}

#[test]
#[ignore = "requires disposable SQL Server"]
fn should_return_inout_values_after_draining_results_with_timeout() {
    use odbc_engine::engine::ExecutionEngine;
    use odbc_engine::protocol::{
        BoundParam,
        ParamDirection::{InOut, Output},
        RowBufferEncoder,
    };
    use ParamValue::{BigInt, Integer, String as Text};
    let pool = live_pool();
    let lease = pool.get().expect("SQL Server connection");
    let conn = lease.get_connection();
    conn.execute(
        "CREATE PROCEDURE #out_values
        @i int OUTPUT, @b bigint OUTPUT, @s varchar(32) OUTPUT,
        @out bigint OUTPUT, @optional varchar(32) OUTPUT AS
        BEGIN SET NOCOUNT ON; SELECT @i; SELECT @s;
        SET @i += 1; SET @b += 2; SET @s = @s + 'ok';
        SET @out = @b + 1; SET @optional = NULL; END",
        (),
        None,
    )
    .expect("temporary procedure");
    let engine = ExecutionEngine::new(8);
    let bound = [
        (InOut, Integer(3)),
        (InOut, BigInt(5_000_000_000)),
        (InOut, Text("ab".into())),
        (Output, BigInt(0)),
        (Output, Text(String::new())),
    ]
    .map(|(direction, value)| BoundParam { direction, value });
    let bytes = engine
        .execute_query_with_bound_params_and_timeout(
            conn,
            "{CALL #out_values(?, ?, ?, ?, ?)}",
            &bound,
            Some(5),
            Some(1),
        )
        .expect("output procedure");
    let footer = RowBufferEncoder::append_output_footer(
        Vec::new(),
        &[
            Integer(4),
            BigInt(5_000_000_002),
            Text("abok".into()),
            BigInt(5_000_000_003),
            ParamValue::Null,
        ],
    );
    assert!(bytes.ends_with(&footer));
    assert!(engine
        .execute_query_with_bound_params_and_timeout(
            conn,
            "{CALL #missing_procedure(?, ?, ?, ?, ?)}",
            &bound,
            Some(5),
            None
        )
        .is_err());
}

#[test]
#[ignore = "requires disposable SQL Server"]
fn should_bind_typed_and_null_params_with_a_timeout_after_driver_error() {
    use odbc_engine::{engine::ExecutionEngine, BinaryProtocolDecoder};
    let pool = live_pool();
    let lease = pool.get().expect("SQL Server connection");
    let engine = ExecutionEngine::new(8);
    let run = |sql: &str, value| {
        engine.execute_query_with_params_and_timeout(
            lease.get_connection(),
            sql,
            &[value],
            Some(5),
            Some(1),
        )
    };
    assert!(run("SELECT CAST(? AS invalid_type)", ParamValue::Integer(1)).is_err());
    let sql = "SELECT CAST(? AS int)";
    for (value, expected) in [
        (ParamValue::Null, None),
        (ParamValue::Integer(7), Some(7i32.to_le_bytes().to_vec())),
    ] {
        let bytes = run(sql, value).expect("bind parameter");
        assert_eq!(
            BinaryProtocolDecoder::parse(&bytes).unwrap().rows[0][0],
            expected
        );
    }
}

#[test]
#[ignore = "requires disposable SQL Server"]
fn should_bind_variable_widths_when_bulk_v2_declares_no_maximum() {
    use odbc_engine::engine::ArrayBinding;
    use odbc_engine::protocol::{
        bulk_rows_from_vecs, parse_bulk_insert_payload, serialize_bulk_insert_payload_v2,
        BulkColumnData as Data, BulkColumnSpec, BulkColumnType as Kind, BulkInsertPayload,
        BulkTimestamp,
    };
    use odbc_engine::{execute_query_with_connection, BinaryProtocolDecoder};

    let pool = live_pool();
    let lease = pool.get().expect("live SQL Server connection");
    let c = lease.get_connection();
    let sql = |s: &str| execute_query_with_connection(c, s).expect("bulk fixture SQL");
    let nonce = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .expect("system time")
        .as_nanos();
    let table = format!("bulk_width_{nonce}");
    c.set_autocommit(false).expect("isolate bulk test");
    sql(&format!(
        "CREATE TABLE {table}(id BIGINT NOT NULL, n INT NULL, b VARBINARY(8), label VARCHAR(8), t DATETIME2 NOT NULL)"
    ));
    let ts = BulkTimestamp {
        year: 2024,
        month: 2,
        day: 29,
        hour: 13,
        minute: 14,
        second: 15,
        fraction: 0,
    };
    let payload = BulkInsertPayload {
        table: table.clone(),
        columns: [
            ("id", Kind::I64),
            ("n", Kind::I32),
            ("b", Kind::Binary),
            ("label", Kind::Text),
            ("t", Kind::Timestamp),
        ]
        .into_iter()
        .map(|(name, col_type)| BulkColumnSpec {
            name: name.into(),
            col_type,
            nullable: name == "n",
            max_len: 0,
        })
        .collect(),
        row_count: 3,
        column_data: vec![
            Data::I64 {
                values: vec![0, 5_000_000_000, -1],
                null_bitmap: None,
            },
            Data::I32 {
                values: vec![0, 42, -3],
                null_bitmap: Some(vec![2]),
            },
            Data::Binary {
                rows: bulk_rows_from_vecs(vec![vec![], vec![1, 0, 255], vec![]]),
                max_len: 0,
                null_bitmap: None,
            },
            Data::Text {
                rows: bulk_rows_from_vecs(vec![vec![], vec![], b"longer".to_vec()]),
                max_len: 0,
                null_bitmap: None,
            },
            Data::Timestamp {
                values: vec![ts; 3],
                null_bitmap: None,
            },
        ],
    };
    let wire = serialize_bulk_insert_payload_v2(&payload).expect("valid BLK2");
    let parsed = parse_bulk_insert_payload(&wire).expect("variable BLK2");
    let inserted = ArrayBinding::new(1).bulk_insert_generic_range(c, &parsed, 1, 3);
    let rows = sql(&format!(
        "SELECT id FROM {table} WHERE DAY(t)=29 AND
         ((id=5000000000 AND n IS NULL AND b=0x0100ff AND DATALENGTH(label)=0)
           OR (id=-1 AND n=-3 AND DATALENGTH(b)=0 AND label='longer'))"
    ));
    c.rollback().expect("rollback test table and inserted rows");
    c.set_autocommit(true).expect("restore auto-commit");
    assert_eq!(inserted.expect("both chunks"), 2);
    assert_eq!(
        BinaryProtocolDecoder::parse(&rows)
            .expect("stored cells")
            .row_count,
        2
    );
}

#[test]
#[ignore = "requires disposable SQL Server"]
fn should_reject_bad_text_shape_when_binding_an_id_and_label() {
    use odbc_engine::engine::ArrayBinding;
    use odbc_engine::OdbcError;
    let pool = live_pool();
    let lease = pool.get().expect("live SQL Server connection");
    let binding = ArrayBinding::new(1);
    for (columns, limit) in [(&["id"][..], 4), (&["id", "label"][..], 2)] {
        let result = binding.bulk_insert_i32_text(
            lease.get_connection(),
            "unused_shape",
            columns,
            &[1],
            &["long".into()],
            limit,
        );
        assert!(matches!(result, Err(OdbcError::ValidationError(_))));
    }
}

#[test]
#[ignore = "requires disposable SQL Server"]
fn should_preserve_rows_and_nulls_across_memory_and_disk_streams() {
    use odbc_engine::engine::{StreamState, StreamingExecutor};
    let pool = live_pool();
    let lease = pool.get().expect("checkout");
    let conn = lease.get_connection();
    let executor = StreamingExecutor::new(16381);
    for (sql, large) in [
        ("SELECT CAST(NULL AS int) AS n UNION ALL SELECT 17", false),
        (
            "SELECT TOP 1400 REPLICATE('Z',1024) AS payload FROM sys.all_columns",
            true,
        ),
    ] {
        let mut expected = executor
            .execute_streaming_with_spill(conn, sql, None)
            .expect("memory");
        let mut actual = executor
            .execute_streaming_with_spill(conn, sql, Some(1))
            .expect("spill enabled");
        assert_eq!(matches!(actual, StreamState::FileBacked(_)), large);
        let mut bytes = Vec::new();
        while let Some(chunk) = actual.fetch_next_chunk().expect("spill read") {
            assert_eq!(
                Some(&chunk),
                expected.fetch_next_chunk().expect("memory read").as_ref()
            );
            bytes.extend(chunk);
        }
        assert!(!actual.has_more());
        assert!(expected.fetch_next_chunk().expect("end").is_none());
        let decoded = odbc_engine::BinaryProtocolDecoder::parse(&bytes).expect("row protocol");
        assert_eq!(decoded.row_count, if large { 1400 } else { 2 });
        if !large {
            assert!(decoded.rows[0][0].is_none());
        }
    }
}

#[test]
#[ignore = "requires disposable SQL Server"]
fn should_propagate_worker_errors_and_allow_reuse_after_cancel() {
    use odbc_engine::engine::{OdbcConnection, OdbcEnvironment, ResultEncoding, StreamingExecutor};
    assert_eq!(std::env::var("ENABLE_E2E_TESTS").as_deref(), Ok("1"));
    let env = OdbcEnvironment::new();
    env.init().expect("init");
    let handles = env.get_handles();
    let conn = OdbcConnection::connect(
        handles.clone(),
        &std::env::var("ODBC_TEST_DSN").expect("dsn"),
    )
    .expect("connect");
    let id = conn.get_connection_id();
    let e = StreamingExecutor::new(11);
    let encoding = ResultEncoding::RowMajor;
    {
        let mut worker = e
            .start_async_stream(
                handles.clone(),
                id,
                "SELECT object_id FROM sys.all_columns".into(),
                1,
                11,
                encoding,
            )
            .expect("worker");
        assert!(worker.fetch_next_chunk().expect("first chunk").is_some());
        worker.request_cancel();
        while worker.fetch_next_chunk().expect("cancel").is_some() {}
        assert!(!worker.has_more());
    }
    let mut failed = e
        .start_batched_stream(
            handles.clone(),
            id,
            "SELECT * FROM #missing_stream_contract".into(),
            2,
            64,
            encoding,
        )
        .expect("start");
    let first = failed.fetch_next_chunk().expect_err("missing table");
    assert_eq!(
        failed
            .fetch_next_chunk()
            .expect_err("sticky failure")
            .to_string(),
        first.to_string()
    );
    let mut valid = e
        .start_async_stream_with_params(
            handles,
            id,
            "SELECT CAST(? AS int) AS n".into(),
            vec![ParamValue::Integer(42)],
            1,
            4096,
            encoding,
        )
        .expect("restart");
    assert!(valid
        .fetch_next_chunk()
        .expect("read restarted stream")
        .is_some());
    assert!(valid.fetch_next_chunk().expect("end").is_none());
    conn.disconnect().expect("disconnect");
}

#[test]
#[ignore = "requires disposable SQL Server"]
fn should_insert_text_and_transactional_chunks_and_rollback_failed_chunk() {
    use odbc_engine::engine::{
        core::parallel_insert::ParallelMode, ArrayBinding, ParallelBulkInsert,
    };
    use odbc_engine::{execute_query_with_connection, BinaryProtocolDecoder};
    let pool = live_pool();
    let lease = pool.get().expect("checkout");
    let conn = lease.get_connection();
    let sql = |s: &str| execute_query_with_connection(conn, s).expect("fixture SQL");
    let table = format!("coverage_batch_{}", std::process::id());
    sql(&format!(
        "CREATE TABLE {table} (id INT PRIMARY KEY, label VARCHAR(16) NULL)"
    ));
    let binding = ArrayBinding::new(2);
    let insert = |ids: &[i32], names: &[String]| {
        binding.bulk_insert_i32_text(conn, &table, &["id", "label"], ids, names, 16)
    };
    assert!(insert(&[0], &[]).is_err());
    assert_eq!(insert(&[], &[]).expect("empty"), 0);
    assert_eq!(
        insert(&[1, 2, 3], &["a".into(), "".into(), "three".into()]).expect("partial last batch"),
        3
    );
    let parallel = ParallelBulkInsert::new(pool, 2)
        .with_batch_size(1)
        .with_mode(ParallelMode::PerChunkTransactional);
    assert_eq!(
        (
            parallel.parallelism(),
            parallel.batch_size(),
            parallel.mode()
        ),
        (2, 1, ParallelMode::PerChunkTransactional)
    );
    let write = |ids| parallel.insert_i32_parallel(&table, &["id"], vec![ids]);
    assert_eq!(write(vec![4, 5, 6, 7]).expect("committed"), 4);
    assert!(write(vec![8, 1, 9, 10]).is_err());
    let rows = sql(&format!(
        "SELECT id FROM {table} WHERE (id=1 AND label='a') OR (id=2 AND label='')
         OR (id=3 AND label='three') OR (id BETWEEN 4 AND 10 AND label IS NULL AND id<>8)"
    ));
    let rolled_back = sql(&format!("SELECT id FROM {table} WHERE id=8"));
    sql(&format!("DROP TABLE {table}"));
    assert_eq!(
        BinaryProtocolDecoder::parse(&rows).expect("rows").row_count,
        9
    );
    assert_eq!(
        BinaryProtocolDecoder::parse(&rolled_back)
            .expect("rolled back")
            .row_count,
        0
    );
}

#[test]
#[ignore = "requires disposable SQL Server"]
fn should_release_stream_reservations_and_keep_resize_atomic_on_rejection() {
    let _session = Session::open();
    let dsn = CString::new(std::env::var("ODBC_TEST_DSN").expect("dsn")).expect("valid DSN");
    let pool = odbc_pool_create(dsn.as_ptr(), 1);
    assert_ne!(pool, 0);
    assert_ne!(odbc_pool_set_size(pool, 0), 0);
    let conn = odbc_pool_get_connection(pool);
    assert_ne!(conn, 0);
    let stream = odbc_stream_multi_start_batched(
        conn,
        c"SELECT object_id FROM sys.all_columns;SELECT 1".as_ptr(),
        8,
    );
    assert_ne!(stream, 0);
    assert_ne!(odbc_pool_set_size(pool, 3), 0);
    assert_ne!(odbc_pool_close(pool), 0);
    assert_ne!(odbc_pool_release_connection(conn), 0);
    assert_eq!(odbc_stream_cancel(stream), 0);
    // The worker owns the reservation until it acknowledges cancellation.
    drain(stream, false);
    assert_eq!(odbc_pool_release_connection(conn), 0);
    assert_eq!(odbc_pool_set_size(pool, 2), 0);
    let first = odbc_pool_get_connection(pool);
    let second = odbc_pool_get_connection(pool);
    assert_ne!(first, 0);
    assert_ne!(second, 0);
    assert_ne!(first, second);
    for id in [first, second] {
        assert_eq!(odbc_pool_release_connection(id), 0);
    }
    assert_eq!(odbc_pool_close(pool), 0);
    assert_ne!(odbc_pool_set_size(pool, 1), 0);
}

#[test]
#[ignore = "requires SQLite ODBC"]
fn should_resolve_sqlite_catalog_relationships_with_and_without_cache() {
    use odbc_engine::engine::*;
    use odbc_engine::BinaryProtocolDecoder;
    let pool = live_pool();
    let lease = pool.get().expect("sqlite lease");
    let cached = lease.cached();
    let c = lease.get_connection();
    for sql in [
        "CREATE TABLE parent (id INTEGER PRIMARY KEY)",
        "CREATE TABLE child (id INTEGER PRIMARY KEY, pid INTEGER REFERENCES parent(id))",
        "CREATE INDEX idx_child ON child(pid)",
    ] {
        execute_query_with_connection(c, sql).expect("fixture");
    }
    for (direct, via_cache, rows) in [
        (
            list_tables(c, None, None),
            list_tables_cached(cached, None, None),
            2,
        ),
        (
            list_columns(c, "child"),
            list_columns_cached(cached, "child"),
            2,
        ),
        (
            list_primary_keys(c, "child"),
            list_primary_keys_cached(cached, "child"),
            1,
        ),
        (
            list_foreign_keys(c, "child"),
            list_foreign_keys_cached(cached, "child"),
            1,
        ),
        (
            list_indexes(c, "child"),
            list_indexes_cached(cached, "child"),
            1,
        ),
    ] {
        let bytes = direct.expect("direct catalog");
        assert_eq!(via_cache.expect("cached catalog"), bytes);
        assert_eq!(
            BinaryProtocolDecoder::parse(&bytes)
                .expect("catalog rows")
                .row_count,
            rows
        );
    }
}

#[test]
fn should_resolve_registered_dialects_and_reject_unknown_drivers() {
    use odbc_engine::{engine::core::*, plugins::PluginRegistry};
    let registry = PluginRegistry::default();
    for (engine, name) in [
        (ENGINE_POSTGRES, "postgres"),
        (ENGINE_MYSQL, "mysql"),
        (ENGINE_MARIADB, "mariadb"),
        (ENGINE_SQLSERVER, "sqlserver"),
        (ENGINE_ORACLE, "oracle"),
        (ENGINE_SYBASE_ASE, "sybase"),
        (ENGINE_SYBASE_ASA, "sybase"),
        (ENGINE_SQLITE, "sqlite"),
        (ENGINE_DB2, "db2"),
        (ENGINE_SNOWFLAKE, "snowflake"),
    ] {
        let actual = registry
            .get_for_engine_id(engine)
            .expect("registered dialect");
        assert_eq!(
            actual.name(),
            registry.get(name).expect("driver plugin").name()
        );
    }
    assert!(registry.get_for_engine_id(ENGINE_UNKNOWN).is_none());
    assert!(!registry.is_supported("Driver={missing}"));
}

#[test]
#[ignore = "requires disposable SQL Server"]
fn should_preserve_nullable_binary_and_timestamp_values_across_batch_offsets() {
    use odbc_engine::engine::ArrayBinding;
    use odbc_engine::protocol::{
        BulkCellBytes, BulkColumnData as Data, BulkColumnSpec, BulkColumnType as Kind,
        BulkInsertPayload, BulkTimestamp,
    };
    use odbc_engine::{execute_query_with_connection, BinaryProtocolDecoder};
    let pool = live_pool();
    let lease = pool.get().expect("lease");
    let c = lease.get_connection();
    let sql = |s: &str| execute_query_with_connection(c, s).expect("SQL");
    let table = format!("coverage_types_{}", std::process::id());
    sql(&format!(
        "CREATE TABLE {table}(id INT, n BIGINT, b VARBINARY(4), t DATETIME2)"
    ));
    let ts = BulkTimestamp {
        year: 2024,
        month: 2,
        day: 29,
        hour: 13,
        minute: 14,
        second: 15,
        fraction: 0,
    };
    let payload = BulkInsertPayload {
        table: table.clone(),
        columns: [
            ("id", Kind::I32),
            ("n", Kind::I64),
            ("b", Kind::Binary),
            ("t", Kind::Timestamp),
        ]
        .into_iter()
        .map(|(name, col_type)| BulkColumnSpec {
            name: name.into(),
            col_type,
            nullable: name != "id",
            max_len: 4,
        })
        .collect(),
        row_count: 4,
        column_data: vec![
            Data::I32 {
                values: vec![0, 1, 2, 3],
                null_bitmap: None,
            },
            Data::I64 {
                values: vec![0, 5_000_000_000, 0, -1],
                null_bitmap: Some(vec![4]),
            },
            Data::Binary {
                rows: vec![vec![], vec![0, 255], vec![1], vec![]]
                    .into_iter()
                    .map(BulkCellBytes::from_vec)
                    .collect(),
                max_len: 4,
                null_bitmap: Some(vec![4]),
            },
            Data::Timestamp {
                values: vec![ts; 4],
                null_bitmap: Some(vec![4]),
            },
        ],
    };
    let insert =
        |start, end| ArrayBinding::new(2).bulk_insert_generic_range(c, &payload, start, end);
    assert!(insert(3, 5).is_err());
    assert_eq!(insert(2, 2).expect("empty"), 0);
    assert_eq!(insert(1, 4).expect("range"), 3);
    let rows = sql(&format!(
        "SELECT id FROM {table} WHERE (id=1 AND n=5000000000 AND b=0x00ff AND YEAR(t)=2024)
         OR (id=2 AND n IS NULL AND b IS NULL AND t IS NULL)
         OR (id=3 AND n=-1 AND DATALENGTH(b)=0 AND DAY(t)=29)"
    ));
    sql(&format!("DROP TABLE {table}"));
    assert_eq!(
        BinaryProtocolDecoder::parse(&rows).expect("rows").row_count,
        3
    );
}

#[test]
#[ignore = "requires disposable SQL Server"]
fn should_release_legacy_pooled_workers_and_preserve_first_batch() {
    use odbc_engine::engine::{ResultEncoding, StreamingExecutor};
    use std::sync::{mpsc, Arc, Mutex};
    let pool = live_pool();
    let lease = Arc::new(Mutex::new(pool.get().expect("checkout")));
    let executor = StreamingExecutor::new(16);
    let sql = "SELECT 1 AS n UNION ALL SELECT 2";
    let (tx, rx) = mpsc::channel();
    let complete = || {
        let tx = tx.clone();
        Some(Box::new(move || tx.send(()).expect("completion listener")) as Box<dyn FnOnce() + Send>)
    };
    let mut batched = executor
        .start_batched_stream_pooled(
            lease.clone(),
            sql.into(),
            1,
            16,
            complete(),
            ResultEncoding::RowMajor,
        )
        .expect("batched");
    let mut expected = vec![];
    while let Some(data) = batched.fetch_next_chunk().expect("batch") {
        expected.extend(data);
    }
    assert!(!expected.is_empty());
    rx.recv_timeout(std::time::Duration::from_secs(5))
        .expect("batch released");
    let mut asynchronous = executor
        .start_async_stream_pooled(
            lease,
            sql.into(),
            1,
            16,
            complete(),
            ResultEncoding::RowMajor,
        )
        .expect("async");
    let mut actual = vec![];
    while let Some(data) = asynchronous.fetch_next_chunk().expect("async batch") {
        actual.extend(data);
    }
    rx.recv_timeout(std::time::Duration::from_secs(5))
        .expect("async released");
    assert_eq!(actual, expected);
    assert!(rx.try_recv().is_err());
}

#[test]
#[ignore = "requires disposable SQL Server"]
fn should_reuse_pooled_queries_after_statement_and_execution_errors() {
    let _session = Session::open();
    let dsn = CString::new(std::env::var("ODBC_TEST_DSN").expect("dsn")).expect("valid DSN");
    let pool = odbc_pool_create(dsn.as_ptr(), 1);
    let conn = odbc_pool_get_connection(pool);
    assert_ne!(conn, 0);
    let query = c"SELECT CAST(? AS int) AS n";
    let params = serialize_params(&[ParamValue::Integer(123)]);
    let (ptr, len) = (params.as_ptr(), params.len() as u32);
    let missing = c"SELECT * FROM #missing_coverage";
    let mut buf = [0; 4096];
    let mut size = 17;
    for encoding in 0..=2 {
        for target in [0, conn] {
            assert_eq!(
                odbc_exec_query_params_options(
                    target,
                    missing.as_ptr(),
                    std::ptr::null(),
                    0,
                    encoding,
                    buf.as_mut_ptr(),
                    4096,
                    &mut size
                ),
                -1
            );
            assert_eq!(size, 0);
        }
        let bytes = read_resized(|dest, cap, written| {
            odbc_exec_query_params_options(
                conn,
                c"SELECT 123 AS n".as_ptr(),
                std::ptr::null(),
                0,
                encoding,
                dest,
                cap,
                written,
            )
        });
        assert!(!bytes.is_empty());
    }
    let result = read_resized(|dest, cap, written| {
        odbc_exec_query_params(conn, query.as_ptr(), ptr, len, dest, cap, written)
    });
    let stmt = odbc_prepare(conn, c"SELECT 123 AS n".as_ptr(), 0);
    assert_ne!(stmt, 0);
    assert_eq!(
        read_resized(|dest, cap, written| odbc_execute(
            stmt,
            std::ptr::null(),
            0,
            0,
            0,
            dest,
            cap,
            written
        )),
        result
    );
    assert_eq!(odbc_close_statement(stmt), 0);
    let invalid = odbc_prepare(conn, missing.as_ptr(), 0);
    assert_ne!(invalid, 0);
    assert_eq!(
        odbc_execute(
            invalid,
            std::ptr::null(),
            0,
            0,
            0,
            buf.as_mut_ptr(),
            4096,
            &mut size
        ),
        -1
    );
    assert_eq!(size, 0);
    assert_eq!(odbc_close_statement(invalid), 0);
    for start in [
        odbc_stream_start_batched_params,
        odbc_stream_start_async_params,
    ] {
        assert_eq!(start(conn, std::ptr::null(), ptr, len, 1, 64), 0);
        let stream = start(conn, query.as_ptr(), ptr, len, 1, 64);
        let data = drain(stream, false);
        assert!(data.ends_with(&result));
    }
    let request = odbc_execute_async_params_options(conn, query.as_ptr(), ptr, len, 0);
    assert_ne!(request, 0);
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
    loop {
        let mut status = 0;
        assert_eq!(odbc_async_poll(request, &mut status), 0);
        if status != 0 {
            assert_eq!(status, 1);
            break;
        }
        assert!(std::time::Instant::now() < deadline);
        std::thread::yield_now();
    }
    assert_eq!(
        odbc_async_get_result(request, buf.as_mut_ptr(), 4096, &mut size),
        0
    );
    assert_eq!(&buf[..size as usize], result);
    assert_eq!(odbc_async_free(request), 0);
    assert_eq!(odbc_pool_release_connection(conn), 0);
    assert_eq!(odbc_pool_close(pool), 0);
}

#[test]
#[ignore = "requires disposable SQL Server"]
fn should_reuse_cached_queries_after_a_writer_fails_and_fallback_for_untyped_nulls() {
    use odbc_engine::engine::{ResultEncoding, StreamingExecutor};
    let pool = live_pool();
    let mut lease = pool.get().expect("pool lease");
    let cached = lease.cached_mut();
    let sql = "SELECT CAST(? AS int) AS n";
    let input = [ParamValue::Integer(41)];
    let encoding = ResultEncoding::RowMajor;
    let expected = cached
        .execute_query_with_params(sql, &input)
        .expect("baseline");
    let mut output = vec![];
    assert!(cached.can_reuse_prepared_for_params(&input));
    assert!(cached
        .can_reuse_prepared_for_params(&[ParamValue::Null, ParamValue::String("test".into())]));
    assert!(!cached.can_reuse_prepared_for_params(&[ParamValue::Null, ParamValue::Integer(42)]));
    assert!(!cached.can_reuse_prepared_for_params(&[ParamValue::Null]));
    let wire = directed_integer(0, 41);
    let mut full = &mut [0u8; 0][..];
    let failure = cached
        .try_execute_param_buffer_with_encoding_into(sql, &wire, encoding, None, &mut full)
        .expect_err("an exhausted writer must propagate the error");
    assert!(failure.to_string().contains("write failed"));
    cached
        .execute_with_params_and_encoding_into(sql, &input, encoding, None, &mut output)
        .expect("fresh writer");
    assert_eq!(output, expected);
    assert_eq!(
        cached
            .try_execute_param_buffer_with_encoding("SELECT 41 AS n", &[], encoding, None)
            .expect("zero parameters"),
        expected
    );
    let mut rows = Vec::new();
    StreamingExecutor::new(1024)
        .execute_streaming_batched_with_cached_params(
            cached,
            sql,
            &[ParamValue::Null],
            1,
            |bytes| {
                rows.push(bytes.to_vec());
                Ok(())
            },
            None,
            encoding,
        )
        .expect("driver describes the parameter on the uncached path");
    let null_row = cached
        .try_execute_param_buffer_with_encoding(
            sql,
            &serialize_params(&[ParamValue::Null]),
            encoding,
            None,
        )
        .expect("null baseline");
    assert_ne!(null_row, expected);
    assert_eq!(rows, [null_row]);
}

#[test]
#[ignore = "requires disposable SQL Server"]
fn should_encode_multi_result_columnar_batches_and_preserve_driver_errors() {
    use odbc_engine::engine::{ExecutionEngine, ResultEncoding, StreamingExecutor};
    use odbc_engine::plugins::PluginRegistry;
    let pool = live_pool();
    let mut lease = pool.get().expect("lease");
    let plugins = PluginRegistry::default();
    let cached = lease.cached_mut();
    assert_eq!(
        plugins
            .get_for_cached_connection(cached)
            .expect("cached")
            .name(),
        plugins
            .get_for_live_connection(cached.connection())
            .expect("live")
            .name()
    );
    let engine = ExecutionEngine::with_columnar(4, false);
    let sql="SELECT CAST(5000000000 AS bigint) AS n, CAST('12:34:56' AS time) AS t UNION ALL SELECT NULL,NULL";
    let bytes = engine.execute_query_cached(cached, sql).expect("columnar");
    let batch = engine
        .execute_multi_result_with_fetch(cached.connection(), &format!("{sql}; {sql}"), Some(1))
        .expect("multi columnar");
    assert!(batch.len() > bytes.len());
    assert!(engine
        .execute_multi_result(
            cached.connection(),
            "SELECT 1; SELECT * FROM #missing_multi"
        )
        .is_err());
    let executor = StreamingExecutor::new(128);
    let mut batches = Vec::new();
    executor
        .execute_streaming_batched_with_cached_params(
            cached,
            "SELECT CAST(? AS int) AS n UNION ALL SELECT 2",
            &[ParamValue::Integer(1)],
            1,
            |chunk| {
                batches.push(chunk.to_vec());
                Ok(())
            },
            None,
            ResultEncoding::RowMajor,
        )
        .expect("cached stream");
    assert_eq!(batches.len(), 2);
    assert_ne!(batches[0], batches[1]);
}
