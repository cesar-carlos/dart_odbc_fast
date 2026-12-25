use crate::error::{OdbcError, Result};
use crate::protocol::columnar::{ColumnBlock, ColumnData, CompressionType, RowBufferV2};
use crate::protocol::converter::row_buffer_to_columnar;
use crate::protocol::row_buffer::RowBuffer;

const MAGIC: u32 = 0x4F444243;
const VERSION_V2: u16 = 2;
const HEADER_SIZE: usize = 19;

/// Bounded initial reserve for compressed output and raw scratch. Both grow
/// when necessary; compressed output does not retain raw-payload-sized capacity.
const COMPRESSED_INITIAL_PAYLOAD_RESERVE_BYTES: usize = 8 * 1024;

/// Minimum raw column payload size in bytes required to attempt zstd compression.
///
/// Payloads at or below this threshold are stored uncompressed because the
/// zstd frame overhead would exceed any transfer savings for small columns.
pub const COMPRESSION_THRESHOLD_BYTES: usize = 1024;

pub struct ColumnarEncoder;

/// Per-operation scratch space. `compress2` starts a new independent zstd
/// frame on each call while retaining the context's allocated tables.
pub(crate) struct ColumnarCompressionWorkspace {
    raw: Vec<u8>,
    compressed: Vec<u8>,
    compressor: Option<zstd::bulk::Compressor<'static>>,
}

impl ColumnarCompressionWorkspace {
    pub(crate) fn new() -> Self {
        Self {
            raw: Vec::new(),
            compressed: Vec::new(),
            compressor: None,
        }
    }
}

/// Precomputed sizes for one encoded column.
///
/// Planning validates every size that is written to the wire and lets the
/// encoder reuse the raw payload length without walking the cells again.
struct ColumnEncodingPlan {
    raw_payload_size: usize,
}

struct EncodingPlan {
    columns: Vec<ColumnEncodingPlan>,
    uncompressed_capacity: usize,
}

impl ColumnarEncoder {
    pub fn encode(buffer: &RowBufferV2, use_compression: bool) -> Result<Vec<u8>> {
        let mut output = Vec::new();
        Self::encode_into(&mut output, buffer, use_compression)?;
        Ok(output)
    }

    /// Appends one message to `output`, allowing callers to reserve protocol
    /// framing bytes before the payload without moving it afterward.
    pub fn encode_into(
        output: &mut Vec<u8>,
        buffer: &RowBufferV2,
        use_compression: bool,
    ) -> Result<()> {
        let mut workspace = ColumnarCompressionWorkspace::new();
        Self::encode_into_with_workspace(output, buffer, use_compression, &mut workspace)
    }

    pub(crate) fn encode_into_with_workspace(
        output: &mut Vec<u8>,
        buffer: &RowBufferV2,
        use_compression: bool,
        workspace: &mut ColumnarCompressionWorkspace,
    ) -> Result<()> {
        let column_count = checked_u16(buffer.column_count(), "column count")?;
        let row_count = checked_u32(buffer.row_count, "row count")?;
        if use_compression {
            Self::encode_compressed_into(output, buffer, column_count, row_count, workspace)
        } else {
            Self::encode_uncompressed_into(output, buffer, column_count, row_count)
        }
    }

    fn encode_uncompressed_into(
        output: &mut Vec<u8>,
        buffer: &RowBufferV2,
        column_count: u16,
        row_count: u32,
    ) -> Result<()> {
        let plan = Self::plan_encoding(buffer)?;
        output.reserve(plan.uncompressed_capacity);
        let (payload_size_pos, payload_start) =
            Self::write_header(output, buffer.flags, column_count, row_count, false);
        for (col_block, column_plan) in buffer.columns.iter().zip(&plan.columns) {
            Self::encode_uncompressed_column_block(
                output,
                col_block,
                column_plan.raw_payload_size,
            )?;
        }
        Self::patch_payload_size(output, payload_size_pos, payload_start)
    }

    fn encode_compressed_into(
        output: &mut Vec<u8>,
        buffer: &RowBufferV2,
        column_count: u16,
        row_count: u32,
        workspace: &mut ColumnarCompressionWorkspace,
    ) -> Result<()> {
        // The compression path produces each raw payload anyway. Avoid a
        // separate per-cell sizing pass; validate metadata first and validate
        // cells while serializing the raw bytes.
        for column in &buffer.columns {
            checked_u16(column.metadata.name.len(), "column name length")?;
        }
        output.reserve(HEADER_SIZE + COMPRESSED_INITIAL_PAYLOAD_RESERVE_BYTES);
        // Seed scratch once for nonempty frames, avoiding repeated small growth
        // allocations. Existing streaming workspaces retain their allocation.
        if workspace.raw.capacity() == 0 && row_count != 0 && column_count != 0 {
            workspace
                .raw
                .reserve(COMPRESSED_INITIAL_PAYLOAD_RESERVE_BYTES);
        }
        let (payload_size_pos, payload_start) =
            Self::write_header(output, buffer.flags, column_count, row_count, true);
        for col_block in &buffer.columns {
            Self::encode_compressed_column_block(output, col_block, workspace)?;
        }
        Self::patch_payload_size(output, payload_size_pos, payload_start)
    }

    fn write_header(
        output: &mut Vec<u8>,
        flags: u16,
        column_count: u16,
        row_count: u32,
        use_compression: bool,
    ) -> (usize, usize) {
        output.extend_from_slice(&MAGIC.to_le_bytes());
        output.extend_from_slice(&VERSION_V2.to_le_bytes());
        output.extend_from_slice(&flags.to_le_bytes());
        output.extend_from_slice(&column_count.to_le_bytes());
        output.extend_from_slice(&row_count.to_le_bytes());
        output.push(u8::from(use_compression));
        let payload_size_pos = output.len();
        output.extend_from_slice(&0u32.to_le_bytes());
        (payload_size_pos, output.len())
    }

