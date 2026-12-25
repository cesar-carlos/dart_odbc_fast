use super::ExecutionEngine;
use crate::engine::cell_reader::CellReader;
use crate::engine::query::ResultEncoding;
use crate::engine::sqlserver_json::coalesce_for_json_rows;
use crate::error::{OdbcError, Result};
use crate::plugins::DriverPlugin;
use crate::protocol::{
    row_buffer_to_columnar, ColumnarEncoder, OdbcType, RowBuffer, RowBufferEncoder,
};
use odbc_api::{Cursor, ResultSetMetadata};
use std::io::Write;

/// Resolve the effective ODBC block-fetch batch size: per-query override when
/// provided, otherwise the process-wide default from `configured_batch_size`.
pub(crate) fn resolve_batch_size(fetch_size: Option<u32>) -> usize {
    fetch_size
        .map(|n| n.max(1) as usize)
        .unwrap_or_else(crate::engine::fetch::configured_fetch_batch_size)
}

/// Wire `fetch_size` of `0` keeps the process default (`ODBC_FAST_BLOCK_FETCH_BATCH`
/// or 256). Any positive value is a per-call override.
pub(crate) fn fetch_size_from_wire(fetch_size: u32) -> Option<u32> {
    if fetch_size == 0 {
        None
    } else {
        Some(fetch_size)
    }
}

/// Owned result vectors can reserve the final size and encode directly.
/// Borrowed writers retain capped FFI and spill behavior.
pub(crate) trait ResultSink: Write {
    fn rows(&mut self, rows: &RowBuffer) -> Result<()>;
    fn encoded(&mut self, data: Vec<u8>) -> Result<()> {
        self.write_all(&data)
            .map_err(|err| OdbcError::InternalError(format!("result write failed: {err}")))
    }
}
impl ResultSink for Vec<u8> {
    fn rows(&mut self, rows: &RowBuffer) -> Result<()> {
        RowBufferEncoder::encode_result_into(rows, self)
    }
    fn encoded(&mut self, data: Vec<u8>) -> Result<()> {
        if self.is_empty() {
            *self = data;
        } else {
            self.extend_from_slice(&data);
        }
        Ok(())
    }
}
impl<W: Write> ResultSink for &mut W {
    fn rows(&mut self, rows: &RowBuffer) -> Result<()> {
        RowBufferEncoder::encode_to_writer_result(rows, self)
    }
}

/// Shared cursor drain + encode used by [`CachedConnection`] and
/// [`ExecutionEngine`]. When `plugin` is `None`, column types are mapped via
/// [`OdbcType::from_odbc_sql_type`] (no driver-plugin overrides).
pub(crate) fn encode_optional_cursor_with_encoding<C>(
    cursor: Option<C>,
    encoding: ResultEncoding,
    plugin: Option<&dyn DriverPlugin>,
    fetch_size: Option<u32>,
) -> Result<Vec<u8>>
where
    C: Cursor + ResultSetMetadata,
{
    let mut output = Vec::new();
    encode_optional_cursor_with_encoding_into(cursor, encoding, plugin, fetch_size, &mut output)?;
    Ok(output)
}

