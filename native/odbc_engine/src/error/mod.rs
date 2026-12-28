use odbc_api::handles::Record as OdbcRecord;
use thiserror::Error;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ErrorCategory {
    Transient,
    Fatal,
    Validation,
    ConnectionLost,
}

#[derive(Error, Debug, Clone)]
pub enum OdbcError {
    #[error("ODBC error: {0}")]
    OdbcApi(String),

    #[error("Invalid handle ID: {0}")]
    InvalidHandle(u32),

    #[error("Connection string is empty")]
    EmptyConnectionString,

    #[error("Environment not initialized")]
    EnvironmentNotInitialized,

    #[error("Structured error: {message}")]
    Structured {
        sqlstate: [u8; 5],
        native_code: i32,
        message: String,
    },

    #[error("Pool error: {0}")]
    PoolError(String),

    #[error("Internal error: {0}")]
    InternalError(String),

    #[error("Validation error: {0}")]
    ValidationError(String),

    #[error("Unsupported feature: {0}")]
    UnsupportedFeature(String),

    /// Returned by SQLMoreResults when no further result sets exist.
    /// This is informational, not a failure.
    #[error("No more result sets available")]
    NoMoreResults,

    /// Wire-format payload is malformed (truncated, length mismatch, invalid tag, etc).
    /// Always indicates a protocol bug in the caller.
    #[error("Malformed payload: {0}")]
    MalformedPayload(String),

    /// Rollback failed during cleanup. Carries the failure context so callers
    /// can decide whether to retry or destroy the connection.
    #[error("Rollback failed: {0}")]
    RollbackFailed(String),

    /// Resource limit reached (too many handles, payload too large, queue full, etc).
    #[error("Resource limit reached: {0}")]
    ResourceLimitReached(String),

    /// Operation cancelled by the caller (cooperative cancellation).
    #[error("Operation cancelled")]
    Cancelled,

    /// Worker thread crashed or disconnected without sending end-of-stream.
    #[error("Worker thread crashed: {0}")]
    WorkerCrashed(String),

    /// A bulk insert split into chunks failed mid-way. The error carries the
    /// number of rows that were committed before the failure and the index of
    /// the failed chunk so the caller can decide whether to retry or compensate.
    #[error(
        "Bulk insert partial failure: {failed_chunks} chunk(s) failed; \
         {rows_inserted_before_failure} rows inserted before failure: {detail}"
    )]
    BulkPartialFailure {
        rows_inserted_before_failure: usize,
        failed_chunks: usize,
        detail: String,
    },
}

impl From<odbc_api::Error> for OdbcError {
    fn from(err: odbc_api::Error) -> Self {
        if let Some(structured) = try_extract_structured(&err) {
            return structured;
        }
        OdbcError::OdbcApi(err.to_string())
    }
}

fn try_extract_structured(err: &odbc_api::Error) -> Option<OdbcError> {
    use odbc_api::Error as OdbcErr;
    let record = match err {
        OdbcErr::Diagnostics { record, .. } => record,
        OdbcErr::UnsupportedOdbcApiVersion(record) => record,
        OdbcErr::InvalidRowArraySize { record, .. } => record,
        OdbcErr::UnableToRepresentNull(record) => record,
        OdbcErr::OracleOdbcDriverDoesNotSupport64Bit(record) => record,
        _ => return None,
    };
    Some(structured_from_odbc_record(record))
}

fn structured_from_odbc_record(record: &OdbcRecord) -> OdbcError {
    let sqlstate = record.state.0;
    let native_code = record.native_error;
    let message = record.to_string();
    OdbcError::Structured {
        sqlstate,
        native_code,
        message,
    }
}

impl OdbcError {
    pub fn sqlstate(&self) -> [u8; 5] {
        match self {
            OdbcError::Structured { sqlstate, .. } => *sqlstate,
            _ => [0u8; 5],
        }
    }

    pub fn native_code(&self) -> i32 {
        match self {
            OdbcError::Structured { native_code, .. } => *native_code,
            _ => 0,
        }
    }