    fn patch_payload_size(
        output: &mut [u8],
        payload_size_pos: usize,
        payload_start: usize,
    ) -> Result<()> {
        let payload_size = checked_u32(output.len() - payload_start, "payload size")?;
        output[payload_size_pos..payload_size_pos + 4].copy_from_slice(&payload_size.to_le_bytes());
        Ok(())
    }

    fn encode_uncompressed_column_block(
        output: &mut Vec<u8>,
        col_block: &ColumnBlock,
        raw_payload_size: usize,
    ) -> Result<()> {
        let col_name_bytes = col_block.metadata.name.as_bytes();
        output.extend_from_slice(&(col_block.metadata.odbc_type as u16).to_le_bytes());
        output.extend_from_slice(
            &checked_u16(col_name_bytes.len(), "column name length")?.to_le_bytes(),
        );
        output.extend_from_slice(col_name_bytes);

        output.push(0);
        output.extend_from_slice(
            &checked_u32(raw_payload_size, "column payload length")?.to_le_bytes(),
        );
        Self::encode_column_payload(output, col_block)
    }

    fn encode_compressed_column_block(
        output: &mut Vec<u8>,
        col_block: &ColumnBlock,
        workspace: &mut ColumnarCompressionWorkspace,
    ) -> Result<()> {
        let col_name_bytes = col_block.metadata.name.as_bytes();
        output.extend_from_slice(&(col_block.metadata.odbc_type as u16).to_le_bytes());
        output.extend_from_slice(
            &checked_u16(col_name_bytes.len(), "column name length")?.to_le_bytes(),
        );
        output.extend_from_slice(col_name_bytes);

        workspace.raw.clear();
        Self::encode_column_payload(&mut workspace.raw, col_block)?;
        Self::write_compressed_payload(output, workspace)
    }

    #[cfg(feature = "block-cursor-fetch")]
    pub(crate) fn encode_raw_columns(
        output: &mut Vec<u8>,
        rows: usize,
        columns: &mut [(crate::protocol::columnar::ColumnMetadata, Vec<u8>)],
        compress: bool,
        workspace: &mut ColumnarCompressionWorkspace,
    ) -> Result<()> {
        let count = checked_u16(columns.len(), "column count")?;
        let rows = checked_u32(rows, "row count")?;
        // Size from the completed column buffers, without walking cells again.
        let mut capacity = HEADER_SIZE;
        for (meta, bytes) in columns.iter() {
            checked_u16(meta.name.len(), "column name length")?;
            checked_u32(bytes.len(), "column payload length")?;
            capacity = checked_add(capacity, 9 + meta.name.len(), "column header")?;
            if !compress {
                capacity = checked_add(capacity, bytes.len(), "column payload")?;
            }
        }
        if compress {
            capacity = checked_add(
                capacity,
                COMPRESSED_INITIAL_PAYLOAD_RESERVE_BYTES,
                "scratch",
            )?;
        } else {
            checked_u32(capacity - HEADER_SIZE, "payload size")?;
        }
        output.try_reserve(capacity).map_err(|_| {
            OdbcError::ResourceLimitReached("Columnar output allocation failed".into())
        })?;
        let (pos, start) = Self::write_header(output, 0, count, rows, compress);
        for (meta, bytes) in columns {
            output.extend_from_slice(&(meta.odbc_type as u16).to_le_bytes());
            output.extend_from_slice(
                &checked_u16(meta.name.len(), "column name length")?.to_le_bytes(),
            );
            output.extend_from_slice(meta.name.as_bytes());
            if compress {
                std::mem::swap(&mut workspace.raw, bytes);
                let result = Self::write_compressed_payload(output, workspace);
                std::mem::swap(&mut workspace.raw, bytes);
                result?;
            } else {
                output.push(0);
                output.extend_from_slice(
                    &checked_u32(bytes.len(), "column payload length")?.to_le_bytes(),
                );
                output.extend_from_slice(bytes);
            }
        }
        Self::patch_payload_size(output, pos, start)
    }

    fn write_compressed_payload(
        output: &mut Vec<u8>,
        workspace: &mut ColumnarCompressionWorkspace,
    ) -> Result<()> {
        let raw_payload_size = workspace.raw.len();
        let raw_payload_len = checked_u32(raw_payload_size, "column payload length")?;

        if raw_payload_size <= COMPRESSION_THRESHOLD_BYTES {
            output.push(0);
            output.extend_from_slice(&raw_payload_len.to_le_bytes());
            output.extend_from_slice(&workspace.raw);
            return Ok(());
        }

        workspace.compressed.clear();
        if workspace.compressor.is_none() {
            workspace.compressor = zstd::bulk::Compressor::new(3).ok();
        }
        let compression_result = workspace.compressor.as_mut().and_then(|compressor| {
            let bound = zstd::zstd_safe::compress_bound(workspace.raw.len());
            // Allocation failure keeps the existing raw fallback rather than
            // turning an optional compression step into an FFI unwind.
            workspace.compressed.try_reserve(bound).ok()?;
            compressor
                .compress_to_buffer(&workspace.raw, &mut workspace.compressed)
                .ok()
        });

        if compression_result.is_some() && workspace.compressed.len() < workspace.raw.len() {
            output.push(1);
            output.push(CompressionType::Zstd as u8);
            output.extend_from_slice(
                &checked_u32(workspace.compressed.len(), "column payload length")?.to_le_bytes(),
            );
            output.extend_from_slice(&workspace.compressed);
            return Ok(());
        }

        output.push(0);
        output.extend_from_slice(&raw_payload_len.to_le_bytes());
        output.extend_from_slice(&workspace.raw);

        Ok(())
    }

