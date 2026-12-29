//! Opt-in E2E: Oracle DRT1 + `ParamValue::RefCursorOut` (materialized `RC1\0`).
//!
//! The Oracle Database ODBC model omits `?` for ref-cursor parameters in the
//! call text; result sets are read via `SQLMoreResults` in procedure order. See
//! `engine::core::ref_cursor_oracle` and `doc/notes/REF_CURSOR_ORACLE_ROADMAP.md`.
//!
//! **Run (host with Oracle + Instant Client ODBC):**
//! `E2E_ORACLE_REFCURSOR=1` and `ODBC_TEST_DSN` (or `ORACLE_TEST_*` from
//! `helpers::env`); `cargo test e2e_oracle_ref_cursor_smoke -- --ignored`.

mod helpers;

use helpers::env::get_oracle_test_dsn;
use odbc_engine::engine::core::ExecutionEngine;
use odbc_engine::protocol::bound_param::{BoundParam, ParamDirection};
use odbc_engine::{OdbcConnection, OdbcEnvironment, ParamValue};

const RC1: [u8; 4] = [b'R', b'C', b'1', 0];

fn dsn_looks_oracle(s: &str) -> bool {
    let l = s.to_lowercase();
    l.contains("oracle")
        || l.contains("dbq=")
        || l.contains("orcl")
        || l.contains("service name")
        || l.contains("service_name")
}

/// Creates a small package, runs one directed call, then drops the package.
#[test]
#[ignore]
fn e2e_oracle_ref_cursor_smoke() {
    if std::env::var("E2E_ORACLE_REFCURSOR")
        .map(|s| s == "1" || s.eq_ignore_ascii_case("true"))
        .ok()
        != Some(true)
    {
        eprintln!("⚠️  set E2E_ORACLE_REFCURSOR=1 to run (requires Oracle DSN + privileges)");
        return;
    }
    let Some(dsn) = get_oracle_test_dsn() else {
        panic!("Oracle DSN required");
    };
    if !dsn_looks_oracle(&dsn) {
        panic!("Oracle test requires an Oracle DSN");
    }

    let env = OdbcEnvironment::new();
    env.init().expect("OdbcEnvironment::init");
    let conn = OdbcConnection::connect(env.get_handles(), &dsn).expect("connect");
    let handles = conn.get_handles();
    let guard = handles.lock().expect("handles");
    let arc = guard
        .get_connection(conn.get_connection_id())
        .expect("get_connection");
    let odbc = arc.lock().expect("connection");
    let engine = ExecutionEngine::new(4);
    engine.set_connection_string(&dsn);

    let package = format!("ODBC_E2E_RC_{}", std::process::id());
    let drop_sql = format!("DROP PACKAGE {package}");
    let spec = format!(
        "CREATE PACKAGE {package} AS\n\
PROCEDURE p(c1 IN OUT SYS_REFCURSOR, c2 IN OUT SYS_REFCURSOR, pjob IN VARCHAR2);\n\
END;\n"
    );
    // Keep PL/SQL statement terminators intact when creating the fixture.
    odbc.connection()
        .execute(&spec, (), None)
        .expect("create package spec");
    let body = format!(
        "CREATE PACKAGE BODY {package} AS\n\
PROCEDURE p(c1 IN OUT SYS_REFCURSOR, c2 IN OUT SYS_REFCURSOR, pjob IN VARCHAR2) AS\n\
BEGIN\n\
  OPEN c1 FOR SELECT pjob AS x FROM dual;\n\
  OPEN c2 FOR SELECT 'second' AS y FROM dual;\n\
END p;\n\
END {package};\n"
    );
    let created = odbc.connection().execute(&body, (), None).map(drop);
    if let Err(error) = created {
        let cleanup = odbc.connection().execute(&drop_sql, (), None).map(drop);
        panic!("create package body: {error}, cleanup: {cleanup:?}");
    }
    let bound = [
        BoundParam {
            direction: ParamDirection::InOut,
            value: ParamValue::RefCursorOut,
        },
        BoundParam {
            direction: ParamDirection::InOut,
            value: ParamValue::RefCursorOut,
        },
        BoundParam {
            direction: ParamDirection::Input,
            value: ParamValue::String("SALES".into()),
        },
    ];
    let sql = format!("{{ CALL {package}.p(?,?,?) }}");
    let result =
        engine.execute_query_with_bound_params_and_timeout(&odbc, &sql, &bound, Some(10), None);
    let cleanup = odbc.connection().execute(&drop_sql, (), None).map(drop);
    let buf = result.unwrap_or_else(|error| panic!("ref cursor: {error}, cleanup: {cleanup:?}"));
    cleanup.expect("drop package");
    let offset = buf.windows(4).position(|w| w == RC1).expect("RC1 footer");
    let mut footer = &buf[offset + 4..];
    fn read_u32(bytes: &mut &[u8]) -> usize {
        let (n, rest) = bytes.split_at(4);
        *bytes = rest;
        u32::from_le_bytes(n.try_into().expect("footer field")) as usize
    }
    assert_eq!(read_u32(&mut footer), 2);
    for expected in ["SALES", "second"] {
        let size = read_u32(&mut footer);
        let (blob, rest) = footer.split_at(size);
        let row = odbc_engine::BinaryProtocolDecoder::parse(blob).expect("v1 cursor");
        assert_eq!((row.row_count, row.column_count), (1, 1));
        assert_eq!(row.rows[0][0].as_deref(), Some(expected.as_bytes()));
        footer = rest;
    }
    assert!(footer.is_empty());
    drop(odbc);
    drop(guard);
    conn.disconnect().expect("disconnect");
    println!("OK Oracle REF CURSOR pair");
}