    pub fn message(&self) -> String {
        match self {
            OdbcError::Structured { message, .. } => message.clone(),
            _ => self.to_string(),
        }
    }

    pub fn to_structured(&self) -> StructuredError {
        StructuredError {
            sqlstate: self.sqlstate(),
            native_code: self.native_code(),
            message: self.message(),
        }
    }

    pub fn is_retryable(&self) -> bool {
        match self {
            OdbcError::Structured { sqlstate, .. } => {
                sqlstate.starts_with(b"08") || matches!(sqlstate, b"HYT00" | b"HYT01")
            }
            OdbcError::PoolError(_) => true,
            _ => false,
        }
    }

    pub fn is_connection_error(&self) -> bool {
        match self {
            OdbcError::EmptyConnectionString | OdbcError::EnvironmentNotInitialized => true,
            OdbcError::Structured { sqlstate, .. } => sqlstate[0] == b'0' && sqlstate[1] == b'8',
            _ => false,
        }
    }

    pub fn error_category(&self) -> ErrorCategory {
        if matches!(self, OdbcError::ValidationError(_)) {
            return ErrorCategory::Validation;
        }
        if matches!(self, OdbcError::UnsupportedFeature(_)) {
            return ErrorCategory::Fatal;
        }
        if self.is_connection_error() {
            return ErrorCategory::ConnectionLost;
        }
        if self.is_retryable() {
            return ErrorCategory::Transient;
        }
        ErrorCategory::Fatal
    }
}

#[derive(Debug, Clone)]
pub struct StructuredError {
    pub sqlstate: [u8; 5],
    pub native_code: i32,
    pub message: String,
}

impl StructuredError {
    pub fn serialize(&self) -> Vec<u8> {
        let mut buffer = Vec::new();
        buffer.extend_from_slice(&self.sqlstate);
        buffer.extend_from_slice(&self.native_code.to_le_bytes());
        let msg_bytes = self.message.as_bytes();
        buffer.extend_from_slice(&(msg_bytes.len() as u32).to_le_bytes());
        buffer.extend_from_slice(msg_bytes);
        buffer
    }

    pub fn deserialize(data: &[u8]) -> Option<Self> {
        if data.len() < 13 {
            return None;
        }

        let mut sqlstate = [0u8; 5];
        sqlstate.copy_from_slice(&data[0..5]);

        let native_code = i32::from_le_bytes([data[5], data[6], data[7], data[8]]);

        let msg_len = u32::from_le_bytes([data[9], data[10], data[11], data[12]]) as usize;

        if data.len() < 13 + msg_len {
            return None;
        }

        let message = String::from_utf8(data[13..13 + msg_len].to_vec()).ok()?;

        Some(Self {
            sqlstate,
            native_code,
            message,
        })
    }
}

/// Stable diagnostic for mutex / `RwLock` poison in engine runtime paths.
pub(crate) const LOCK_POISONED: &str = "Lock poisoned";

/// [`OdbcError::InternalError`] used when a runtime mutex is poisoned.
pub(crate) fn internal_lock_error() -> OdbcError {
    OdbcError::InternalError(LOCK_POISONED.to_string())
}

/// Acquire a mutex guard or return [`internal_lock_error`].
pub(crate) fn lock_mutex<'a, T>(
    mutex: &'a std::sync::Mutex<T>,
) -> Result<std::sync::MutexGuard<'a, T>> {
    mutex.lock().map_err(|_| internal_lock_error())
}

