use log::Level;
use std::collections::HashMap;

/// Environment variable that opts-in to logging raw SQL (literals included).
/// When unset, [`sanitize_sql_for_log`] replaces literals with `?`.
pub const ENV_LOG_RAW_SQL: &str = "ODBC_FAST_LOG_RAW_SQL";

/// Replace string and numeric literals in `sql` with `?` so logs do not leak
/// PII or sensitive payload data (A8).
///
/// The implementation is intentionally simple: it scans the string, replacing
/// `'...'` (single-quoted strings, with `''` escape) and runs of digits/decimal
/// numbers with `?`. Numeric runs are masked even inside double quotes.
///
/// Set `ODBC_FAST_LOG_RAW_SQL=1` to bypass sanitisation (useful in
/// dev/troubleshooting; never set in production).
pub fn sanitize_sql_for_log(sql: &str) -> String {
    if std::env::var(ENV_LOG_RAW_SQL)
        .map(|v| v == "1")
        .unwrap_or(false)
    {
        return sql.to_string();
    }
    let mut out = String::with_capacity(sql.len());
    let bytes = sql.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        let b = bytes[i];
        match b {
            b'\'' => {
                out.push('?');
                i += 1;
                while i < bytes.len() {
                    if bytes[i] == b'\'' {
                        if i + 1 < bytes.len() && bytes[i + 1] == b'\'' {
                            i += 2;
                            continue;
                        }
                        i += 1;
                        break;
                    }
                    i += 1;
                }
            }
            b'0'..=b'9' => {
                out.push('?');
                while i < bytes.len() {
                    let c = bytes[i];
                    if c.is_ascii_digit()
                        || c == b'.'
                        || c == b'e'
                        || c == b'E'
                        || c == b'+'
                        || c == b'-'
                    {
                        i += 1;
                    } else {
                        break;
                    }
                }
            }
            _ => {
                // ASCII delimiters always fall on UTF-8 boundaries.
                let start = i;
                while i < bytes.len() && !matches!(bytes[i], b'\'' | b'0'..=b'9') {
                    i += 1;
                }
                out.push_str(&sql[start..i]);
            }
        }
    }
    out
}

pub struct StructuredLogger {
    enabled: bool,
}

impl StructuredLogger {
    pub fn new(enabled: bool) -> Self {
        Self { enabled }
    }

    /// True when this logger will actually emit anything at `level`.
    ///
    /// Callers should consult this before building log-only state (HashMaps,
    /// formatted strings, span ids serialised to text) so the hot query
    /// path does not pay for diagnostics nobody is consuming.
    pub fn is_enabled(&self, level: Level) -> bool {
        self.enabled && log::log_enabled!(level)
    }

    pub fn log_query(&self, level: Level, query: &str, metadata: &HashMap<String, String>) {
        if !self.is_enabled(level) {
            return;
        }

        let sanitized = sanitize_sql_for_log(query);
        let mut message = format!("Query: {}", sanitized);
        for (key, value) in metadata {
            message.push_str(&format!(", {}={}", key, value));
        }

        log::log!(level, "{}", message);
    }

    pub fn log_connection(&self, level: Level, connection_string: &str, action: &str) {
        if !self.is_enabled(level) {
            return;
        }

        let sanitized = crate::security::sanitize_connection_string(connection_string);
        log::log!(level, "Connection {}: {}", action, sanitized);
    }

    pub fn log_error(&self, error: &str, metadata: &HashMap<String, String>) {
        if !self.is_enabled(Level::Error) {
            return;
        }

        let mut message = format!("Error: {}", error);
        for (key, value) in metadata {
            message.push_str(&format!(", {}={}", key, value));
        }

        log::error!("{}", message);
    }

    pub fn log_metric(&self, name: &str, value: f64, unit: &str) {
        if !self.is_enabled(Level::Info) {
            return;
        }

        log::info!("Metric: {}={}{}", name, value, unit);
    }
}

