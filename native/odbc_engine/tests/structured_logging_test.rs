//! Separate test binary because the log facade installs one process-wide sink.
use log::{Level, LevelFilter, Log, Metadata, Record};
use odbc_engine::observability::StructuredLogger;
use std::{collections::HashMap, sync::Mutex};

struct Capture(Mutex<Vec<String>>);
impl Log for Capture {
    fn enabled(&self, _: &Metadata<'_>) -> bool {
        true
    }
    fn log(&self, record: &Record<'_>) {
        self.0.lock().unwrap().push(record.args().to_string());
    }
    fn flush(&self) {}
}

#[test]
fn enabled_logger_keeps_context_without_exposing_literals_or_passwords() {
    static CAPTURE: Capture = Capture(Mutex::new(Vec::new()));
    std::env::remove_var(odbc_engine::observability::ENV_LOG_RAW_SQL);
    log::set_logger(&CAPTURE).unwrap();
    log::set_max_level(LevelFilter::Info);
    let logger = StructuredLogger::default();
    let fields = HashMap::from([("request".into(), "sample".into())]);
    logger.log_query(
        Level::Info,
        "SELECT 'secret' FROM ação WHERE id = 2468",
        &fields,
    );
    logger.log_connection(Level::Info, "Server=local;PWD={secret;hidden}", "open");
    logger.log_error("timeout", &fields);
    logger.log_metric("latency", 42.5, "ms");
    logger.log_query(Level::Debug, "filtered", &fields);
    let logs = CAPTURE.0.lock().unwrap();
    assert_eq!(logs.len(), 4);
    assert_eq!(
        logs[0],
        "Query: SELECT ? FROM ação WHERE id = ?, request=sample"
    );
    assert!(logs[1].contains("Connection open: Server=local"));
    assert!(!logs[1].contains("secret") && !logs[1].contains("hidden"));
    assert_eq!(logs[2], "Error: timeout, request=sample");
    assert_eq!(logs[3], "Metric: latency=42.5ms");
}
