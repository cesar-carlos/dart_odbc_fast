use super::SqlServerPlugin;
use crate::engine::identifier::{quote_identifier, IdentifierQuoting};
use crate::error::Result;

use super::super::capabilities::returning::DmlVerb;
use super::super::capabilities::Returnable;

impl Returnable for SqlServerPlugin {
    fn supports_returning(&self) -> bool {
        true
    }

    fn append_returning_clause(
        &self,
        sql: &str,
        verb: DmlVerb,
        columns: &[&str],
    ) -> Result<String> {
        // SQL Server uses OUTPUT INSERTED.* / DELETED.* / both.
        let prefix = match verb {
            DmlVerb::Insert => "INSERTED",
            DmlVerb::Delete => "DELETED",
            DmlVerb::Update => "INSERTED",
        };
        let cols = columns
            .iter()
            .map(|c| -> Result<String> {
                let q = quote_identifier(c, IdentifierQuoting::Brackets)?;
                Ok(format!("{prefix}.{q}"))
            })
            .collect::<Result<Vec<_>>>()?
            .join(", ");

        if cols.is_empty() {
            return Err(crate::error::OdbcError::ValidationError(
                "OUTPUT requires at least one column".into(),
            ));
        }
        let sql = sql.trim_end().trim_end_matches(';').trim_end();
        let (head, tail) = sql.split_at(output_position(sql, verb));
        let space = if tail.starts_with(|ch: char| ch.is_ascii_alphabetic()) {
            " "
        } else {
            ""
        };
        Ok(format!("{head} OUTPUT {cols}{space}{tail}"))
    }
}

// Return the end of the preceding token, keeping whitespace and comments
// with the following clause. Only outer T-SQL tokens can start a clause.
fn output_position(sql: &str, verb: DmlVerb) -> usize {
    let bytes = sql.as_bytes();
    let mut i = 0;
    let mut end = 0;
    let mut depth = 0usize;
    let mut delete_target = false;
    while i < bytes.len() {
        let start = i;
        match bytes[i] {
            b if b.is_ascii_whitespace() => {
                i += 1;
                continue;
            }
            b'-' if bytes.get(i + 1) == Some(&b'-') => {
                i += 2;
                while i < bytes.len() && !matches!(bytes[i], b'\r' | b'\n') {
                    i += 1;
                }
                continue;
            }
            b'/' if bytes.get(i + 1) == Some(&b'*') => {
                i += 2;
                let mut nesting = 1;
                while nesting > 0 && i < bytes.len() {
                    match bytes.get(i..i + 2) {
                        Some(b"/*") => {
                            nesting += 1;
                            i += 2;
                        }
                        Some(b"*/") => {
                            nesting -= 1;
                            i += 2;
                        }
                        _ => i += 1,
                    }
                }
                continue;
            }
            b'\'' | b'"' | b'[' => {
                let close = if bytes[i] == b'[' { b']' } else { bytes[i] };
                i += 1;
                while i < bytes.len() {
                    i += 1;
                    if bytes[i - 1] == close {
                        if bytes.get(i) != Some(&close) {
                            break;
                        }
                        i += 1;
                    }
                }
                if depth == 0 {
                    delete_target = true;
                }
            }
            b'(' => {
                depth += 1;
                i += 1;
            }
            b')' => {
                depth = depth.saturating_sub(1);
                i += 1;
            }
            b';' if depth == 0 && end != 0 => break,
            _ => {
                while i < bytes.len()
                    && (bytes[i].is_ascii_alphanumeric()
                        || matches!(bytes[i], b'_' | b'@' | b'#' | b'$' | 128..=255))
                {
                    i += 1;
                }
                if i == start {
                    i += 1;
                }
                if depth == 0 {
                    let word = sql[start..i].to_ascii_uppercase();
                    let boundary = match verb {
                        DmlVerb::Insert => matches!(
                            word.as_str(),
                            "DEFAULT" | "VALUES" | "SELECT" | "EXEC" | "EXECUTE"
                        ),
                        DmlVerb::Update => matches!(word.as_str(), "FROM" | "WHERE" | "OPTION"),
                        DmlVerb::Delete => match word.as_str() {
                            "WHERE" | "OPTION" => true,
                            "FROM" => delete_target,
                            "DELETE" | "TOP" | "PERCENT" => {
                                delete_target = false;
                                false
                            }
                            _ => {
                                delete_target = true;
                                false
                            }
                        },
                    };
                    if boundary {
                        break;
                    }
                }
            }
        }
        end = i;
    }
    end
}
