//! Build v2 wire columns while the driver buffer is borrowed. Each column
//! owns a single byte vector, including null markers and length prefixes.
use super::*;
use crate::protocol::{columnar_encoder::ColumnarCompressionWorkspace, ColumnarEncoder};

pub(crate) struct WireColumns {
    columns: Vec<(ColumnMetadata, Vec<u8>)>,
    rows: usize,
}
impl WireColumns {
    pub(super) fn new(metadata: Vec<ColumnMetadata>) -> Self {
        Self {
            columns: metadata.into_iter().map(|m| (m, Vec::new())).collect(),
            rows: 0,
        }
    }
    pub(super) fn clear(&mut self) {
        self.rows = 0;
        let mut budget = crate::engine::streaming::MAX_RETAINED_BATCH_CAPACITY;
        for (_, bytes) in &mut self.columns {
            if bytes.capacity() > budget {
                *bytes = Vec::new();
            } else {
                budget -= bytes.capacity();
                bytes.clear();
            }
        }
    }
    pub(super) fn append(&mut self, batch: &ColumnarAnyBuffer) -> Result<()> {
        self.rows = self.rows.checked_add(batch.num_rows()).ok_or_else(limit)?;
        for (index, (metadata, bytes)) in self.columns.iter_mut().enumerate() {
            append_slice(bytes, metadata.odbc_type, batch.column(index))?;
        }
        Ok(())
    }
    pub(crate) fn encode(
        &mut self,
        out: &mut Vec<u8>,
        compress: bool,
        workspace: &mut ColumnarCompressionWorkspace,
    ) -> Result<()> {
        ColumnarEncoder::encode_raw_columns(out, self.rows, &mut self.columns, compress, workspace)
    }
}
fn limit() -> OdbcError {
    OdbcError::ResourceLimitReached("Column exceeds protocol limit".into())
}

fn variable(out: &mut Vec<u8>, write: impl FnOnce(&mut Vec<u8>)) -> Result<()> {
    let start = out.len();
    out.extend_from_slice(&[0; 5]);
    write(out);
    let size = u32::try_from(out.len() - start - 5).map_err(|_| limit())?;
    out[start + 1..start + 5].copy_from_slice(&size.to_le_bytes());
    Ok(())
}

fn append_slice(out: &mut Vec<u8>, kind: OdbcType, slice: AnySlice<'_>) -> Result<()> {
    let mismatch = || {
        OdbcError::InternalError(format!(
            "Columnar fetch: unexpected driver buffer for {kind:?}"
        ))
    };
    macro_rules! nullable {
        ($ty:ty,$value:ident,$body:expr) => {{
            let view = slice.as_nullable_slice::<$ty>().ok_or_else(mismatch)?;
            for cell in view.into_iter() {
                if let Some($value) = cell {
                    $body
                } else {
                    out.push(1);
                }
            }
        }};
    }
    match kind {
        OdbcType::Integer => nullable!(i32, v, {
            out.push(0);
            out.extend_from_slice(&v.to_le_bytes());
        }),
        OdbcType::BigInt => nullable!(i64, v, {
            out.push(0);
            out.extend_from_slice(&v.to_le_bytes());
        }),
        OdbcType::Float | OdbcType::Double => nullable!(
            f64,
            v,
            variable(out, |b| {
                b.push(0xff);
                b.extend_from_slice(&v.to_le_bytes());
            })?
        ),
        OdbcType::Boolean => nullable!(
            odbc_api::Bit,
            v,
            variable(out, |b| b.push(u8::from(v.as_bool())))?
        ),
        OdbcType::Date => nullable!(
            odbc_api::sys::Date,
            v,
            variable(out, |b| format_date_into(b, v))?
        ),
        OdbcType::Time => nullable!(
            odbc_api::sys::Time,
            v,
            variable(out, |b| format_time_into(b, v))?
        ),
        OdbcType::Timestamp => nullable!(
            odbc_api::sys::Timestamp,
            v,
            variable(out, |b| format_timestamp_into(b, v))?
        ),
        OdbcType::Binary => {
            for cell in slice.as_bin_view().ok_or_else(mismatch)?.iter() {
                if let Some(bytes) = cell {
                    variable(out, |b| b.extend_from_slice(bytes))?;
                } else {
                    out.push(1);
                }
            }
        }
        _ => {
            for cell in slice.as_w_text_view().ok_or_else(mismatch)?.iter() {
                if let Some(wide) = cell {
                    variable(out, |b| append_utf8(b, wide.as_slice()))?;
                } else {
                    out.push(1);
                }
            }
        }
    }
    Ok(())
}
fn append_utf8(out: &mut Vec<u8>, wide: &[u16]) {
    // OR keeps every high bit and lets LLVM check multiple units per step.
    let ascii = wide.iter().fold(0u16, |mask, unit| mask | unit) < 128;
    if ascii {
        out.extend(wide.iter().map(|&u| u as u8));
        return;
    }
    let mut buf = [0; 4];
    for decoded in char::decode_utf16(wide.iter().copied()) {
        let c = decoded.unwrap_or(char::REPLACEMENT_CHARACTER);
        if c.is_ascii() {
            out.push(c as u8);
        } else {
            // Fixed-size copies avoid a variable-size memcpy per character.
            match c.encode_utf8(&mut buf).as_bytes() {
                [a, b] => out.extend_from_slice(&[*a, *b]),
                [a, b, c] => out.extend_from_slice(&[*a, *b, *c]),
                bytes => out.extend_from_slice(bytes),
            }
        }
    }
}

