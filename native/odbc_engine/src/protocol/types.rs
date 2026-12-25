use smallvec::SmallVec;

/// Row-major cell payload with inline storage for primitives (≤8 bytes) and
/// heap spill for longer text/binary values.
pub type CellBytes = SmallVec<[u8; 8]>;

/// Build a [`CellBytes`] from any byte slice (inline when ≤8 bytes).
#[inline]
pub fn cell_bytes_from_slice(bytes: &[u8]) -> CellBytes {
    let mut cell = CellBytes::new();
    cell.extend_from_slice(bytes);
    cell
}

#[repr(u16)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum OdbcType {
    // Stable v1.x discriminants (do NOT renumber).
    Varchar = 1,
    Integer = 2,
    BigInt = 3,
    Decimal = 4,
    Date = 5,
    Timestamp = 6,
    Binary = 7,
    // v3.0 additions (driver-specific or richer types).
    NVarchar = 8,
    TimestampWithTz = 9,
    DatetimeOffset = 10,
    Time = 11,
    SmallInt = 12,
    Boolean = 13,
    Float = 14,
    Double = 15,
    Json = 16,
    Uuid = 17,
    Money = 18,
    Interval = 19,
}

thread_local! {
    static NATIVE_TYPES: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

/// Cursor callbacks run synchronously on the connection's executing thread.
/// Restore the previous mode on every return (including unwinds).
#[must_use]
pub(crate) struct NumericScope(bool, std::marker::PhantomData<std::rc::Rc<()>>);
impl NumericScope {
    pub(crate) fn enter(enabled: bool) -> Self {
        Self(NATIVE_TYPES.replace(enabled), std::marker::PhantomData)
    }
}
impl Drop for NumericScope {
    fn drop(&mut self) {
        NATIVE_TYPES.set(self.0);
    }
}

pub(crate) fn float_cell(value: f64) -> CellBytes {
    let mut bytes = CellBytes::new();
    // FF is never a valid leading UTF-8 byte. Preserve the historical
    // untagged eight-byte form for callers outside the opt-in mode.
    if NATIVE_TYPES.get() {
        bytes.push(0xff);
    }
    bytes.extend_from_slice(&value.to_le_bytes());
    bytes
}

impl OdbcType {
    /// Decode from protocol binary format (enum discriminant).
    /// Unknown codes degrade to `Varchar` for forward compatibility.
    pub fn from_protocol_discriminant(code: u16) -> Self {
        match code {
            1 => Self::Varchar,
            2 => Self::Integer,
            3 => Self::BigInt,
            4 => Self::Decimal,
            5 => Self::Date,
            6 => Self::Timestamp,
            7 => Self::Binary,
            8 => Self::NVarchar,
            9 => Self::TimestampWithTz,
            10 => Self::DatetimeOffset,
            11 => Self::Time,
            12 => Self::SmallInt,
            13 => Self::Boolean,
            14 => Self::Float,
            15 => Self::Double,
            16 => Self::Json,
            17 => Self::Uuid,
            18 => Self::Money,
            19 => Self::Interval,
            _ => Self::Varchar,
        }
    }

    pub fn from_odbc_sql_type(sql_type: i16) -> Self {
        // Reference: msodbcsql / sqltypes.h SQL_* constants.
        match sql_type {
            1 => Self::Varchar,
            4 => Self::Integer,
            -5 => Self::BigInt,
            3 => Self::Decimal,
            9 | 91 => Self::Date,       // SQL_DATE / SQL_TYPE_DATE
            11 | 93 => Self::Timestamp, // SQL_TIMESTAMP / SQL_TYPE_TIMESTAMP
            -4..=-2 => Self::Binary,    // BINARY / VARBINARY / LONGVARBINARY
            -10..=-8 => Self::NVarchar, // WCHAR / WVARCHAR / WLONGVARCHAR
            5 => Self::SmallInt,
            -6 => Self::SmallInt,  // TINYINT degrades to SmallInt
            -7 => Self::Boolean,   // SQL_BIT
            7 => Self::Float,      // SQL_REAL
            6 | 8 => Self::Double, // SQL_FLOAT / SQL_DOUBLE
            10 | 92 => Self::Time, // SQL_TIME / SQL_TYPE_TIME
            2 => Self::Decimal,    // NUMERIC
            -11 => Self::Uuid,     // SQL_GUID
            _ => Self::Varchar,
        }
    }

    pub fn sql_type_code_from_data_type(data_type: &odbc_api::DataType) -> i16 {
        use odbc_api::DataType;

        if NATIVE_TYPES.get() {
            match data_type {
                DataType::Bit => return -7,
                DataType::Real => return 7,
                DataType::Float { .. } | DataType::Double => return 8,
                _ => {}
            }
        }
        match data_type {
            DataType::Integer | DataType::SmallInt | DataType::TinyInt | DataType::Bit => 4,
            DataType::BigInt => -5,
            DataType::Numeric { .. } | DataType::Decimal { .. } => 3,
            DataType::Date => 9,
            DataType::Timestamp { .. } => 11,
            DataType::Binary { .. }
            | DataType::Varbinary { .. }
            | DataType::LongVarbinary { .. } => -2,
            _ => 1,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_odbc_type_repr_values() {
        assert_eq!(OdbcType::Varchar as u16, 1);
        assert_eq!(OdbcType::Integer as u16, 2);
        assert_eq!(OdbcType::BigInt as u16, 3);
        assert_eq!(OdbcType::Decimal as u16, 4);
        assert_eq!(OdbcType::Date as u16, 5);
        assert_eq!(OdbcType::Timestamp as u16, 6);
        assert_eq!(OdbcType::Binary as u16, 7);
        assert_eq!(OdbcType::NVarchar as u16, 8);
        assert_eq!(OdbcType::TimestampWithTz as u16, 9);
        assert_eq!(OdbcType::DatetimeOffset as u16, 10);
        assert_eq!(OdbcType::Time as u16, 11);
        assert_eq!(OdbcType::SmallInt as u16, 12);
        assert_eq!(OdbcType::Boolean as u16, 13);
        assert_eq!(OdbcType::Float as u16, 14);
        assert_eq!(OdbcType::Double as u16, 15);
        assert_eq!(OdbcType::Json as u16, 16);
        assert_eq!(OdbcType::Uuid as u16, 17);
        assert_eq!(OdbcType::Money as u16, 18);
        assert_eq!(OdbcType::Interval as u16, 19);
    }

    #[test]
    fn test_from_protocol_discriminant_roundtrip_and_unknown() {
        for code in 1_u16..=19 {
            let t = OdbcType::from_protocol_discriminant(code);
            assert_eq!(t as u16, code, "discriminant {code} should map to itself");
        }
        assert_eq!(OdbcType::from_protocol_discriminant(0), OdbcType::Varchar);
        assert_eq!(OdbcType::from_protocol_discriminant(999), OdbcType::Varchar);
    }

    #[test]
    fn test_from_odbc_sql_type_varchar() {
        assert_eq!(OdbcType::from_odbc_sql_type(1), OdbcType::Varchar);
    }

    #[test]
    fn test_from_odbc_sql_type_integer() {
        assert_eq!(OdbcType::from_odbc_sql_type(4), OdbcType::Integer);
    }

    #[test]
    fn test_from_odbc_sql_type_bigint() {
        assert_eq!(OdbcType::from_odbc_sql_type(-5), OdbcType::BigInt);
    }

    #[test]
    fn test_from_odbc_sql_type_decimal() {
        assert_eq!(OdbcType::from_odbc_sql_type(3), OdbcType::Decimal);
    }

    #[test]
    fn test_from_odbc_sql_type_date() {
        assert_eq!(OdbcType::from_odbc_sql_type(9), OdbcType::Date);
    }

    #[test]
    fn test_from_odbc_sql_type_timestamp() {
        assert_eq!(OdbcType::from_odbc_sql_type(11), OdbcType::Timestamp);
    }

    #[test]
    fn test_from_odbc_sql_type_binary() {
        assert_eq!(OdbcType::from_odbc_sql_type(-2), OdbcType::Binary);
        assert_eq!(OdbcType::from_odbc_sql_type(-3), OdbcType::Binary);
        assert_eq!(OdbcType::from_odbc_sql_type(-4), OdbcType::Binary);
    }

    #[test]
    fn test_from_odbc_sql_type_type_date_and_timestamp() {
        assert_eq!(OdbcType::from_odbc_sql_type(91), OdbcType::Date);
        assert_eq!(OdbcType::from_odbc_sql_type(93), OdbcType::Timestamp);
    }

    #[test]
    fn test_from_odbc_sql_type_nvarchar_range() {
        assert_eq!(OdbcType::from_odbc_sql_type(-8), OdbcType::NVarchar);
        assert_eq!(OdbcType::from_odbc_sql_type(-9), OdbcType::NVarchar);
        assert_eq!(OdbcType::from_odbc_sql_type(-10), OdbcType::NVarchar);
    }

    #[test]
    fn test_from_odbc_sql_type_smallint_tinyint_bit() {
        assert_eq!(OdbcType::from_odbc_sql_type(5), OdbcType::SmallInt);
        assert_eq!(OdbcType::from_odbc_sql_type(-6), OdbcType::SmallInt);
        assert_eq!(OdbcType::from_odbc_sql_type(-7), OdbcType::Boolean);
    }

    #[test]
    fn test_from_odbc_sql_type_float_double_numeric_time_uuid() {
        assert_eq!(OdbcType::from_odbc_sql_type(7), OdbcType::Float);
        assert_eq!(OdbcType::from_odbc_sql_type(6), OdbcType::Double);
        assert_eq!(OdbcType::from_odbc_sql_type(8), OdbcType::Double);
        assert_eq!(OdbcType::from_odbc_sql_type(2), OdbcType::Decimal);
        assert_eq!(OdbcType::from_odbc_sql_type(10), OdbcType::Time);
        assert_eq!(OdbcType::from_odbc_sql_type(92), OdbcType::Time);
        assert_eq!(OdbcType::from_odbc_sql_type(-11), OdbcType::Uuid);
    }

    #[test]
    fn test_from_odbc_sql_type_unknown_defaults_to_varchar() {
        assert_eq!(OdbcType::from_odbc_sql_type(999), OdbcType::Varchar);
        assert_eq!(OdbcType::from_odbc_sql_type(-999), OdbcType::Varchar);
        assert_eq!(OdbcType::from_odbc_sql_type(0), OdbcType::Varchar);
    }

    #[test]
    fn test_sql_type_code_from_data_type_integer_variants() {
        use odbc_api::DataType;

        assert_eq!(
            OdbcType::sql_type_code_from_data_type(&DataType::Integer),
            4
        );
        assert_eq!(
            OdbcType::sql_type_code_from_data_type(&DataType::SmallInt),
            4
        );
        assert_eq!(
            OdbcType::sql_type_code_from_data_type(&DataType::TinyInt),
            4
        );
        assert_eq!(OdbcType::sql_type_code_from_data_type(&DataType::Bit), 4);
    }

    #[test]
    fn test_sql_type_code_from_data_type_bigint() {
        use odbc_api::DataType;

        assert_eq!(
            OdbcType::sql_type_code_from_data_type(&DataType::BigInt),
            -5
        );
    }

    #[test]
    fn test_sql_type_code_from_data_type_decimal_variants() {
        use odbc_api::DataType;

        assert_eq!(
            OdbcType::sql_type_code_from_data_type(&DataType::Numeric {
                precision: 10,
                scale: 2
            }),
            3
        );
        assert_eq!(
            OdbcType::sql_type_code_from_data_type(&DataType::Decimal {
                precision: 10,
                scale: 2
            }),
            3
        );
    }

    #[test]
    fn test_sql_type_code_from_data_type_date() {
        use odbc_api::DataType;

        assert_eq!(OdbcType::sql_type_code_from_data_type(&DataType::Date), 9);
    }

    #[test]
    fn test_sql_type_code_from_data_type_timestamp() {
        use odbc_api::DataType;

        assert_eq!(
            OdbcType::sql_type_code_from_data_type(&DataType::Timestamp { precision: 3 }),
            11
        );
    }

    #[test]
    fn test_sql_type_code_from_data_type_binary_variants() {
        use odbc_api::DataType;
        use std::num::NonZero;

        assert_eq!(
            OdbcType::sql_type_code_from_data_type(&DataType::Binary {
                length: NonZero::new(10)
            }),
            -2
        );
        assert_eq!(
            OdbcType::sql_type_code_from_data_type(&DataType::Varbinary {
                length: NonZero::new(100)
            }),
            -2
        );
        assert_eq!(
            OdbcType::sql_type_code_from_data_type(&DataType::LongVarbinary {
                length: NonZero::new(1000)
            }),
            -2
        );
    }

    #[test]
    fn test_sql_type_code_from_data_type_varchar_default() {
        use odbc_api::DataType;
        use std::num::NonZero;

        // Text types default to varchar (1)
        assert_eq!(
            OdbcType::sql_type_code_from_data_type(&DataType::Varchar {
                length: NonZero::new(100)
            }),
            1
        );
        assert_eq!(
            OdbcType::sql_type_code_from_data_type(&DataType::Char {
                length: NonZero::new(10)
            }),
            1
        );
    }

    #[test]
    fn should_restore_numeric_mode_after_nested_executions() {
        use odbc_api::DataType;
        let code = OdbcType::sql_type_code_from_data_type;
        {
            let _scope = NumericScope::enter(true);
            assert_eq!(code(&DataType::Double), 8);
            assert_eq!(code(&DataType::Bit), -7);
            assert_eq!(code(&DataType::Real), 7);
            assert_eq!(float_cell(-0.0)[0], 255);
            {
                let _nested = NumericScope::enter(false);
                assert_eq!(code(&DataType::Double), 1);
            }
            assert_eq!(code(&DataType::Double), 8);
        }
        assert_eq!(code(&DataType::Double), 1);
        assert_eq!(code(&DataType::Bit), 4);
    }

    #[test]
    fn test_sql_type_code_from_data_type_float_family_defaults_to_varchar_code() {
        use odbc_api::DataType;

        assert_eq!(OdbcType::sql_type_code_from_data_type(&DataType::Real), 1);
        assert_eq!(OdbcType::sql_type_code_from_data_type(&DataType::Double), 1);
        assert_eq!(
            OdbcType::sql_type_code_from_data_type(&DataType::Float { precision: 53 }),
            1
        );
    }

    #[test]
    fn test_sql_type_code_from_data_type_unknown_defaults_to_varchar_code() {
        use odbc_api::DataType;

        assert_eq!(
            OdbcType::sql_type_code_from_data_type(&DataType::Unknown),
            1
        );
    }

    #[test]
    fn test_odbc_type_roundtrip() {
        // Test that converting from SQL type code and back works
        let types_and_codes = [
            (OdbcType::Varchar, 1),
            (OdbcType::Integer, 4),
            (OdbcType::BigInt, -5),
            (OdbcType::Decimal, 3),
            (OdbcType::Date, 9),
            (OdbcType::Timestamp, 11),
            (OdbcType::Binary, -2),
        ];

        for (odbc_type, sql_code) in types_and_codes {
            let converted = OdbcType::from_odbc_sql_type(sql_code);
            assert_eq!(converted, odbc_type);
        }
    }
}
