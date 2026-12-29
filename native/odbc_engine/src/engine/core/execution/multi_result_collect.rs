use super::param_binding::{plan_multi_input, MultiInputPlan};
use super::ExecutionEngine;
use crate::engine::dbms_info::bind_connection_inputs;
use crate::error::{OdbcError, Result};
use crate::protocol::{
    param_values_to_input_params, param_values_to_input_params_with_descriptions, MultiResultItem,
    MultiResultWriter, ParamValue,
};
use odbc_api::handles::{AsStatementRef, SqlResult, Statement};
use odbc_api::{Connection, CursorImpl};

/// Returns true when the underlying ODBC error means "no more result sets",
/// i.e. SQLSTATE 02000 ("no data") which corresponds to the SQL_NO_DATA return code.
///
/// Replaces the previous `e.to_string().contains("SQL_NO_DATA")` heuristic (A13).
pub(super) fn is_no_more_results(err: &OdbcError) -> bool {
    let s = err.sqlstate();
    // SQLSTATE 02000 = "no data" (SQL_NO_DATA)
    s == [b'0', b'2', b'0', b'0', b'0']
}

/// Normalizes ODBC `row_count()` (`None` → 0) for wire encoding.
pub(super) fn odbc_row_count_i64(count: Option<usize>) -> i64 {
    count.map(|n| n as i64).unwrap_or(0)
}

// Extension v1 is negotiated via a separate symbol. Legacy callers keep
// the original MULT header and integer projection, including zero for None.
fn finish_buffer(writer: MultiResultWriter, counts: bool) -> Result<Vec<u8>> {
    let mut bytes = writer.finish()?;
    if counts {
        bytes[6..8].copy_from_slice(&1u16.to_le_bytes());
    }
    Ok(bytes)
}

fn initial_count<S: AsStatementRef>(
    stmt: &mut S,
    count: Option<usize>,
    source: Option<&Connection<'static>>,
) -> i64 {
    classify_count(stmt, count.map(|n| n as i64), source)
}

fn classify_count<S: AsStatementRef>(
    stmt: &mut S,
    count: Option<i64>,
    source: Option<&Connection<'static>>,
) -> i64 {
    use crate::engine::core::{ENGINE_SQLSERVER, ENGINE_UNKNOWN};
    let Some(conn) = source.filter(|_| matches!(count, None | Some(0))) else {
        return count.unwrap_or(0);
    };
    let driver = crate::engine::dbms_info::detect_engine_id(conn);
    match driver {
        Ok(ENGINE_SQLSERVER) => match nocount_status(stmt) {
            Some(true) => -2,
            Some(false) => count.unwrap_or(-3),
            None => -3,
        },
        Ok(ENGINE_UNKNOWN) | Err(_) => -3,
        Ok(_) => count.unwrap_or(-3),
    }
}

// Read immediately, before SQLMoreResults changes the current statement.
fn nocount_status<S: AsStatementRef>(stmt: &mut S) -> Option<bool> {
    use odbc_api::sys::{HStmt, Pointer, SQLGetStmtAttrW, SqlReturn};
    const SQL_SOPT_SS_NOCOUNT_STATUS: i32 = 1231;
    type GetAttr = unsafe extern "system" fn(HStmt, i32, Pointer, i32, *mut i32) -> SqlReturn;
    let mut value: usize = 0;
    let handle = stmt.as_stmt_ref();
    // SAFETY: ODBC uses SQLINTEGER for the attribute. StatementAttribute
    // is repr(i32) but cannot represent vendor codes. Only the argument
    // type changes, never the ABI. The live HSTMT and aligned SQLLEN
    // storage outlive the synchronous call. Drivers can write a DWORD.
    let rc = unsafe {
        let get: GetAttr = std::mem::transmute(SQLGetStmtAttrW as *const ());
        get(
            handle.as_sys(),
            SQL_SOPT_SS_NOCOUNT_STATUS,
            std::ptr::from_mut(&mut value).cast(),
            std::mem::size_of_val(&value) as i32,
            std::ptr::null_mut(),
        )
    };
    if rc != SqlReturn::SUCCESS && rc != SqlReturn::SUCCESS_WITH_INFO {
        return None;
    }
    match value as u32 {
        0 => Some(false),
        1 => Some(true),
        _ => None,
    }
}