/// Same as [`encode_optional_cursor_with_encoding`] writing into `writer`.
pub(crate) fn encode_optional_cursor_with_encoding_into<C, W>(
    cursor: Option<C>,
    encoding: ResultEncoding,
    plugin: Option<&dyn DriverPlugin>,
    fetch_size: Option<u32>,
    writer: &mut W,
) -> Result<()>
where
    C: Cursor + ResultSetMetadata,
    W: ResultSink,
{
    let use_columnar = encoding.use_columnar();
    let use_compression = encoding.use_compression();
    let batch_size = resolve_batch_size(fetch_size);

    let mut row_buffer = RowBuffer::new();

    let Some(mut cursor) = cursor else {
        return encode_query_result_payload_into(row_buffer, use_columnar, use_compression, writer);
    };

    #[cfg(feature = "block-cursor-fetch")]
    let (column_types, buffer_descs) = crate::engine::core::block_fetch::describe_and_plan_columns(
        &mut cursor,
        &mut row_buffer,
        plugin,
    )?;

    #[cfg(not(feature = "block-cursor-fetch"))]
    let (column_types, buffer_descs) = (
        describe_columns_for_encode(&mut cursor, &mut row_buffer, plugin)?,
        None,
    );

    #[cfg(feature = "block-cursor-fetch")]
    {
        if use_columnar && !crate::engine::sqlserver_json::is_for_json_result(&row_buffer) {
            if let Some(descs) = buffer_descs {
                let column_metas: Vec<crate::protocol::columnar::ColumnMetadata> =
                    std::mem::take(&mut row_buffer.columns)
                        .into_iter()
                        .map(|c| crate::protocol::columnar::ColumnMetadata {
                            name: c.name,
                            odbc_type: c.odbc_type,
                        })
                        .collect();
                let (_cursor, encoded) = crate::engine::core::columnar_fetch::fetch_encoded(
                    cursor,
                    column_metas,
                    &column_types,
                    descs,
                    batch_size,
                    use_compression,
                )?;
                writer.encoded(encoded)?;
                return Ok(());
            }
        }
    }

    let _drained = crate::engine::fetch::fetch_cursor_into_row_buffer(
        cursor,
        &column_types,
        &mut row_buffer,
        batch_size,
        buffer_descs,
    )?;

    coalesce_for_json_rows(&mut row_buffer);

    encode_query_result_payload_into(row_buffer, use_columnar, use_compression, writer)
}

fn describe_columns_for_encode<C: ResultSetMetadata>(
    cursor: &mut C,
    row_buffer: &mut RowBuffer,
    plugin: Option<&dyn DriverPlugin>,
) -> Result<Vec<OdbcType>> {
    #[cfg(feature = "block-cursor-fetch")]
    {
        let (column_types, _) = crate::engine::core::block_fetch::describe_and_plan_columns(
            cursor, row_buffer, plugin,
        )?;
        Ok(column_types)
    }

    #[cfg(not(feature = "block-cursor-fetch"))]
    {
        let cols_i16 = cursor.num_result_cols().map_err(OdbcError::from)?;
        let cols_u16: u16 = cols_i16
            .try_into()
            .map_err(|_| OdbcError::InternalError("Invalid column count".to_string()))?;
        let mut column_types = Vec::with_capacity(usize::from(cols_u16));
        for col_idx in 1..=cols_u16 {
            let col_name = cursor.col_name(col_idx).map_err(OdbcError::from)?;
            let data_type = cursor.col_data_type(col_idx).map_err(OdbcError::from)?;
            let sql_type_code = OdbcType::sql_type_code_from_data_type(&data_type);
            let odbc_type = match plugin {
                Some(plugin) => plugin.map_type(sql_type_code),
                None => OdbcType::from_odbc_sql_type(sql_type_code),
            };
            row_buffer.add_column(col_name.to_string(), odbc_type);
            column_types.push(odbc_type);
        }
        Ok(column_types)
    }
}

/// Encodes a row buffer for query / optional-cursor paths (row-major or columnar).
pub(crate) fn encode_query_result_payload(
    row_buffer: RowBuffer,
    use_columnar: bool,
    use_compression: bool,
) -> Result<Vec<u8>> {
    let mut output = Vec::new();
    encode_query_result_payload_into(row_buffer, use_columnar, use_compression, &mut output)?;
    Ok(output)
}

pub(crate) fn encode_query_result_payload_into<W: ResultSink>(
    row_buffer: RowBuffer,
    use_columnar: bool,
    use_compression: bool,
    writer: &mut W,
) -> Result<()> {
    if use_columnar {
        let columnar_buffer = row_buffer_to_columnar(row_buffer)?;
        let encoded = ColumnarEncoder::encode(&columnar_buffer, use_compression)?;
        writer.encoded(encoded)?;
        Ok(())
    } else {
        writer.rows(&row_buffer)
    }
}

