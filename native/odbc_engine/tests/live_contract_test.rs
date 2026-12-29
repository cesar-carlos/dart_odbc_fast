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
      N'ODBC', 0x0041 UNION ALL SELECT NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL",(),None)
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
    assert_eq!(rows.columns.len(), 8);
    for (index, col) in rows.columns.into_iter().enumerate() {
        match col.data {
            ColumnData::Integer(v) => assert_eq!(v, [Some(12), None]),
            ColumnData::BigInt(v) => assert_eq!(v, [Some(5000000000), None]),
            ColumnData::Binary(v) => assert_eq!(v, [Some(vec![0, 65]), None]),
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