/// After the first encoded cursor, reserve room for a few similar siblings so
/// small multi-result batches avoid realloc cascades in [`MultiResultWriter`].
fn push_first_or_next_result_set(writer: &mut MultiResultWriter, encoded: Vec<u8>) -> Result<()> {
    if writer.item_count() == 0 {
        writer.reserve_similar(encoded.len(), 3);
    }
    writer.push_result_set(encoded)
}

impl ExecutionEngine {
    pub(super) fn execute_multi_result_inner(
        &self,
        conn: &Connection<'static>,
        sql: &str,
        fetch_size: Option<u32>,
    ) -> Result<Vec<u8>> {
        let mut stmt = conn.prepare(sql).map_err(OdbcError::from)?;
        let mut writer = MultiResultWriter::new();

        // Encode the initial result inside a scope that bounds the cursor's
        // borrow on `stmt`. We use `cursor.into_stmt()` to drop the cursor
        // *without* calling `SQLCloseCursor` -- which is essential, because
        // `SQLCloseCursor` discards the pending result sets that follow it.
        let had_initial_cursor = {
            let initial_cursor = stmt.execute(()).map_err(OdbcError::from)?;
            if let Some(cursor) = initial_cursor {
                let (encoded, cursor) = self.encode_cursor_owned(cursor, fetch_size)?;
                push_first_or_next_result_set(&mut writer, encoded)?;
                // Consume cursor *without* close_cursor (preserves pending
                // result sets for SQLMoreResults below).
                let _stmt_ref = cursor.into_stmt();
                true
            } else {
                false
            }
        };

        if !had_initial_cursor {
            let rc = odbc_row_count_i64(stmt.row_count().map_err(OdbcError::from)?);
            writer.push_row_count(rc)?;
        }

        self.drive_more_results(&mut stmt, &mut writer, fetch_size, None)?;
        writer.finish()
    }

    pub(super) fn execute_multi_result_with_params_inner(
        &self,
        conn: &Connection<'static>,
        sql: &str,
        params: &[ParamValue],
        fetch_size: Option<u32>,
        counts: bool,
    ) -> Result<Vec<u8>> {
        let source = counts.then_some(conn);
        let plan = plan_multi_input(params)?;
        if let MultiInputPlan::Inferred(parameters) = plan {
            let parameters = bind_connection_inputs(conn, parameters)?;
            let mut prealloc = conn.preallocate().map_err(OdbcError::from)?;
            let mut writer = MultiResultWriter::new();

            let had_initial_cursor = {
                let initial_cursor = if parameters.is_empty() {
                    prealloc.execute(sql, ()).map_err(OdbcError::from)?
                } else {
                    prealloc
                        .execute(sql, parameters.as_slice())
                        .map_err(OdbcError::from)?
                };

                if let Some(cursor) = initial_cursor {
                    let (encoded, cursor) = self.encode_cursor_owned(cursor, fetch_size)?;
                    push_first_or_next_result_set(&mut writer, encoded)?;
                    let _stmt_ref = cursor.into_stmt();
                    true
                } else {
                    false
                }
            };

            if !had_initial_cursor {
                let count = prealloc.row_count().map_err(OdbcError::from)?;
                let rc = initial_count(&mut prealloc, count, source);
                writer.push_row_count(rc)?;
            }

            self.drive_more_results(&mut prealloc, &mut writer, fetch_size, source)?;
            return finish_buffer(writer, counts);
        }

        let mut stmt = conn.prepare(sql).map_err(OdbcError::from)?;
        let parameters = match plan {
            MultiInputPlan::Inferred(_) => {
                unreachable!("inference path handled above")
            }
            MultiInputPlan::PreparedStandard if params.is_empty() => Vec::new(),
            MultiInputPlan::PreparedNullAware => {
                let descriptions = stmt
                    .parameter_descriptions()
                    .map_err(OdbcError::from)?
                    .collect::<std::result::Result<Vec<_>, _>>()
                    .map_err(OdbcError::from)?;
                param_values_to_input_params_with_descriptions(params, &descriptions)?
            }
            MultiInputPlan::PreparedStandard => param_values_to_input_params(params)?,
        };
        let parameters = bind_connection_inputs(conn, parameters)?;
        let mut writer = MultiResultWriter::new();

        let had_initial_cursor = {
            let initial_cursor = if parameters.is_empty() {
                stmt.execute(()).map_err(OdbcError::from)?
            } else {
                stmt.execute(parameters.as_slice())
                    .map_err(OdbcError::from)?
            };

            if let Some(cursor) = initial_cursor {
                let (encoded, cursor) = self.encode_cursor_owned(cursor, fetch_size)?;
                push_first_or_next_result_set(&mut writer, encoded)?;
                // Same SQLCloseCursor avoidance as in `execute_multi_result_inner`.
                let _stmt_ref = cursor.into_stmt();
                true
            } else {
                false
            }
        };

        if !had_initial_cursor {
            let count = stmt.row_count().map_err(OdbcError::from)?;
            let rc = initial_count(&mut stmt, count, source);
            writer.push_row_count(rc)?;
        }

        self.drive_more_results(&mut stmt, &mut writer, fetch_size, source)?;
        finish_buffer(writer, counts)
    }