    fn encode_column_payload(output: &mut Vec<u8>, col_block: &ColumnBlock) -> Result<()> {
        match &col_block.data {
            ColumnData::Varchar(data) => {
                for cell in data {
                    if let Some(bytes) = cell {
                        output.push(0);
                        output.extend_from_slice(
                            &checked_u32(bytes.len(), "varchar cell length")?.to_le_bytes(),
                        );
                        output.extend_from_slice(bytes);
                    } else {
                        output.push(1);
                    }
                }
            }
            ColumnData::Integer(data) => {
                for cell in data {
                    if let Some(value) = cell {
                        output.push(0);
                        output.extend_from_slice(&value.to_le_bytes());
                    } else {
                        output.push(1);
                    }
                }
            }
            ColumnData::BigInt(data) => {
                for cell in data {
                    if let Some(value) = cell {
                        output.push(0);
                        output.extend_from_slice(&value.to_le_bytes());
                    } else {
                        output.push(1);
                    }
                }
            }
            ColumnData::Binary(data) => {
                for cell in data {
                    if let Some(bytes) = cell {
                        output.push(0);
                        output.extend_from_slice(
                            &checked_u32(bytes.len(), "binary cell length")?.to_le_bytes(),
                        );
                        output.extend_from_slice(bytes);
                    } else {
                        output.push(1);
                    }
                }
            }
        }
        Ok(())
    }

    fn plan_encoding(buffer: &RowBufferV2) -> Result<EncodingPlan> {
        let mut uncompressed_capacity = HEADER_SIZE;
        let mut columns = Vec::with_capacity(buffer.columns.len());

        for col_block in &buffer.columns {
            let name_len = col_block.metadata.name.len();
            checked_u16(name_len, "column name length")?;
            let raw_payload_size = Self::estimate_column_payload_size(col_block)?;

            // type + name length + name + compression flag + payload length
            let column_header_size = checked_add(2, 2, "column header")?;
            let column_header_size = checked_add(column_header_size, name_len, "column name")?;
            let uncompressed_column_header =
                checked_add(column_header_size, 1 + 4, "column payload header")?;
            uncompressed_capacity = checked_add(
                uncompressed_capacity,
                uncompressed_column_header,
                "column header",
            )?;
            uncompressed_capacity =
                checked_add(uncompressed_capacity, raw_payload_size, "column payload")?;
            columns.push(ColumnEncodingPlan { raw_payload_size });
        }

        Ok(EncodingPlan {
            columns,
            uncompressed_capacity,
        })
    }

    fn estimate_column_payload_size(col_block: &ColumnBlock) -> Result<usize> {
        let mut size = 0usize;
        match &col_block.data {
            ColumnData::Varchar(data) | ColumnData::Binary(data) => {
                for cell in data {
                    size = checked_add(size, 1, "cell null flag")?;
                    if let Some(bytes) = cell {
                        checked_u32(bytes.len(), "cell length")?;
                        size = checked_add(size, 4, "cell length")?;
                        size = checked_add(size, bytes.len(), "cell payload")?;
                    }
                }
            }
            ColumnData::Integer(data) => {
                size = numeric_payload_size(data, "integer cell")?;
            }
            ColumnData::BigInt(data) => {
                size = numeric_payload_size(data, "bigint cell")?;
            }
        }
        Ok(size)
    }

    /// Encode row-oriented buffer for bulk operations: transpose to columnar,
    /// then encode with compression. Optimal for analytical workloads.
    pub fn encode_for_bulk(buffer: RowBuffer) -> Result<Vec<u8>> {
        let columnar = row_buffer_to_columnar(buffer)?;
        Self::encode(&columnar, true)
    }
}

fn numeric_payload_size<T>(data: &[Option<T>], context: &'static str) -> Result<usize> {
    let non_null = data.iter().filter(|cell| cell.is_some()).count();
    // Each row has a null flag; only present values occupy fixed-width data.
    non_null
        .checked_mul(std::mem::size_of::<T>())
        .and_then(|bytes| bytes.checked_add(data.len()))
        .ok_or_else(|| {
            OdbcError::ResourceLimitReached(format!(
                "Columnar payload size overflow while adding {}",
                context
            ))
        })
}

fn checked_u16(value: usize, field: &'static str) -> Result<u16> {
    value.try_into().map_err(|_| {
        OdbcError::ResourceLimitReached(format!("{} {} exceeds u16 wire limit", field, value))
    })
}

fn checked_u32(value: usize, field: &'static str) -> Result<u32> {
    value.try_into().map_err(|_| {
        OdbcError::ResourceLimitReached(format!("{} {} exceeds u32 wire limit", field, value))
    })
}