impl ExecutionEngine {
    pub(super) fn encode_optional_cursor<C>(
        &self,
        cursor: Option<C>,
        plugin: Option<&dyn DriverPlugin>,
    ) -> Result<Vec<u8>>
    where
        C: Cursor + ResultSetMetadata,
    {
        self.encode_optional_cursor_with_fetch_size(cursor, plugin, None)
    }

    pub(super) fn encode_optional_cursor_with_fetch_size<C>(
        &self,
        cursor: Option<C>,
        plugin: Option<&dyn DriverPlugin>,
        fetch_size: Option<u32>,
    ) -> Result<Vec<u8>>
    where
        C: Cursor + ResultSetMetadata,
    {
        let encoding = if self.use_columnar {
            if self.use_compression {
                ResultEncoding::ColumnarCompressed
            } else {
                ResultEncoding::Columnar
            }
        } else {
            ResultEncoding::RowMajor
        };
        encode_optional_cursor_with_encoding(cursor, encoding, plugin, fetch_size)
    }

    pub(super) fn encode_optional_cursor_with_fetch_size_into<C, W>(
        &self,
        cursor: Option<C>,
        plugin: Option<&dyn DriverPlugin>,
        fetch_size: Option<u32>,
        writer: &mut W,
    ) -> Result<()>
    where
        C: Cursor + ResultSetMetadata,
        W: Write,
    {
        let encoding = if self.use_columnar {
            if self.use_compression {
                ResultEncoding::ColumnarCompressed
            } else {
                ResultEncoding::Columnar
            }
        } else {
            ResultEncoding::RowMajor
        };
        encode_optional_cursor_with_encoding_into(
            cursor,
            encoding,
            plugin,
            fetch_size,
            &mut &mut *writer,
        )
    }

    /// Same as [`Self::encode_cursor`], but always row-major v1 (required
    /// for `RC1\0` embedded messages on the wire).
    pub(super) fn encode_cursor_v1<C: Cursor + ResultSetMetadata>(
        &self,
        cursor: &mut C,
    ) -> Result<Vec<u8>> {
        let mut row_buffer = RowBuffer::new();
        let plugin = self.current_plugin();
        let column_types = self.describe_columns(cursor, &mut row_buffer, plugin.as_deref())?;
        // Per-cell loop is the only option here because the caller still
        // borrows `cursor` mutably (it's passed by reference, not consumed)
        // — `BlockCursor::bind_buffer` requires ownership. Ref-cursor
        // payloads are typically small and not in any hot path, so leaving
        // them on the legacy path costs nothing measurable.
        let mut cell_reader = CellReader::new();
        while let Some(mut row) = cursor.next_row().map_err(OdbcError::from)? {
            let mut row_data = Vec::with_capacity(column_types.len());
            for (col_idx, &odbc_type) in column_types.iter().enumerate() {
                let col_number: u16 = (col_idx + 1)
                    .try_into()
                    .map_err(|_| OdbcError::InternalError("Invalid column number".to_string()))?;
                row_data.push(cell_reader.read_cell_bytes(&mut row, col_number, odbc_type)?);
            }
            row_buffer.add_row(row_data);
        }
        coalesce_for_json_rows(&mut row_buffer);
        RowBufferEncoder::encode_result(&row_buffer)
    }