    fn drive_more_results<S: AsStatementRef>(
        &self,
        stmt: &mut S,
        writer: &mut MultiResultWriter,
        fetch_size: Option<u32>,
        source: Option<&Connection<'static>>,
    ) -> Result<()> {
        self.visit_more_results(stmt, fetch_size, source, |item| match item {
            MultiResultItem::ResultSet(bytes) => push_first_or_next_result_set(writer, bytes),
            MultiResultItem::RowCount(count) => writer.push_row_count(count),
        })
    }

    /// Walk every additional result set produced by `stmt` after the first
    /// one was encoded by the caller. Drives `Statement::more_results` (raw
    /// `SQLMoreResults`) so we keep advancing regardless of whether each
    /// step yields a cursor or a row-count.
    ///
    /// **M1 fix (v3.2.0)** — closes the long-standing gap where the previous
    /// implementation silently dropped result sets following a row-count-only
    /// first statement:
    ///
    /// 1. cursor → cursor → cursor                  (already worked)
    /// 2. row-count → row-count → row-count         (now collects all)
    /// 3. row-count → cursor                        ← was broken
    /// 4. cursor → row-count                        ← was broken
    pub(super) fn visit_more_results<S>(
        &self,
        stmt: &mut S,
        fetch_size: Option<u32>,
        source: Option<&Connection<'static>>,
        mut push: impl FnMut(MultiResultItem) -> Result<()>,
    ) -> Result<()>
    where
        S: AsStatementRef,
    {
        loop {
            // SAFETY: caller guarantees no live cursor borrow on `stmt`.
            // `Statement::more_results` is `unsafe` precisely because it
            // would invalidate any outstanding cursor; `encode_cursor_owned`
            // always consumes the cursor it receives, so this contract holds.
            let advance = unsafe { stmt.as_stmt_ref().more_results() };
            match advance {
                SqlResult::NoData => return Ok(()),
                SqlResult::Success(()) | SqlResult::SuccessWithInfo(()) => { /* continue */ }
                SqlResult::Error { .. } => {
                    let err = advance
                        .into_result(&stmt.as_stmt_ref())
                        .err()
                        .map(OdbcError::from)
                        .unwrap_or_else(|| OdbcError::OdbcApi("SQLMoreResults failed".to_string()));
                    if is_no_more_results(&err) {
                        return Ok(());
                    }
                    return Err(err);
                }
                SqlResult::NeedData => {
                    return Err(OdbcError::OdbcApi(
                        "Unexpected SQLMoreResults state: NeedData".to_string(),
                    ));
                }
                SqlResult::StillExecuting => {
                    return Err(OdbcError::OdbcApi(
                        "Unexpected SQLMoreResults state: StillExecuting".to_string(),
                    ));
                }
            }

            // Disambiguate cursor-vs-rowcount via num_result_cols().
            let cols = stmt
                .as_stmt_ref()
                .num_result_cols()
                .into_result(&stmt.as_stmt_ref())
                .map_err(OdbcError::from)?;
            if cols > 0 {
                // SAFETY: we just observed `num_result_cols > 0` after a
                // successful `SQLMoreResults`, so the statement currently
                // exposes a cursor; we hold no other live borrow of `stmt`.
                // We take care to consume the cursor via `into_stmt()` so the
                // pending result sets after this one are not discarded by
                // `SQLCloseCursor`.
                let cursor = unsafe { CursorImpl::new(stmt.as_stmt_ref()) };
                let (encoded, cursor) = self.encode_cursor_owned(cursor, fetch_size)?;
                push(MultiResultItem::ResultSet(encoded))?;
                let _stmt_ref = cursor.into_stmt();
            } else {
                let rc = stmt
                    .as_stmt_ref()
                    .row_count()
                    .into_result(&stmt.as_stmt_ref())
                    .map_err(OdbcError::from)?;
                push(MultiResultItem::RowCount(classify_count(
                    stmt,
                    Some(rc as i64),
                    source,
                )))?;
            }
        }
    }