fn checked_add(current: usize, added: usize, context: &'static str) -> Result<usize> {
    current.checked_add(added).ok_or_else(|| {
        OdbcError::ResourceLimitReached(format!(
            "Columnar payload size overflow while adding {}",
            context
        ))
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::protocol::columnar::{ColumnMetadata, RowBufferV2};
    use crate::protocol::types::OdbcType;

    #[test]
    fn should_leave_compression_scratch_unallocated_for_empty_frames() {
        for (rows, columns) in [(0, 0), (0, 1), (1, 0)] {
            let mut buffer = RowBufferV2::new();
            buffer.set_row_count(rows);
            if columns != 0 {
                buffer.add_column(
                    ColumnMetadata {
                        name: "n".to_string(),
                        odbc_type: OdbcType::Integer,
                    },
                    ColumnData::Integer(vec![]),
                );
            }
            let mut workspace = ColumnarCompressionWorkspace::new();
            let mut output = Vec::new();
            ColumnarEncoder::encode_into_with_workspace(&mut output, &buffer, true, &mut workspace)
                .expect("empty frame");
            assert_eq!(workspace.raw.capacity(), 0);
            assert_eq!(workspace.compressed.capacity(), 0);
            assert!(workspace.compressor.is_none());
        }
    }

    #[test]
    fn should_preserve_small_numeric_compressed_frames() {
        let mut buffer = RowBufferV2::new();
        buffer.set_row_count(100);
        buffer.add_column(
            ColumnMetadata {
                name: "i".to_string(),
                odbc_type: OdbcType::Integer,
            },
            ColumnData::Integer(vec![Some(i32::MIN); 100]),
        );
        buffer.add_column(
            ColumnMetadata {
                name: "b".to_string(),
                odbc_type: OdbcType::BigInt,
            },
            ColumnData::BigInt(vec![Some(i64::MAX); 100]),
        );
        let mut expected = ColumnarEncoder::encode(&buffer, false).expect("raw reference");
        expected[14] = 1;
        let mut workspace = ColumnarCompressionWorkspace::new();
        let mut actual = Vec::new();
        ColumnarEncoder::encode_into_with_workspace(&mut actual, &buffer, true, &mut workspace)
            .expect("small columns");
        assert_eq!(actual, expected);
        assert_eq!(workspace.compressed.capacity(), 0);
        assert!(workspace.compressor.is_none());
    }

    #[test]
    fn should_preserve_compression_frames_at_numeric_size_boundaries() {
        let mut workspace = ColumnarCompressionWorkspace::new();
        for rows in [1025usize, 0, 1, 113, 114, 204, 205, 1024, 17] {
            for null_every in [0, 1, 5] {
                let present = |i: usize| null_every == 0 || !i.is_multiple_of(null_every);
                for (data, odbc_type) in [
                    (
                        ColumnData::Integer(
                            (0..rows).map(|i| present(i).then_some(i as i32)).collect(),
                        ),
                        OdbcType::Integer,
                    ),
                    (
                        ColumnData::BigInt(
                            (0..rows).map(|i| present(i).then_some(i as i64)).collect(),
                        ),
                        OdbcType::BigInt,
                    ),
                ] {
                    let mut buffer = RowBufferV2::new();
                    buffer.set_row_count(rows);
                    buffer.add_column(
                        ColumnMetadata {
                            name: "n".to_string(),
                            odbc_type,
                        },
                        data,
                    );
                    let raw_frame = ColumnarEncoder::encode(&buffer, false).expect("raw frame");
                    let raw = &raw_frame[29..];
                    let compressed = zstd::bulk::compress(raw, 3).expect("reference compression");
                    let mut expected = raw_frame[..24].to_vec();
                    expected[14] = 1;
                    if raw.len() > COMPRESSION_THRESHOLD_BYTES && compressed.len() < raw.len() {
                        expected.extend_from_slice(&[1, CompressionType::Zstd as u8]);
                        expected.extend_from_slice(&(compressed.len() as u32).to_le_bytes());
                        expected.extend_from_slice(&compressed);
                    } else {
                        expected.push(0);
                        expected.extend_from_slice(&(raw.len() as u32).to_le_bytes());
                        expected.extend_from_slice(raw);
                    }
                    let payload_len = (expected.len() - HEADER_SIZE) as u32;
                    expected[15..19].copy_from_slice(&payload_len.to_le_bytes());
                    let mut actual = vec![7, 8, 9];
                    ColumnarEncoder::encode_into_with_workspace(
                        &mut actual,
                        &buffer,
                        true,
                        &mut workspace,
                    )
                    .expect("compressed frame");
                    assert_eq!(&actual[..3], &[7, 8, 9]);
                    assert_eq!(
                        &actual[3..],
                        expected.as_slice(),
                        "rows={rows}, null_every={null_every}"
                    );
                }
            }
        }
    }

    #[test]
    fn should_preserve_variable_width_payload_bytes() {
        let cells = vec![
            None,
            Some(vec![]),
            Some(vec![0, 255, 127]),
            Some("ação".as_bytes().to_vec()),
        ];
        let expected = [
            1, 0, 0, 0, 0, 0, 0, 3, 0, 0, 0, 0, 255, 127, 0, 6, 0, 0, 0, b'a', 195, 167, 195, 163,
            b'o',
        ];
        for (data, odbc_type) in [
            (ColumnData::Varchar(cells.clone()), OdbcType::Varchar),
            (ColumnData::Binary(cells), OdbcType::Binary),
        ] {
            let mut buffer = RowBufferV2::new();
            buffer.set_row_count(4);
            buffer.add_column(
                ColumnMetadata {
                    name: "n".to_string(),
                    odbc_type,
                },
                data,
            );
            for compressed in [false, true] {
                let encoded = ColumnarEncoder::encode(&buffer, compressed).expect("encode");
                assert_eq!(&encoded[29..], &expected);
            }
        }
    }

    #[test]
    fn should_match_numeric_payload_lengths_for_null_distributions() {
        for rows in [0usize, 1, 7, 8, 17, 1024] {
            for null_every in [0, 1, 5] {
                let present = |i: usize| null_every == 0 || !i.is_multiple_of(null_every);
                let integers = (0..rows)
                    .map(|i| present(i).then_some(if i % 2 == 0 { i32::MIN } else { i32::MAX }))
                    .collect();
                let bigints = (0..rows)
                    .map(|i| present(i).then_some(if i % 2 == 0 { i64::MIN } else { i64::MAX }))
                    .collect();
                for (data, width, odbc_type) in [
                    (ColumnData::Integer(integers), 4, OdbcType::Integer),
                    (ColumnData::BigInt(bigints), 8, OdbcType::BigInt),
                ] {
                    let mut expected = Vec::new();
                    for i in 0..rows {
                        if present(i) {
                            expected.push(0);
                            let mut value = vec![if i % 2 == 0 { 0 } else { 255 }; width];
                            value[width - 1] = if i % 2 == 0 { 128 } else { 127 };
                            expected.extend_from_slice(&value);
                        } else {
                            expected.push(1);
                        }
                    }
                    let mut buffer = RowBufferV2::new();
                    buffer.set_row_count(rows);
                    buffer.add_column(
                        ColumnMetadata {
                            name: "n".to_string(),
                            odbc_type,
                        },
                        data,
                    );
                    let column = &buffer.columns[0];
                    assert_eq!(
                        ColumnarEncoder::estimate_column_payload_size(column).expect("size"),
                        expected.len()
                    );
                    let encoded = ColumnarEncoder::encode(&buffer, false).expect("encode");
                    // Header (19), type/name metadata (5), compression flag (1), length (4).
                    assert_eq!(&encoded[29..], expected.as_slice());
                    assert_eq!(
                        u32::from_le_bytes(encoded[25..29].try_into().expect("length bytes"))
                            as usize,
                        expected.len()
                    );
                }
            }
        }
    }

    #[test]
    fn test_encode_empty_buffer() {
        let buffer = RowBufferV2::new();
        let encoded = ColumnarEncoder::encode(&buffer, false).expect("Should encode");

        assert!(encoded.len() >= 17);

        let magic = u32::from_le_bytes([encoded[0], encoded[1], encoded[2], encoded[3]]);
        assert_eq!(magic, MAGIC);

        let version = u16::from_le_bytes([encoded[4], encoded[5]]);
        assert_eq!(version, VERSION_V2);

        let flags = u16::from_le_bytes([encoded[6], encoded[7]]);
        assert_eq!(flags, 0);

        let col_count = u16::from_le_bytes([encoded[8], encoded[9]]);
        assert_eq!(col_count, 0);

        let row_count = u32::from_le_bytes([encoded[10], encoded[11], encoded[12], encoded[13]]);
        assert_eq!(row_count, 0);

        let compression_flag = encoded[14];
        assert_eq!(compression_flag, 0);

        if encoded.len() >= 19 {
            let payload_size =
                u32::from_le_bytes([encoded[15], encoded[16], encoded[17], encoded[18]]);
            assert_eq!(payload_size, 0);
        }
    }

    #[test]
    fn encode_into_preserves_reserved_multi_frame_prefix() {
        let mut buffer = RowBufferV2::new();
        buffer.set_row_count(1);
        buffer.add_column(
            ColumnMetadata {
                name: "id".to_string(),
                odbc_type: OdbcType::Integer,
            },
            ColumnData::Integer(vec![Some(7)]),
        );
        let standalone = ColumnarEncoder::encode(&buffer, false).expect("standalone encode");

        let mut framed = vec![0u8; 5];
        framed.reserve(standalone.len());
        let allocation = framed.as_ptr();
        ColumnarEncoder::encode_into(&mut framed, &buffer, false).expect("direct encode");

        assert_eq!(
            framed.as_ptr(),
            allocation,
            "payload must not move after encoding"
        );
        assert_eq!(&framed[..5], &[0; 5]);
        assert_eq!(&framed[5..], standalone.as_slice());
    }

    #[test]
    fn test_encode_single_column_no_rows() {
        let mut buffer = RowBufferV2::new();
        let metadata = ColumnMetadata {
            name: "id".to_string(),
            odbc_type: OdbcType::Integer,
        };
        let data = ColumnData::Integer(vec![]);
        buffer.add_column(metadata, data);

        let encoded = ColumnarEncoder::encode(&buffer, false).expect("Should encode");

        let col_count = u16::from_le_bytes([encoded[8], encoded[9]]);
        assert_eq!(col_count, 1);

        let col_type = u16::from_le_bytes([encoded[19], encoded[20]]);
        assert_eq!(col_type, OdbcType::Integer as u16);

        let name_len = u16::from_le_bytes([encoded[21], encoded[22]]);
        assert_eq!(name_len, 2);

        let name = String::from_utf8_lossy(&encoded[23..25]);
        assert_eq!(name, "id");
    }

    #[test]
    fn test_encode_single_column_single_row_integer() {
        let mut buffer = RowBufferV2::new();
        buffer.set_row_count(1);
        let metadata = ColumnMetadata {
            name: "value".to_string(),
            odbc_type: OdbcType::Integer,
        };
        let data = ColumnData::Integer(vec![Some(42)]);
        buffer.add_column(metadata, data);

        let encoded = ColumnarEncoder::encode(&buffer, false).expect("Should encode");

        let row_count = u32::from_le_bytes([encoded[10], encoded[11], encoded[12], encoded[13]]);
        assert_eq!(row_count, 1);

        let col_count = u16::from_le_bytes([encoded[8], encoded[9]]);
        assert_eq!(col_count, 1);

        let value_bytes = 42i32.to_le_bytes();
        assert!(encoded
            .windows(value_bytes.len())
            .any(|window| window == value_bytes));
    }

    #[test]
    fn test_encode_single_column_single_row_varchar() {
        let mut buffer = RowBufferV2::new();
        buffer.set_row_count(1);
        let metadata = ColumnMetadata {
            name: "name".to_string(),
            odbc_type: OdbcType::Varchar,
        };
        let data = ColumnData::Varchar(vec![Some(b"test".to_vec())]);
        buffer.add_column(metadata, data);

        let encoded = ColumnarEncoder::encode(&buffer, false).expect("Should encode");

        let row_count = u32::from_le_bytes([encoded[10], encoded[11], encoded[12], encoded[13]]);
        assert_eq!(row_count, 1);

        assert!(encoded.windows(4).any(|window| window == b"test"));
    }

    #[test]
    fn test_encode_single_column_single_row_bigint() {
        let mut buffer = RowBufferV2::new();
        buffer.set_row_count(1);
        let metadata = ColumnMetadata {
            name: "big_value".to_string(),
            odbc_type: OdbcType::BigInt,
        };
        let data = ColumnData::BigInt(vec![Some(9223372036854775807i64)]);
        buffer.add_column(metadata, data);

        let encoded = ColumnarEncoder::encode(&buffer, false).expect("Should encode");

        let row_count = u32::from_le_bytes([encoded[10], encoded[11], encoded[12], encoded[13]]);
        assert_eq!(row_count, 1);

        let value_bytes = 9223372036854775807i64.to_le_bytes();
        assert!(encoded
            .windows(value_bytes.len())
            .any(|window| window == value_bytes));
    }

    #[test]
    fn test_encode_single_column_single_row_binary() {
        let mut buffer = RowBufferV2::new();
        buffer.set_row_count(1);
        let metadata = ColumnMetadata {
            name: "data".to_string(),
            odbc_type: OdbcType::Binary,
        };
        let data = ColumnData::Binary(vec![Some(vec![0x01, 0x02, 0x03, 0x04])]);
        buffer.add_column(metadata, data);

        let encoded = ColumnarEncoder::encode(&buffer, false).expect("Should encode");

        let row_count = u32::from_le_bytes([encoded[10], encoded[11], encoded[12], encoded[13]]);
        assert_eq!(row_count, 1);

        assert!(encoded
            .windows(4)
            .any(|window| window == [0x01, 0x02, 0x03, 0x04]));
    }

    #[test]
    fn test_encode_null_value() {
        let mut buffer = RowBufferV2::new();
        buffer.set_row_count(1);
        let metadata = ColumnMetadata {
            name: "nullable".to_string(),
            odbc_type: OdbcType::Integer,
        };
        let data = ColumnData::Integer(vec![None]);
        buffer.add_column(metadata, data);

        let encoded = ColumnarEncoder::encode(&buffer, false).expect("Should encode");

        let row_count = u32::from_le_bytes([encoded[10], encoded[11], encoded[12], encoded[13]]);
        assert_eq!(row_count, 1);

        assert!(encoded.contains(&1u8));
    }

    #[test]
    fn test_encode_multiple_columns() {
        let mut buffer = RowBufferV2::new();
        buffer.set_row_count(1);

        let metadata1 = ColumnMetadata {
            name: "id".to_string(),
            odbc_type: OdbcType::Integer,
        };
        let data1 = ColumnData::Integer(vec![Some(1)]);
        buffer.add_column(metadata1, data1);

        let metadata2 = ColumnMetadata {
            name: "name".to_string(),
            odbc_type: OdbcType::Varchar,
        };
        let data2 = ColumnData::Varchar(vec![Some(b"Alice".to_vec())]);
        buffer.add_column(metadata2, data2);

        let encoded = ColumnarEncoder::encode(&buffer, false).expect("Should encode");

        let col_count = u16::from_le_bytes([encoded[8], encoded[9]]);
        assert_eq!(col_count, 2);
    }

    #[test]
    fn test_encode_multiple_rows() {
        let mut buffer = RowBufferV2::new();
        buffer.set_row_count(3);
        let metadata = ColumnMetadata {
            name: "id".to_string(),
            odbc_type: OdbcType::Integer,
        };
        let data = ColumnData::Integer(vec![Some(1), Some(2), Some(3)]);
        buffer.add_column(metadata, data);

        let encoded = ColumnarEncoder::encode(&buffer, false).expect("Should encode");

        let row_count = u32::from_le_bytes([encoded[10], encoded[11], encoded[12], encoded[13]]);
        assert_eq!(row_count, 3);
    }

    #[test]
    fn test_encode_mixed_null_and_data() {
        let mut buffer = RowBufferV2::new();
        buffer.set_row_count(3);
        let metadata = ColumnMetadata {
            name: "value".to_string(),
            odbc_type: OdbcType::Integer,
        };
        let data = ColumnData::Integer(vec![Some(1), None, Some(3)]);
        buffer.add_column(metadata, data);

        let encoded = ColumnarEncoder::encode(&buffer, false).expect("Should encode");

        let row_count = u32::from_le_bytes([encoded[10], encoded[11], encoded[12], encoded[13]]);
        assert_eq!(row_count, 3);

        let value1_bytes = 1i32.to_le_bytes();
        let value3_bytes = 3i32.to_le_bytes();
        assert!(encoded
            .windows(value1_bytes.len())
            .any(|window| window == value1_bytes));
        assert!(encoded
            .windows(value3_bytes.len())
            .any(|window| window == value3_bytes));
    }

    #[test]
    fn test_encode_with_compression_flag_false() {
        let mut buffer = RowBufferV2::new();
        buffer.set_row_count(1);
        let metadata = ColumnMetadata {
            name: "data".to_string(),
            odbc_type: OdbcType::Varchar,
        };
        let data = ColumnData::Varchar(vec![Some(b"small data".to_vec())]);
        buffer.add_column(metadata, data);

        let encoded = ColumnarEncoder::encode(&buffer, false).expect("Should encode");

        let compression_flag = encoded[14];
        assert_eq!(compression_flag, 0);
    }

    #[test]
    fn test_encode_with_compression_flag_true() {
        let mut buffer = RowBufferV2::new();
        buffer.set_row_count(1);
        let metadata = ColumnMetadata {
            name: "data".to_string(),
            odbc_type: OdbcType::Varchar,
        };
        let data = ColumnData::Varchar(vec![Some(b"small data".to_vec())]);
        buffer.add_column(metadata, data);

        let encoded = ColumnarEncoder::encode(&buffer, true).expect("Should encode");

        let compression_flag = encoded[14];
        assert_eq!(compression_flag, 1);
    }

    #[test]
    fn test_encode_with_compression_large_data() {
        let mut buffer = RowBufferV2::new();
        buffer.set_row_count(1);
        let metadata = ColumnMetadata {
            name: "large_data".to_string(),
            odbc_type: OdbcType::Varchar,
        };
        let large_data = vec![0u8; 200];
        let data = ColumnData::Varchar(vec![Some(large_data)]);
        buffer.add_column(metadata, data);

        let encoded = ColumnarEncoder::encode(&buffer, true).expect("Should encode");

        let compression_flag = encoded[14];
        assert_eq!(compression_flag, 1);

        assert!(encoded.len() < 250);
    }

    #[test]
    fn incompressible_binary_column_falls_back_to_the_single_raw_payload() {
        let mut buffer = RowBufferV2::new();
        buffer.set_row_count(1);
        let mut state = 0x9E37_79B9_7F4A_7C15u64;
        let mut cell = vec![0u8; 64 * 1024];
        for byte in &mut cell {
            state ^= state >> 12;
            state ^= state << 25;
            state ^= state >> 27;
            *byte = state.wrapping_mul(0x2545_F491_4F6C_DD1D) as u8;
        }
        buffer.add_column(
            ColumnMetadata {
                name: "blob".to_string(),
                odbc_type: OdbcType::Binary,
            },
            ColumnData::Binary(vec![Some(cell)]),
        );

        let encoded = ColumnarEncoder::encode(&buffer, true).expect("encode");
        let compression_flag_offset = HEADER_SIZE + 2 + 2 + "blob".len();
        assert_eq!(encoded[compression_flag_offset], 0);

        let raw_len_offset = compression_flag_offset + 1;
        let raw_len = u32::from_le_bytes(
            encoded[raw_len_offset..raw_len_offset + 4]
                .try_into()
                .expect("raw length bytes"),
        ) as usize;
        assert_eq!(encoded.len(), raw_len_offset + 4 + raw_len);
    }

    #[test]
    fn test_encode_with_flags() {
        let mut buffer = RowBufferV2::new();
        buffer.flags = 0x1234;
        let encoded = ColumnarEncoder::encode(&buffer, false).expect("Should encode");

        let flags = u16::from_le_bytes([encoded[6], encoded[7]]);
        assert_eq!(flags, 0x1234);
    }

    #[test]
    fn test_encode_payload_size() {
        let mut buffer = RowBufferV2::new();
        buffer.set_row_count(1);
        let metadata = ColumnMetadata {
            name: "id".to_string(),
            odbc_type: OdbcType::Integer,
        };
        let data = ColumnData::Integer(vec![Some(42)]);
        buffer.add_column(metadata, data);

        let encoded = ColumnarEncoder::encode(&buffer, false).expect("Should encode");

        let payload_size = u32::from_le_bytes([encoded[15], encoded[16], encoded[17], encoded[18]]);
        assert!(payload_size > 0);
    }

    #[test]
    fn test_encode_uncompressed_binary_equivalence() {
        let mut buffer = RowBufferV2::new();
        buffer.set_row_count(2);
        buffer.add_column(
            ColumnMetadata {
                name: "id".to_string(),
                odbc_type: OdbcType::Integer,
            },
            ColumnData::Integer(vec![Some(7), None]),
        );
        buffer.add_column(
            ColumnMetadata {
                name: "name".to_string(),
                odbc_type: OdbcType::Varchar,
            },
            ColumnData::Varchar(vec![Some(b"Al".to_vec()), None]),
        );

        let encoded = ColumnarEncoder::encode(&buffer, false).expect("Should encode");

        let mut expected = Vec::new();
        expected.extend_from_slice(&MAGIC.to_le_bytes());
        expected.extend_from_slice(&VERSION_V2.to_le_bytes());
        expected.extend_from_slice(&0u16.to_le_bytes());
        expected.extend_from_slice(&2u16.to_le_bytes());
        expected.extend_from_slice(&2u32.to_le_bytes());
        expected.push(0);
        expected.extend_from_slice(&38u32.to_le_bytes());

        expected.extend_from_slice(&(OdbcType::Integer as u16).to_le_bytes());
        expected.extend_from_slice(&2u16.to_le_bytes());
        expected.extend_from_slice(b"id");
        expected.push(0);
        expected.extend_from_slice(&6u32.to_le_bytes());
        expected.push(0);
        expected.extend_from_slice(&7i32.to_le_bytes());
        expected.push(1);

        expected.extend_from_slice(&(OdbcType::Varchar as u16).to_le_bytes());
        expected.extend_from_slice(&4u16.to_le_bytes());
        expected.extend_from_slice(b"name");
        expected.push(0);
        expected.extend_from_slice(&8u32.to_le_bytes());
        expected.push(0);
        expected.extend_from_slice(&2u32.to_le_bytes());
        expected.extend_from_slice(b"Al");
        expected.push(1);

        assert_eq!(encoded, expected);
    }

    #[test]
    fn checked_u16_rejects_value_above_u16_max() {
        let err = checked_u16(usize::from(u16::MAX) + 1, "column count").unwrap_err();
        assert!(matches!(err, OdbcError::ResourceLimitReached(_)));
    }

    #[test]
    fn checked_u32_rejects_value_above_u32_max() {
        let err = checked_u32(usize::MAX, "row count").unwrap_err();
        assert!(matches!(err, OdbcError::ResourceLimitReached(_)));
    }

    #[test]
    fn checked_add_rejects_usize_overflow() {
        let err = checked_add(usize::MAX, 1, "unit test").unwrap_err();
        assert!(matches!(err, OdbcError::ResourceLimitReached(_)));
    }

    #[test]
    fn encode_rejects_row_count_above_u32_wire_limit() {
        if usize::MAX <= u32::MAX as usize {
            return;
        }
        let mut buffer = RowBufferV2::new();
        buffer.set_row_count((u32::MAX as usize).saturating_add(1));
        let err = ColumnarEncoder::encode(&buffer, false).unwrap_err();
        assert!(matches!(err, OdbcError::ResourceLimitReached(_)));
    }

    #[test]
    fn encode_rejects_column_name_byte_length_above_u16() {
        let mut buffer = RowBufferV2::new();
        let long_name = "n".repeat(usize::from(u16::MAX) + 1);
        buffer.add_column(
            ColumnMetadata {
                name: long_name,
                odbc_type: OdbcType::Varchar,
            },
            ColumnData::Varchar(vec![]),
        );
        let err = ColumnarEncoder::encode(&buffer, false).unwrap_err();
        assert!(matches!(err, OdbcError::ResourceLimitReached(_)));
    }

    #[test]
    fn compressed_output_identical_for_same_input() {
        let mut buffer = RowBufferV2::new();
        buffer.set_row_count(100);
        let large_data: Vec<u8> = (0..2048).map(|i| (i % 256) as u8).collect();
        buffer.add_column(
            ColumnMetadata {
                name: "payload".to_string(),
                odbc_type: OdbcType::Varchar,
            },
            ColumnData::Varchar(vec![Some(large_data.clone()); 100]),
        );

        let encoded1 = ColumnarEncoder::encode(&buffer, true).expect("encode 1");
        let encoded2 = ColumnarEncoder::encode(&buffer, true).expect("encode 2");
        assert_eq!(encoded1, encoded2);
        assert_eq!(encoded1[14], 1, "global compression flag should be set");
    }

    #[test]
    fn compression_workspace_reuses_buffers_and_emits_independent_frames() {
        let mut buffer = RowBufferV2::new();
        buffer.set_row_count(8);
        buffer.add_column(
            ColumnMetadata {
                name: "payload".to_string(),
                odbc_type: OdbcType::Varchar,
            },
            ColumnData::Varchar(vec![Some(vec![b'a'; 4096]); 8]),
        );
        let mut workspace = ColumnarCompressionWorkspace::new();
        let mut first = Vec::new();
        ColumnarEncoder::encode_into_with_workspace(&mut first, &buffer, true, &mut workspace)
            .expect("first batch");
        let raw_ptr = workspace.raw.as_ptr();
        let compressed_ptr = workspace.compressed.as_ptr();
        let mut second = Vec::new();
        ColumnarEncoder::encode_into_with_workspace(&mut second, &buffer, true, &mut workspace)
            .expect("second batch");
        assert_eq!(workspace.raw.as_ptr(), raw_ptr);
        assert_eq!(workspace.compressed.as_ptr(), compressed_ptr);
        assert_eq!(first, second);

        let compression_offset = HEADER_SIZE + 2 + 2 + "payload".len();
        assert_eq!(first[compression_offset], 1);
        assert_eq!(first[compression_offset + 1], CompressionType::Zstd as u8);
        let length_offset = compression_offset + 2;
        let compressed_len = u32::from_le_bytes(
            first[length_offset..length_offset + 4]
                .try_into()
                .expect("compressed length"),
        ) as usize;
        let payload = &first[length_offset + 4..length_offset + 4 + compressed_len];
        let decoded = zstd::decode_all(payload).expect("independent zstd frame");
        let mut expected = Vec::new();
        ColumnarEncoder::encode_column_payload(&mut expected, &buffer.columns[0])
            .expect("raw payload");
        assert_eq!(decoded, expected);
    }

    #[test]
    fn compressed_output_does_not_retain_raw_payload_capacity() {
        let mut buffer = RowBufferV2::new();
        let raw_data = vec![0u8; 1024 * 1024];
        buffer.set_row_count(1);
        buffer.add_column(
            ColumnMetadata {
                name: "repetitive".to_string(),
                odbc_type: OdbcType::Varchar,
            },
            ColumnData::Varchar(vec![Some(raw_data)]),
        );

        let encoded = ColumnarEncoder::encode(&buffer, true).expect("compressed encode");
        let raw_payload_size = 1 + 4 + 1024 * 1024;

        assert!(
            encoded.capacity() < raw_payload_size,
            "compressed output must not retain raw-sized capacity"
        );
        assert!(
            encoded.len() < raw_payload_size,
            "repetitive input should compress before capacity is checked"
        );
    }

    #[test]
    fn encode_for_bulk_empty_row_buffer() {
        let rb = crate::protocol::row_buffer::RowBuffer::new();
        let out = ColumnarEncoder::encode_for_bulk(rb).expect("empty bulk encode");
        let magic = u32::from_le_bytes([out[0], out[1], out[2], out[3]]);
        assert_eq!(magic, MAGIC);
    }

    #[test]
    fn encode_for_bulk_single_integer_column() {
        let mut rb = crate::protocol::row_buffer::RowBuffer::new();
        rb.add_column("n".to_string(), OdbcType::Integer);
        rb.add_row_vecs(vec![Some(42i32.to_le_bytes().to_vec())]);
        let out = ColumnarEncoder::encode_for_bulk(rb).expect("bulk");
        assert!(out.len() > 19);
        let b = 42i32.to_le_bytes();
        assert!(out.windows(4).any(|w| w == b));
    }
}