pub type Result<T> = std::result::Result<T, OdbcError>;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_odbc_error_variants() {
        let err1 = OdbcError::EmptyConnectionString;
        assert_eq!(err1.to_string(), "Connection string is empty");

        let err2 = OdbcError::InvalidHandle(42);
        assert_eq!(err2.to_string(), "Invalid handle ID: 42");

        let err3 = OdbcError::EnvironmentNotInitialized;
        assert_eq!(err3.to_string(), "Environment not initialized");

        let err4 = OdbcError::ValidationError("Test validation".to_string());
        assert_eq!(err4.to_string(), "Validation error: Test validation");

        let err5 = OdbcError::OdbcApi("Driver error".to_string());
        assert!(err5.to_string().contains("Driver error"));

        let err6 = OdbcError::PoolError("Pool exhausted".to_string());
        assert!(err6.to_string().contains("Pool exhausted"));

        let err7 = OdbcError::InternalError("Lock poisoned".to_string());
        assert!(err7.to_string().contains("Lock poisoned"));

        let err8 = OdbcError::UnsupportedFeature("Feature X".to_string());
        assert!(err8.to_string().contains("Feature X"));
    }

    #[test]
    fn test_structured_error_properties() {
        let err = OdbcError::Structured {
            sqlstate: [b'2', b'3', b'0', b'0', b'0'],
            native_code: 42,
            message: "Test error".to_string(),
        };

        assert_eq!(err.sqlstate(), [b'2', b'3', b'0', b'0', b'0']);
        assert_eq!(err.native_code(), 42);
        assert_eq!(err.message(), "Test error");
    }

    #[test]
    fn test_non_structured_error_defaults() {
        let err = OdbcError::EmptyConnectionString;
        assert_eq!(err.sqlstate(), [0u8; 5]);
        assert_eq!(err.native_code(), 0);
    }

    #[test]
    fn test_non_structured_error_message_returns_display() {
        let err = OdbcError::ValidationError("Bad input".to_string());
        assert_eq!(err.message(), "Validation error: Bad input");
    }

    #[test]
    fn test_error_category_unsupported_feature_is_fatal() {
        let err = OdbcError::UnsupportedFeature("Savepoints".to_string());
        assert_eq!(err.error_category(), ErrorCategory::Fatal);
    }

    #[test]
    fn test_error_category_variants() {
        let _ = ErrorCategory::Transient;
        let _ = ErrorCategory::Fatal;
        let _ = ErrorCategory::Validation;
        let _ = ErrorCategory::ConnectionLost;
    }

    #[test]
    fn test_to_structured() {
        let err = OdbcError::ValidationError("Invalid input".to_string());
        let structured = err.to_structured();

        assert_eq!(structured.sqlstate, [0u8; 5]);
        assert_eq!(structured.native_code, 0);
        assert!(structured.message.contains("Invalid input"));
    }

    #[test]
    fn test_structured_error_serialize() {
        let error = StructuredError {
            sqlstate: [b'2', b'3', b'0', b'0', b'0'],
            native_code: 42,
            message: "Test error".to_string(),
        };

        let serialized = error.serialize();

        assert_eq!(&serialized[0..5], b"23000");
        assert_eq!(
            i32::from_le_bytes([serialized[5], serialized[6], serialized[7], serialized[8]]),
            42
        );
        let msg_len = u32::from_le_bytes([
            serialized[9],
            serialized[10],
            serialized[11],
            serialized[12],
        ]) as usize;
        assert_eq!(msg_len, "Test error".len());
        assert_eq!(&serialized[13..], b"Test error");
    }

    #[test]
    fn test_structured_error_deserialize() {
        let error = StructuredError {
            sqlstate: [b'2', b'3', b'0', b'0', b'0'],
            native_code: 42,
            message: "Test error".to_string(),
        };

        let serialized = error.serialize();
        let deserialized = StructuredError::deserialize(&serialized).expect("Should deserialize");

        assert_eq!(deserialized.sqlstate, error.sqlstate);
        assert_eq!(deserialized.native_code, error.native_code);
        assert_eq!(deserialized.message, error.message);
    }

    #[test]
    fn test_structured_error_deserialize_invalid_data() {
        let data = vec![1, 2, 3];
        assert!(StructuredError::deserialize(&data).is_none());

        let mut data = vec![0u8; 13];
        data[9..13].copy_from_slice(&10u32.to_le_bytes());
        assert!(StructuredError::deserialize(&data).is_none());
    }

    #[test]
    fn test_structured_error_roundtrip() {
        let original = StructuredError {
            sqlstate: [b'4', b'2', b'S', b'0', b'2'],
            native_code: -123,
            message: "Connection failed: timeout".to_string(),
        };

        let serialized = original.serialize();
        let deserialized = StructuredError::deserialize(&serialized).expect("Should deserialize");

        assert_eq!(deserialized.sqlstate, original.sqlstate);
        assert_eq!(deserialized.native_code, original.native_code);
        assert_eq!(deserialized.message, original.message);
    }

    #[test]
    fn test_structured_error_empty_message() {
        let error = StructuredError {
            sqlstate: [0u8; 5],
            native_code: 0,
            message: String::new(),
        };

        let serialized = error.serialize();
        let deserialized = StructuredError::deserialize(&serialized).expect("Should deserialize");

        assert_eq!(deserialized.message, "");
    }

    #[test]
    fn test_structured_error_unicode_message() {
        let error = StructuredError {
            sqlstate: [b'2', b'3', b'0', b'0', b'0'],
            native_code: 42,
            message: "Unicode error message: €$¥".to_string(),
        };

        let serialized = error.serialize();
        let deserialized = StructuredError::deserialize(&serialized).expect("Should deserialize");

        assert_eq!(deserialized.message, error.message);
    }

    #[test]
    fn should_classify_timeout_only_by_state() {
        assert!(!OdbcError::InternalError("not a timeout".into()).is_retryable());
        for sqlstate in [*b"HYT00", *b"HYT01"] {
            assert!(OdbcError::Structured {
                sqlstate,
                native_code: 0,
                message: "driver".into()
            }
            .is_retryable());
        }
    }

    #[test]
    fn test_is_retryable() {
        let conn_error = OdbcError::Structured {
            sqlstate: [b'0', b'8', b'0', b'0', b'1'],
            native_code: 0,
            message: "Connection timeout".to_string(),
        };
        assert!(
            conn_error.is_retryable(),
            "Connection errors should be retryable"
        );

        let pool_error = OdbcError::PoolError("Pool exhausted".to_string());
        assert!(pool_error.is_retryable(), "Pool errors should be retryable");

        let timeout_error = OdbcError::Structured {
            sqlstate: *b"HYT00",
            native_code: 0,
            message: "Query timeout".into(),
        };
        assert!(
            timeout_error.is_retryable(),
            "Timeout errors should be retryable"
        );

        let timeout_error2 = OdbcError::Structured {
            sqlstate: *b"HYT01",
            native_code: 0,
            message: "Operation Timeout".into(),
        };
        assert!(
            timeout_error2.is_retryable(),
            "Timeout errors should be retryable"
        );

        let validation_error = OdbcError::ValidationError("Invalid input".to_string());
        assert!(
            !validation_error.is_retryable(),
            "Validation errors should not be retryable"
        );

        let fatal_error = OdbcError::Structured {
            sqlstate: [b'2', b'3', b'0', b'0', b'0'],
            native_code: 0,
            message: "Constraint violation".to_string(),
        };
        assert!(
            !fatal_error.is_retryable(),
            "Constraint violations should not be retryable"
        );
    }

    #[test]
    fn test_is_connection_error() {
        let empty_conn = OdbcError::EmptyConnectionString;
        assert!(
            empty_conn.is_connection_error(),
            "EmptyConnectionString should be connection error"
        );

        let env_not_init = OdbcError::EnvironmentNotInitialized;
        assert!(
            env_not_init.is_connection_error(),
            "EnvironmentNotInitialized should be connection error"
        );

        let conn_sqlstate = OdbcError::Structured {
            sqlstate: [b'0', b'8', b'0', b'0', b'1'],
            native_code: 0,
            message: "Connection failed".to_string(),
        };
        assert!(
            conn_sqlstate.is_connection_error(),
            "SQLSTATE '08xxx' should be connection error"
        );

        let validation_error = OdbcError::ValidationError("Invalid input".to_string());
        assert!(
            !validation_error.is_connection_error(),
            "Validation errors should not be connection errors"
        );

        let query_error = OdbcError::Structured {
            sqlstate: [b'4', b'2', b'S', b'0', b'2'],
            native_code: 0,
            message: "Table not found".to_string(),
        };
        assert!(
            !query_error.is_connection_error(),
            "Query errors should not be connection errors"
        );
    }

    #[test]
    fn test_error_category() {
        let validation_error = OdbcError::ValidationError("Invalid input".to_string());
        assert_eq!(
            validation_error.error_category(),
            ErrorCategory::Validation,
            "ValidationError should map to Validation category"
        );

        let conn_error = OdbcError::EmptyConnectionString;
        assert_eq!(
            conn_error.error_category(),
            ErrorCategory::ConnectionLost,
            "Connection errors should map to ConnectionLost category"
        );

        let conn_sqlstate = OdbcError::Structured {
            sqlstate: [b'0', b'8', b'0', b'0', b'1'],
            native_code: 0,
            message: "Connection failed".to_string(),
        };
        assert_eq!(
            conn_sqlstate.error_category(),
            ErrorCategory::ConnectionLost,
            "SQLSTATE '08xxx' should map to ConnectionLost category"
        );

        let pool_error = OdbcError::PoolError("Pool exhausted".to_string());
        assert_eq!(
            pool_error.error_category(),
            ErrorCategory::Transient,
            "Pool errors should map to Transient category"
        );

        let timeout_error = OdbcError::Structured {
            sqlstate: *b"HYT00",
            native_code: 0,
            message: "Query timeout".into(),
        };
        assert_eq!(
            timeout_error.error_category(),
            ErrorCategory::Transient,
            "Timeout errors should map to Transient category"
        );

        let fatal_error = OdbcError::Structured {
            sqlstate: [b'2', b'3', b'0', b'0', b'0'],
            native_code: 0,
            message: "Constraint violation".to_string(),
        };
        assert_eq!(
            fatal_error.error_category(),
            ErrorCategory::Fatal,
            "Non-retryable, non-connection errors should map to Fatal category"
        );

        let invalid_handle = OdbcError::InvalidHandle(999);
        assert_eq!(
            invalid_handle.error_category(),
            ErrorCategory::Fatal,
            "InvalidHandle should map to Fatal category"
        );
    }

    #[test]
    fn should_format_protocol_and_worker_error_variants() {
        assert_eq!(
            OdbcError::NoMoreResults.to_string(),
            "No more result sets available"
        );
        assert!(OdbcError::MalformedPayload("bad".into())
            .to_string()
            .contains("Malformed payload"));
        assert!(OdbcError::RollbackFailed("x".into())
            .to_string()
            .contains("Rollback failed"));
        assert!(OdbcError::ResourceLimitReached("cap".into())
            .to_string()
            .contains("Resource limit"));
        assert_eq!(OdbcError::Cancelled.to_string(), "Operation cancelled");
        assert!(OdbcError::WorkerCrashed("panic".into())
            .to_string()
            .contains("Worker thread crashed"));
        let bulk = OdbcError::BulkPartialFailure {
            rows_inserted_before_failure: 10,
            failed_chunks: 2,
            detail: "timeout".into(),
        };
        let msg = bulk.to_string();
        assert!(msg.contains("10"));
        assert!(msg.contains("2"));
        assert!(msg.contains("timeout"));
    }

    #[test]
    fn should_classify_malformed_payload_as_fatal() {
        assert_eq!(
            OdbcError::MalformedPayload("x".into()).error_category(),
            ErrorCategory::Fatal
        );
        assert!(!OdbcError::Cancelled.is_retryable());
        assert!(!OdbcError::Cancelled.is_connection_error());
    }

    #[test]
    fn should_reject_structured_deserialize_when_message_not_utf8() {
        let mut data = vec![0u8; 13];
        data[9..13].copy_from_slice(&3u32.to_le_bytes());
        data.extend_from_slice(&[0xFF, 0xFE, 0x80]);
        assert!(StructuredError::deserialize(&data).is_none());
    }
}
