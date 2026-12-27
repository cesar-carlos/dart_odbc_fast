use super::*;
use crate::error::{OdbcError, Result};
use crate::handles::CachedConnection;
use odbc_api::handles::{AsStatementRef, SqlResult, Statement};
use odbc_api::{sys, ResultSetMetadata};

// Match the package's maximum FFI buffer. Bound memory independently of column count.
const MAX_BYTES: usize = 16 * 1024 * 1024;
const NAME_UNITS: usize = i16::MAX as usize;

#[derive(serde::Serialize)]
#[serde(rename_all = "camelCase")]
struct Column {
    name: String,
    sql_type: Option<i16>,
    size: Option<i64>,
    precision: Option<i64>,
    scale: Option<i16>,
    nullable: Option<bool>,
}

fn read_column(stmt: &impl Statement, index: u16, name: &mut [u16; NAME_UNITS]) -> Result<Column> {
    let mut len = 0;
    let mut code = sys::SqlDataType::UNKNOWN_TYPE;
    let mut size = 0;
    let mut scale = 0;
    let mut nullable = sys::Nullability::UNKNOWN;
    // SAFETY: stmt borrows the live prepared handle. All outputs are disjoint,
    // writable and valid for the call, and the length is in UTF-16 units.
    let status = unsafe {
        sys::SQLDescribeColW(
            stmt.as_sys(),
            index,
            name.as_mut_ptr(),
            i16::MAX,
            &mut len,
            &mut code,
            &mut size,
            &mut scale,
            &mut nullable,
        )
    };
    if status == sys::SqlReturn::ERROR {
        SqlResult::<()>::Error {
            function: "SQLDescribeColW",
        }
        .into_result(stmt)?;
    }
    // Truncation, malformed lengths and driver warnings must not trigger retries.
    if status != sys::SqlReturn::SUCCESS || !(1..i16::MAX).contains(&len) {
        return Err(invalid());
    }
    let label = String::from_utf16(&name[..len as usize]).map_err(|_| invalid())?;
    if label.trim().is_empty() || label.contains('\0') {
        return Err(invalid());
    }
    let exact = matches!(code, sys::SqlDataType::NUMERIC | sys::SqlDataType::DECIMAL);
    let size = i64::try_from(size).ok().filter(|n| *n > 0);
    Ok(Column {
        name: label,
        sql_type: (code.0 != 0).then_some(code.0),
        size,
        precision: if exact { size } else { None },
        scale: exact.then_some(scale),
        nullable: match nullable {
            sys::Nullability::UNKNOWN => None,
            sys::Nullability::NULLABLE => Some(true),
            sys::Nullability::NO_NULLS => Some(false),
            _ => return Err(invalid()),
        },
    })
}

fn encode_columns(count: i16, mut column: impl FnMut(u16) -> Result<Column>) -> Result<Vec<u8>> {
    if count <= 0 {
        return Err(invalid());
    }
    let mut json = vec![b'['];
    for index in 1..=count as u16 {
        if index > 1 {
            json.push(b',');
        }
        serde_json::to_writer(&mut json, &column(index)?).map_err(|_| invalid())?;
        if json.len() >= MAX_BYTES {
            return Err(invalid());
        }
    }
    json.push(b']');
    Ok(json)
}

fn invalid() -> OdbcError {
    OdbcError::ValidationError("Invalid PostgreSQL description".into())
}

fn check_statement(bytes: &[u8]) -> Result<&str> {
    let sql = std::str::from_utf8(bytes).map_err(|_| invalid())?;
    let first = sql.split_ascii_whitespace().next().ok_or_else(invalid)?;
    if !first.eq_ignore_ascii_case("select") || sql.contains(['\0', ';', '?']) {
        return Err(invalid());
    }
    Ok(sql)
}

fn supports_prepare(dbms: &str, driver: &str) -> bool {
    dbms.eq_ignore_ascii_case("PostgreSQL")
        && matches!(
            driver.to_ascii_lowercase().as_str(),
            "psqlodbc35w.dll" | "psqlodbcw.dll" | "psqlodbcw.so" | "psqlodbcw.so.0"
        )
}

// Use SQLGetInfo on the borrowed connection, never a DSN hint or test query.
fn supported(conn: &CachedConnection) -> Result<bool> {
    let dbms = conn.connection().database_management_system_name()?;
    Ok(crate::engine::odbc_get_info::driver_name(conn.connection())
        .is_some_and(|driver| supports_prepare(&dbms, &driver)))
}

fn on_connection<T>(id: u32, action: impl FnOnce(&CachedConnection) -> Result<T>) -> Result<T> {
    let Some(mut state) = try_lock_global_state() else {
        return Err(OdbcError::InternalError(
            "Connection state unavailable".into(),
        ));
    };
    let target = take_runnable_connection(&mut state, id)?;
    let mut guard = RunnableTargetGuard::new(id, target);
    drop(state);
    guard.target_mut().with_cached(action)
}