    /// Same as [`Self::encode_cursor`], but consumes `cursor` so block-fetch
    /// and direct columnar paths can bind a `ColumnarAnyBuffer`. Returns the
    /// unbound cursor for callers that must call `into_stmt()` before
    /// `SQLMoreResults` (multi-result buffered collect).
    pub(super) fn encode_cursor_owned<C: Cursor + ResultSetMetadata>(
        &self,
        cursor: C,
        fetch_size: Option<u32>,
    ) -> Result<(Vec<u8>, C)> {
        let mut row_buffer = RowBuffer::new();
        let plugin = self.current_plugin();
        let mut cursor = cursor;
        let column_types =
            self.describe_columns(&mut cursor, &mut row_buffer, plugin.as_deref())?;

        #[cfg(feature = "block-cursor-fetch")]
        {
            if self.use_columnar && !crate::engine::sqlserver_json::is_for_json_result(&row_buffer)
            {
                if let Some(descs) =
                    crate::engine::core::block_fetch::plan_buffer_descs(&mut cursor, &column_types)?
                {
                    let column_metas: Vec<crate::protocol::columnar::ColumnMetadata> =
                        std::mem::take(&mut row_buffer.columns)
                            .into_iter()
                            .map(|c| crate::protocol::columnar::ColumnMetadata {
                                name: c.name,
                                odbc_type: c.odbc_type,
                            })
                            .collect();
                    let (cursor, encoded) = crate::engine::core::columnar_fetch::fetch_encoded(
                        cursor,
                        column_metas,
                        &column_types,
                        descs,
                        resolve_batch_size(fetch_size),
                        self.use_compression,
                    )?;
                    return Ok((encoded, cursor));
                }
            }
        }

        let cursor = crate::engine::fetch::fetch_cursor_into_row_buffer(
            cursor,
            &column_types,
            &mut row_buffer,
            resolve_batch_size(fetch_size),
            None,
        )?;

        coalesce_for_json_rows(&mut row_buffer);

        Ok((
            encode_query_result_payload(row_buffer, self.use_columnar, self.use_compression)?,
            cursor,
        ))
    }

    pub(super) fn describe_columns<C: ResultSetMetadata>(
        &self,
        cursor: &mut C,
        row_buffer: &mut RowBuffer,
        plugin: Option<&dyn DriverPlugin>,
    ) -> Result<Vec<OdbcType>> {
        describe_columns_for_encode(cursor, row_buffer, plugin)
    }
}

#[cfg(test)]
mod batch_size_tests {
    use super::{fetch_size_from_wire, resolve_batch_size};

    #[test]
    fn should_preserve_writer_bytes_and_append_when_encoding_owned_results() {
        use super::{OdbcType, ResultSink, RowBuffer};
        let mut rows = RowBuffer::new();
        rows.add_column("city".into(), OdbcType::Varchar);
        rows.add_row_vecs(vec![Some("São Paulo".as_bytes().to_vec())]);
        rows.add_row_vecs(vec![None]);
        let mut direct = vec![11, 22];
        let mut writer = direct.clone();
        direct.rows(&rows).unwrap();
        ResultSink::rows(&mut &mut writer, &rows).unwrap();
        assert_eq!(direct, writer);
        assert_eq!(&direct[..2], &[11, 22]);
        let mut owned = Vec::new();
        let ptr = writer.as_ptr();
        owned.encoded(writer).unwrap();
        assert_eq!(owned.as_ptr(), ptr);
        owned.encoded(vec![33]).unwrap();
        direct.push(33);
        assert_eq!(owned, direct);
    }

    #[test]
    fn explicit_fetch_size_overrides_process_default() {
        assert_eq!(resolve_batch_size(Some(32)), 32);
        assert_eq!(resolve_batch_size(Some(0)), 1);
    }

    #[test]
    fn zero_wire_fetch_size_uses_process_default() {
        assert_eq!(fetch_size_from_wire(0), None);
        assert_eq!(fetch_size_from_wire(64), Some(64));
        assert_eq!(
            resolve_batch_size(fetch_size_from_wire(0)),
            crate::engine::fetch::configured_fetch_batch_size()
        );
        assert_eq!(resolve_batch_size(fetch_size_from_wire(128)), 128);
    }
}