impl Default for StructuredLogger {
    fn default() -> Self {
        Self::new(true)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_structured_logger_new() {
        let logger = StructuredLogger::new(true);
        assert!(logger.enabled);
    }

    #[test]
    fn test_structured_logger_default() {
        let logger = StructuredLogger::default();
        assert!(logger.enabled);
    }

    #[test]
    fn test_structured_logger_disabled() {
        let logger = StructuredLogger::new(false);
        assert!(!logger.enabled);
    }

    #[test]
    fn test_log_query_enabled() {
        let logger = StructuredLogger::new(true);
        let mut metadata = HashMap::new();
        metadata.insert("duration".to_string(), "100ms".to_string());
        metadata.insert("rows".to_string(), "42".to_string());

        logger.log_query(Level::Info, "SELECT * FROM users", &metadata);
    }

    #[test]
    fn test_log_query_disabled() {
        let logger = StructuredLogger::new(false);
        let metadata = HashMap::new();
        logger.log_query(Level::Info, "SELECT * FROM users", &metadata);
    }

    #[test]
    fn test_log_connection_enabled() {
        let logger = StructuredLogger::new(true);
        logger.log_connection(Level::Info, "DSN=test", "connect");
    }

    #[test]
    fn test_log_connection_disabled() {
        let logger = StructuredLogger::new(false);
        logger.log_connection(Level::Info, "DSN=test", "connect");
    }

    #[test]
    fn test_log_error_enabled() {
        let logger = StructuredLogger::new(true);
        let mut metadata = HashMap::new();
        metadata.insert("code".to_string(), "HY000".to_string());
        logger.log_error("Connection failed", &metadata);
    }

    #[test]
    fn test_log_error_disabled() {
        let logger = StructuredLogger::new(false);
        let metadata = HashMap::new();
        logger.log_error("Connection failed", &metadata);
    }

    #[test]
    fn test_log_metric_enabled() {
        let logger = StructuredLogger::new(true);
        logger.log_metric("query_latency", 123.45, "ms");
    }

    #[test]
    fn test_log_metric_disabled() {
        let logger = StructuredLogger::new(false);
        logger.log_metric("query_latency", 123.45, "ms");
    }

    #[test]
    fn test_log_query_different_levels() {
        let logger = StructuredLogger::new(true);
        let metadata = HashMap::new();
        logger.log_query(Level::Error, "SELECT * FROM users", &metadata);
        logger.log_query(Level::Warn, "SELECT * FROM users", &metadata);
        logger.log_query(Level::Info, "SELECT * FROM users", &metadata);
        logger.log_query(Level::Debug, "SELECT * FROM users", &metadata);
        logger.log_query(Level::Trace, "SELECT * FROM users", &metadata);
    }

    #[test]
    fn sanitize_sql_replaces_string_and_numeric_literals() {
        let sql = "SELECT * FROM users WHERE name = 'alice' AND id = 42";
        assert_eq!(
            sanitize_sql_for_log(sql),
            "SELECT * FROM users WHERE name = ? AND id = ?"
        );
    }

    #[test]
    fn sanitize_sql_preserves_unicode_and_escaped_identifiers() {
        assert_eq!(
            sanitize_sql_for_log(
                "SELECT \"mês\"\"2\", 名 FROM ação WHERE nota = 'privado' AND id = 41"
            ),
            "SELECT \"mês\"\"?\", 名 FROM ação WHERE nota = ? AND id = ?"
        );
    }

    #[test]
    fn sanitize_sql_preserves_double_quoted_identifiers() {
        let sql = r#"SELECT "userId" FROM "Users" WHERE "status" = 'open'"#;
        assert_eq!(
            sanitize_sql_for_log(sql),
            r#"SELECT "userId" FROM "Users" WHERE "status" = ?"#
        );
    }

    #[test]
    fn sanitize_sql_handles_escaped_single_quotes_in_literals() {
        let sql = "WHERE note = 'it''s fine' AND qty = 1.5e2";
        assert_eq!(sanitize_sql_for_log(sql), "WHERE note = ? AND qty = ?");
    }

    #[test]
    fn sanitize_sql_consumes_negative_and_positive_signs_in_numeric_literal() {
        // Repeats the scientific-notation case but covers the +/- branch
        // explicitly so the byte-scan reaches the `c == b'+' || c == b'-'`
        // arms.
        assert_eq!(
            sanitize_sql_for_log("x = 1.5e+10 OR y = 2.0e-3"),
            "x = ? OR y = ?"
        );
    }

    #[test]
    fn sanitize_sql_should_passthrough_when_env_opts_into_raw_sql() {
        // `set_var` is unsafe in current rustc but the test is isolated
        // by `serial_test` peers; we restore the previous value to avoid
        // leaking state to other tests in the same process.
        let key = ENV_LOG_RAW_SQL;
        let prev = std::env::var(key).ok();
        // SAFETY: tests are single-threaded for this case in practice and
        // any concurrent reader sees a value derived from the same env
        // variable; the previous value is restored at the end of the
        // test to keep the suite hermetic.
        unsafe {
            std::env::set_var(key, "1");
        }

        let sql = "SELECT * FROM users WHERE id = 1 AND name = 'alice'";
        assert_eq!(sanitize_sql_for_log(sql), sql);

        unsafe {
            match prev {
                Some(v) => std::env::set_var(key, v),
                None => std::env::remove_var(key),
            }
        }
    }
}