/// Returns 1 only for a live PostgreSQL connection using Unicode psqlODBC.
/// Missing handles, driver errors and unsupported combinations return 0.
#[no_mangle]
pub extern "C" fn odbc_supports_describe_query_v1(conn_id: c_uint) -> c_int {
    crate::ffi_guard_int!({ c_int::from(matches!(on_connection(conn_id, supported), Ok(true))) })
}

fn describe(conn: &CachedConnection, sql: &str) -> Result<Vec<u8>> {
    // Recheck under the same lock as preparation, even for direct ABI callers.
    if !supported(conn)? {
        return Err(OdbcError::UnsupportedFeature(
            "Requires PostgreSQL Unicode psqlODBC".into(),
        ));
    }
    // This handle is never executed or cached. Drop it before returning the session.
    let mut prepared = conn.connection().prepare(sql)?;
    let count = prepared.num_result_cols()?;
    let stmt = prepared.as_stmt_ref();
    let mut name = [0; NAME_UNITS];
    encode_columns(count, |index| read_column(&stmt, index, &mut name))
}

/// Describes one PostgreSQL SELECT without execution. Output: ordered JSON column objects.
/// Returns 0 on success, -1 on refusal or -2 for insufficient output capacity.
///
/// # Safety
/// Caller must keep the UTF-8 input and nonoverlapping writable outputs valid
/// for their specified lengths for this call. No pointers are retained.
#[no_mangle]
pub unsafe extern "C" fn odbc_describe_query_v1(
    conn_id: c_uint,
    sql: *const u8,
    sql_len: c_uint,
    buffer: *mut u8,
    buffer_len: c_uint,
    out_written: *mut c_uint,
) -> c_int {
    crate::ffi_guard_int!({
        if out_written.is_null() || !out_written.is_aligned() {
            return -1;
        }
        set_out_written_zero(out_written);
        if sql.is_null()
            || !(1..=MAX_BYTES).contains(&(sql_len as usize))
            || buffer_len as usize > isize::MAX as usize
            || !require_output_buffer(buffer, buffer_len, out_written)
        {
            return -1;
        }
        // SAFETY: caller guarantees readable input, length is bounded and nonzero.
        let bytes = unsafe { std::slice::from_raw_parts(sql, sql_len as usize) };
        let result = check_statement(bytes)
            .and_then(|statement| on_connection(conn_id, |conn| describe(conn, statement)));
        match result {
            Ok(data) => write_utf8_output(&data, buffer, buffer_len, out_written),
            Err(e) => {
                if let Some(mut state) = try_lock_global_state() {
                    set_connection_structured_error(&mut state, conn_id, e.to_structured());
                }
                -1
            }
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn should_bound_json_by_bytes_instead_of_application_column_limits() {
        let column = |name: String| {
            Ok(Column {
                name,
                sql_type: None,
                size: None,
                precision: None,
                scale: None,
                nullable: None,
            })
        };
        let encoded = encode_columns(1025, |_| column("x".repeat(257))).expect("valid wide result");
        let rows: Vec<serde_json::Value> = serde_json::from_slice(&encoded).expect("valid JSON");
        assert_eq!(rows.len(), 1025);
        assert!(rows[0]["sqlType"].is_null());
        assert!(encode_columns(0, |_| column("a".into())).is_err());
        assert!(encode_columns(600, |_| column("x".repeat(32000))).is_err());
    }

    #[test]
    fn postgres_description_requires_unicode_psqlodbc() {
        assert_eq!(odbc_supports_describe_query_v1(0), 0);
        assert!(!supports_prepare("PostgreSQL", "psqlodbc30a.dll"));
        assert!(!supports_prepare(
            "PostgreSQL compatible",
            "psqlodbc35w.dll"
        ));
        assert!(!supports_prepare("SQL Server", "psqlodbc35w.dll"));
        assert!(supports_prepare("PostgreSQL", "PSQLODBC35W.DLL"));
        assert!(supports_prepare("PostgreSQL", "psqlodbcw.so"));
        assert!(!supports_prepare("PostgreSQL", ""));
        assert!(!supports_prepare("PostgreSQL", "psqlodbc35w.dll.fake"));
        assert!(!supports_prepare("PostgreSQL", "unknown"));
    }

    #[test]
    fn postgres_description_refuses_ambiguous_statements() {
        for sql in [
            "",
            "delete from t",
            "select a;select b",
            "select ?",
            "select \0",
        ] {
            assert!(check_statement(sql.as_bytes()).is_err());
        }
        assert!(check_statement(b" SELECT id FROM test").is_ok());
        assert!(check_statement(&[0xff]).is_err());
    }

    #[test]
    fn postgres_description_refuses_invalid_inputs_without_output() {
        let mut written = 42;
        let mut out = [0u8; 8];
        for sql in ["SELECT 1", ""] {
            // SAFETY: slices and length output are live and disjoint.
            let status = unsafe {
                odbc_describe_query_v1(
                    0,
                    sql.as_ptr(),
                    sql.len() as u32,
                    out.as_mut_ptr(),
                    8,
                    &mut written,
                )
            };
            assert_eq!(status, -1);
            assert_eq!(written, 0);
        }
    }
}