pub(crate) fn fetch_encoded<C: Cursor>(
    cursor: C,
    metadata: Vec<ColumnMetadata>,
    types: &[OdbcType],
    descs: Vec<BufferDesc>,
    size: usize,
    compress: bool,
) -> Result<(C, Vec<u8>)> {
    debug_assert_eq!(metadata.len(), types.len());
    let buffer = ColumnarAnyBuffer::try_from_descs(size.max(1), descs).map_err(|e| {
        OdbcError::InternalError(format!("ColumnarAnyBuffer allocation failed: {e}"))
    })?;
    let mut cursor = cursor.bind_buffer(buffer).map_err(OdbcError::from)?;
    let mut columns = WireColumns::new(metadata);
    while let Some(batch) = cursor
        .fetch_with_truncation_check(true)
        .map_err(OdbcError::from)?
    {
        columns.append(batch)?;
    }
    let cursor = unbind_block_cursor(cursor)?;
    let mut output = Vec::new();
    columns.encode(
        &mut output,
        compress,
        &mut ColumnarCompressionWorkspace::new(),
    )?;
    Ok((cursor, output))
}

#[cfg(test)]
mod tests {
    use super::*;
    fn metadata() -> ColumnMetadata {
        ColumnMetadata {
            name: "cidade".into(),
            odbc_type: OdbcType::Varchar,
        }
    }

    #[test]
    fn packed_columns_preserve_variable_widths_and_null_markers() {
        use odbc_api::buffers::{AnyBuffer, BinColumn, ColumnBuffer, WCharColumn};
        use odbc_api::sys::{Date, Time};
        fn encode(kind: OdbcType, slice: AnySlice<'_>) -> Vec<u8> {
            let mut out = Vec::new();
            append_slice(&mut out, kind, slice).unwrap();
            out
        }
        let AnyBuffer::NullableI64(mut ids) =
            AnyBuffer::from_desc(2, BufferDesc::I64 { nullable: true })
        else {
            unreachable!()
        };
        ids.writer_n(2).write([Some(-2), None].into_iter());
        assert_eq!(
            encode(OdbcType::BigInt, AnySlice::NullableI64(ids.iter(2))),
            [&[0][..], &(-2i64).to_le_bytes(), &[1]].concat()
        );
        let AnyBuffer::NullableDate(mut dates) =
            AnyBuffer::from_desc(2, BufferDesc::Date { nullable: true })
        else {
            unreachable!()
        };
        dates.writer_n(2).write(
            [
                None,
                Some(Date {
                    year: 2024,
                    month: 2,
                    day: 29,
                }),
            ]
            .into_iter(),
        );
        assert_eq!(
            encode(OdbcType::Date, AnySlice::NullableDate(dates.iter(2))),
            [&[1, 0, 10, 0, 0, 0][..], b"2024-02-29"].concat()
        );
        let AnyBuffer::NullableTime(mut times) =
            AnyBuffer::from_desc(2, BufferDesc::Time { nullable: true })
        else {
            unreachable!()
        };
        times.writer_n(2).write(
            [
                None,
                Some(Time {
                    hour: 3,
                    minute: 4,
                    second: 5,
                }),
            ]
            .into_iter(),
        );
        assert_eq!(
            encode(OdbcType::Time, AnySlice::NullableTime(times.iter(2))),
            [&[1, 0, 8, 0, 0, 0][..], b"03:04:05"].concat()
        );
        let mut binary = BinColumn::new(3, 2);
        binary.set_value(0, Some(&[0, 255]));
        binary.set_value(1, Some(&[]));
        binary.set_value(2, None);
        assert_eq!(
            encode(OdbcType::Binary, AnySlice::Binary(binary.view(3))),
            [0, 2, 0, 0, 0, 0, 255, 0, 0, 0, 0, 0, 1]
        );
        let mut text = WCharColumn::new(2, 2);
        text.set_value(0, None);
        text.set_value(1, Some(&[]));
        assert_eq!(
            encode(OdbcType::NVarchar, AnySlice::WText(text.view(2))),
            [1, 0, 0, 0, 0, 0]
        );
    }