    /// Like [`Self::drive_more_results`], but only collects cursor result
    /// sets, encoded as v1 (for the `RC1\0` trailer), skipping row-count-only
    /// steps while still advancing.
    pub(super) fn drive_more_ref_cursor_blobs<S>(
        &self,
        stmt: &mut S,
        out: &mut Vec<Vec<u8>>,
    ) -> Result<()>
    where
        S: AsStatementRef,
    {
        loop {
            // SAFETY: caller guarantees no live cursor borrow on `stmt`; each
            // encoded cursor is consumed via `into_stmt()` before the next advance.
            let advance = unsafe { stmt.as_stmt_ref().more_results() };
            match advance {
                SqlResult::NoData => return Ok(()),
                SqlResult::Success(()) | SqlResult::SuccessWithInfo(()) => {}
                SqlResult::Error { .. } => {
                    let err = advance
                        .into_result(&stmt.as_stmt_ref())
                        .err()
                        .map(OdbcError::from)
                        .unwrap_or_else(|| {
                            OdbcError::OdbcApi("SQLMoreResults failed (ref cursor)".to_string())
                        });
                    if is_no_more_results(&err) {
                        return Ok(());
                    }
                    return Err(err);
                }
                SqlResult::NeedData => {
                    return Err(OdbcError::OdbcApi(
                        "Unexpected SQLMoreResults state: NeedData (ref cursor)".to_string(),
                    ));
                }
                SqlResult::StillExecuting => {
                    return Err(OdbcError::OdbcApi(
                        "Unexpected SQLMoreResults state: StillExecuting (ref cursor)".to_string(),
                    ));
                }
            }
            let cols = stmt
                .as_stmt_ref()
                .num_result_cols()
                .into_result(&stmt.as_stmt_ref())
                .map_err(OdbcError::from)?;
            if cols > 0 {
                // SAFETY: `num_result_cols > 0` after a successful
                // `SQLMoreResults`; no other live borrow of `stmt` is held.
                let mut cursor = unsafe { CursorImpl::new(stmt.as_stmt_ref()) };
                out.push(self.encode_cursor_v1(&mut cursor)?);
                let _ = cursor.into_stmt();
            } else {
                let _ = stmt
                    .as_stmt_ref()
                    .row_count()
                    .into_result(&stmt.as_stmt_ref())
                    .map_err(OdbcError::from)?;
            }
        }
    }
}