    #[test]
    fn incompatible_driver_buffers_do_not_write_partial_columns() {
        for kind in [
            OdbcType::Integer,
            OdbcType::BigInt,
            OdbcType::NVarchar,
            OdbcType::Binary,
        ] {
            let mut acc = super::super::ColumnAccumulator::new(kind);
            let err = acc.append_from_slice(AnySlice::I8(&[1]), 3).unwrap_err();
            assert!(err.to_string().contains("column 3"));
            let mut out = vec![42];
            let err = append_slice(&mut out, kind, AnySlice::I8(&[1])).unwrap_err();
            assert!(err.to_string().contains(&format!("{kind:?}")));
            assert_eq!(out, [42]);
        }
    }

    #[test]
    fn should_append_lossy_utf8_for_all_code_units_and_surrogate_boundaries() {
        let mut wide = vec![0xd800, 0xdc00, 0xdbff, 0xdfff, 0xdbff, 0xd800, 0x41, 0xdc00];
        for unit in 0..=u16::MAX {
            wide.extend([unit, 65]);
        }
        for input in [
            wide.as_slice(),
            &wide[..8],
            &[127; 63],
            &[65; 64],
            &[0; 65],
            &[],
        ] {
            let mut actual = vec![42];
            append_utf8(&mut actual, input);
            assert_eq!(actual[0], 42);
            assert_eq!(&actual[1..], String::from_utf16_lossy(input).as_bytes());
        }
    }

    #[test]
    fn should_bound_total_retained_column_capacity_between_batches() {
        let limit = crate::engine::streaming::MAX_RETAINED_BATCH_CAPACITY;
        let mut packed = WireColumns::new(vec![metadata(), metadata()]);
        packed.columns[0].1.reserve(limit);
        packed.columns[1].1.push(1);
        packed.clear();
        assert!(
            packed
                .columns
                .iter()
                .map(|(_, v)| v.capacity())
                .sum::<usize>()
                <= limit
        );
        assert!(packed.columns.iter().all(|(_, v)| v.is_empty()));
    }

    #[test]
    fn should_match_legacy_bytes_across_reuse_compression_and_nulls() {
        let mut packed = WireColumns::new(vec![metadata()]);
        let mut scratch = ColumnarCompressionWorkspace::new();
        for n in [512, 3, 0] {
            packed.clear();
            let mut legacy = RowBufferV2::new();
            let mut cells = Vec::new();
            for i in 0..n {
                let out = &mut packed.columns[0].1;
                if i % 7 == 0 {
                    out.push(1);
                    cells.push(None);
                } else {
                    let utf16 = match i % 4 {
                        0 => vec![0xd800],
                        1 => vec![],
                        2 => vec![65; 180],
                        _ => "ação 🙂".encode_utf16().collect(),
                    };
                    variable(out, |v| append_utf8(v, &utf16)).unwrap();
                    cells.push(Some(String::from_utf16_lossy(&utf16).into_bytes()));
                }
            }
            packed.rows = n;
            legacy.add_column(metadata(), ColumnData::Varchar(cells));
            legacy.set_row_count(n);
            for compress in [true, false] {
                let mut result = vec![7; 5];
                packed.encode(&mut result, compress, &mut scratch).unwrap();
                assert_eq!(&result[..5], &[7; 5]);
                assert_eq!(
                    &result[5..],
                    ColumnarEncoder::encode(&legacy, compress).unwrap()
                );
            }
        }
    }
}
