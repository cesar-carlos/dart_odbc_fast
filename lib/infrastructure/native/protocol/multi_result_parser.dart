import 'dart:typed_data';

import 'package:odbc_fast/domain/entities/query_result_multi.dart'
    show RowCountStatus;
import 'package:odbc_fast/infrastructure/native/protocol/binary_protocol.dart'
    show BinaryProtocolParser, ParsedRowBuffer;
import 'package:odbc_fast/infrastructure/native/protocol/param_value.dart'
    show ParamValue, deserializeParamValue;

const Endian _littleEndian = Endian.little;

/// Multi-result wire-protocol magic ("MULT" little-endian).
const int multiResultMagic = 0x544C554D;

/// Multi-result wire-protocol version (current). v1 (no header) is also
/// accepted for backwards compatibility.
const int multiResultVersionV2 = 2;

// magic(4) + version(2) + reserved(2) + count(4)
const int _headerV2Len = 12;

/// One item in a multi-result response.
///
/// Sealed class hierarchy added in v3.2.0 (M3 fix). Use pattern matching to
/// distinguish the variant:
///
/// ```dart
/// for (final item in items) {
///   switch (item) {
///     case MultiResultItemResultSet(:final value):
///       print('rows=${value.rowCount}');
///     case MultiResultItemRowCount(:final value):
///       print('affected=$value');
///   }
/// }
/// ```
///
sealed class MultiResultItem {
  const MultiResultItem._();

  /// Returns the result set if this is a [MultiResultItemResultSet].
  ParsedRowBuffer? get resultSet => switch (this) {
        MultiResultItemResultSet(:final value) => value,
        MultiResultItemRowCount() => null,
      };

  /// Returns the row count if this is a [MultiResultItemRowCount].
  int? get rowCount => switch (this) {
        MultiResultItemResultSet() => null,
        MultiResultItemRowCount(:final value) => value,
      };
}

/// A `MultiResultItem` carrying a [ParsedRowBuffer] (cursor-shaped result).
final class MultiResultItemResultSet extends MultiResultItem {
  /// Creates a result-set item.
  ///
  /// [isContinuationBatch] is true for streaming wire tag 2 (same SQL cursor,
  /// next fetch batch). Tag 0 / buffered MULT items leave it false.
  const MultiResultItemResultSet(
    this.value, {
    this.isContinuationBatch = false,
  }) : super._();

  final ParsedRowBuffer value;

  /// Whether this frame continues the previous result-set cursor (tag 2).
  final bool isContinuationBatch;
}

/// A `MultiResultItem` carrying an `INSERT`/`UPDATE`/`DELETE` row count.
final class MultiResultItemRowCount extends MultiResultItem {
  const MultiResultItemRowCount(this.value, {this.status}) : super._();

  /// Present only for the count-aware MULT extension.
  final RowCountStatus? status;
  final int value;
}

/// Parser for multi-result protocol.
///
/// Decodes binary data returned by `odbc_exec_query_multi` /
/// `odbc_exec_query_multi_params`.
///
/// **Wire format v2** (current, since v3.2.0):
///
/// ```text
/// [magic: u32 LE = 0x4D554C54 ("MULT")]
/// [version: u16 LE = 2]
/// [extension: u16 = 0 (legacy) or 1 (count evidence)]
/// [count: u32 LE]
/// for each item:
///   [tag: u8] (0 = ResultSet, 1 = RowCount)
///   [length: u32 LE]
///   [payload: length bytes]
/// ```
///
/// **Wire format v1** (legacy, still accepted):
///
/// ```text
/// [count: u32 LE]
/// for each item: ... (same as v2)
/// ```
///
/// `parse` auto-detects the framing by sniffing the first 4 bytes.
class MultiResultParser {
  /// Tag for result set item.
  static const int tagResultSet = 0;

  /// Tag for row count item.
  static const int tagRowCount = 1;

  /// Tag for a continuation batch of the current result set (v4.2).
  static const int tagResultSetBatch = 2;

  /// Header size for the legacy v1 framing: 4 bytes for item count.
  static const int headerSize = 4;

  /// Header size for each item: 1 (tag) + 4 (length) bytes.
  static const int itemHeaderSize = 5;

  /// Parses multi-result binary data into a list of items.
  ///
  /// Auto-detects v1 (no magic) and v2 (magic + version) framings.
  ///
  /// Throws [FormatException] on malformed input or unsupported version.
  static List<MultiResultItem> parse(
    Uint8List data, {
    bool lazyStrings = false,
  }) {
    if (data.length >= 4) {
      final firstWord =
          ByteData.sublistView(data, 0, 4).getUint32(0, _littleEndian);
      if (firstWord == multiResultMagic) {
        return _parseV2(data, lazyStrings: lazyStrings);
      }
    }
    return _parseV1(data, lazyStrings: lazyStrings);
  }

  /// Returns a zero-copy view of the first result-set payload without decoding
  /// cell data. Skips leading row-count items. Returns null when no result-set
  /// item is present.
  ///
  /// Used by typed-columnar decode to avoid rematerializing a columnar v2
  /// first result set through `QueryResult`.
  static Uint8List? peekFirstResultSetPayload(Uint8List data) {
    late final int offset;
    late final int itemCount;
    final byteData = ByteData.sublistView(data);

    if (data.length >= 4 &&
        byteData.getUint32(0, _littleEndian) == multiResultMagic) {
      if (data.length < _headerV2Len) {
        throw const FormatException(
          'Buffer too small for multi-result v2 header',
        );
      }
      final version = byteData.getUint16(4, _littleEndian);
      if (version != multiResultVersionV2) {
        throw FormatException(
          'Unsupported multi-result version: $version '
          '(expected $multiResultVersionV2)',
        );
      }
      itemCount = byteData.getUint32(8, _littleEndian);
      offset = _headerV2Len;
    } else {
      if (data.length < headerSize) {
        throw const FormatException(
          'Buffer too small for multi-result header',
        );
      }
      itemCount = byteData.getUint32(0, _littleEndian);
      offset = headerSize;
    }

    var cursor = offset;
    for (var i = 0; i < itemCount; i++) {
      if (cursor + itemHeaderSize > data.length) {
        throw const FormatException(
          'Multi-result buffer truncated at item header',
        );
      }
      final tag = data[cursor];
      cursor += 1;
      final length = byteData.getUint32(cursor, _littleEndian);
      cursor += 4;
      if (cursor + length > data.length) {
        throw const FormatException(
          'Multi-result buffer truncated at item payload',
        );
      }
      if (tag == tagResultSet || tag == tagResultSetBatch) {
        return Uint8List.sublistView(data, cursor, cursor + length);
      }
      cursor += length;
    }
    return null;
  }

  static List<MultiResultItem> _parseV1(
    Uint8List data, {
    bool lazyStrings = false,
  }) {
    if (data.length < headerSize) {
      throw const FormatException(
        'Buffer too small for multi-result header',
      );
    }
    final byteData = ByteData.sublistView(data);
    final itemCount = byteData.getUint32(0, _littleEndian);
    return _parseItems(
      data,
      byteData,
      headerSize,
      itemCount,
      lazyStrings: lazyStrings,
    );
  }

  static List<MultiResultItem> _parseV2(
    Uint8List data, {
    bool lazyStrings = false,
  }) {
    if (data.length < _headerV2Len) {
      throw const FormatException(
        'Buffer too small for multi-result v2 header',
      );
    }
    final byteData = ByteData.sublistView(data);
    final version = byteData.getUint16(4, _littleEndian);
    if (version != multiResultVersionV2) {
      throw FormatException(
        'Unsupported multi-result version: $version '
        '(expected $multiResultVersionV2)',
      );
    }
    final itemCount = byteData.getUint32(8, _littleEndian);
    return _parseItems(
      data,
      byteData,
      _headerV2Len,
      itemCount,
      countEvidence: byteData.getUint16(6, _littleEndian) == 1,
      lazyStrings: lazyStrings,
    );
  }

  static List<MultiResultItem> _parseItems(
    Uint8List data,
    ByteData byteData,
    int initialOffset,
    int itemCount, {
    bool countEvidence = false,
    bool lazyStrings = false,
  }) {
    final items = <MultiResultItem>[];
    var offset = initialOffset;

    for (var i = 0; i < itemCount; i++) {
      if (offset + itemHeaderSize > data.length) {
        throw const FormatException(
          'Multi-result buffer truncated at item header',
        );
      }

      final tag = data[offset];
      offset += 1;

      if (tag != tagResultSet &&
          tag != tagRowCount &&
          tag != tagResultSetBatch) {
        throw FormatException('Unknown multi-result item tag: $tag');
      }

      final length = byteData.getUint32(offset, _littleEndian);
      offset += 4;

      if (offset + length > data.length) {
        throw const FormatException(
          'Multi-result buffer truncated at item payload',
        );
      }

      final payload = Uint8List.sublistView(data, offset, offset + length);

      switch (tag) {
        case tagResultSet:
        case tagResultSetBatch:
          final resultSet = BinaryProtocolParser.parse(
            payload,
            lazyStrings: lazyStrings,
          );
          items.add(
            MultiResultItemResultSet(
              resultSet,
              isContinuationBatch: tag == tagResultSetBatch,
            ),
          );

        case tagRowCount:
          if (length != 8) {
            throw const FormatException(
              'RowCount item expected 8-byte payload',
            );
          }
          final rowCount = byteData.getInt64(offset, _littleEndian);
          if (!countEvidence) {
            items.add(MultiResultItemRowCount(rowCount));
          } else {
            // Only the negotiated entrypoint emits these sentinels.
            final status = switch (rowCount) {
              -2 => RowCountStatus.suppressed,
              -3 || -1 => RowCountStatus.unavailable,
              >= 0 => RowCountStatus.known,
              _ => throw const FormatException('Invalid count evidence'),
            };
            items.add(
              MultiResultItemRowCount(
                rowCount == -2 || rowCount == -3 ? 0 : rowCount,
                status: status,
              ),
            );
          }
      }

      offset += length;
    }

    return items;
  }

  /// Returns the first result set from a multi-result response, or `null`
  /// when the batch produced no cursors at all (e.g. INSERT-only batch).
  ///
  /// **Breaking change in v3.2.0 (M7 fix)** — pre-v3.2 returned a fake empty
  /// `ParsedRowBuffer` which made it impossible to distinguish "0 rows" from
  /// "no result set was produced". Callers can recover the old behaviour
  /// with `getFirstResultSet(items) ?? const ParsedRowBuffer(...)`.
  static ParsedRowBuffer? getFirstResultSet(List<MultiResultItem> items) {
    for (final item in items) {
      if (item is MultiResultItemResultSet) {
        return item.value;
      }
    }
    return null;
  }

  /// Parses a buffer that was produced by the DRT1 + multi-result engine path:
  /// a MULT envelope (v2) followed by an optional `OUT1` footer.
  ///
  /// This is used when a directed OUT call (`executeQueryDirectedParams`)
  /// returns additional result sets or row-counts from `SQLMoreResults` in
  /// addition to the primary result set and scalar `OUT` / `INOUT` values.
  ///
  /// Returns a record containing the parsed items and any output parameter
  /// values. Throws [FormatException] on malformed input.
  static ({List<MultiResultItem> items, List<ParamValue> outputParamValues})
      parseMultiWithOutputs(
    Uint8List data, {
    bool lazyStrings = false,
  }) {
    if (data.length < _headerV2Len) {
      throw const FormatException(
        'Buffer too small for MULT + OUT1 header',
      );
    }
    final firstWord =
        ByteData.sublistView(data, 0, 4).getUint32(0, _littleEndian);
    if (firstWord != multiResultMagic) {
      throw FormatException(
        'Expected MULT magic 0x${multiResultMagic.toRadixString(16)}, '
        'got 0x${firstWord.toRadixString(16)}',
      );
    }
    final byteData = ByteData.sublistView(data);
    final version = byteData.getUint16(4, _littleEndian);
    if (version != multiResultVersionV2) {
      throw FormatException(
        'Unsupported multi-result version: $version '
        '(expected $multiResultVersionV2)',
      );
    }
    final itemCount = byteData.getUint32(8, _littleEndian);

    // Parse items and track consumed bytes so we can locate OUT1.
    final items = <MultiResultItem>[];
    var offset = _headerV2Len;
    for (var i = 0; i < itemCount; i++) {
      if (offset + itemHeaderSize > data.length) {
        throw const FormatException(
          'Multi-result buffer truncated at item header',
        );
      }
      final tag = data[offset];
      offset += 1;
      if (tag != tagResultSet &&
          tag != tagRowCount &&
          tag != tagResultSetBatch) {
        throw FormatException('Unknown multi-result item tag: $tag');
      }
      final length = byteData.getUint32(offset, _littleEndian);
      offset += 4;
      if (offset + length > data.length) {
        throw const FormatException(
          'Multi-result buffer truncated at item payload',
        );
      }
      final payload = Uint8List.sublistView(data, offset, offset + length);
      switch (tag) {
        case tagResultSet:
        case tagResultSetBatch:
          items.add(
            MultiResultItemResultSet(
              BinaryProtocolParser.parse(payload, lazyStrings: lazyStrings),
              isContinuationBatch: tag == tagResultSetBatch,
            ),
          );
        case tagRowCount:
          if (length != 8) {
            throw const FormatException(
              'RowCount item expected 8-byte payload',
            );
          }
          items.add(
            MultiResultItemRowCount(byteData.getInt64(offset, _littleEndian)),
          );
      }
      offset += length;
    }

    // Trailing OUT1 footer (optional) — reuse BinaryProtocolParser internals
    // by calling parseWithOutputs on a synthetic single-result header-less
    // slice is not possible, but the OUT1 structure is simple enough to parse
    // inline: magic(4) + count(4) + repeated ParamValue payloads.
    final outputs = <ParamValue>[];
    if (offset + 8 <= data.length) {
      final trailMagic = byteData.getUint32(offset, _littleEndian);
      if (trailMagic == BinaryProtocolParser.outputFooterMagic) {
        offset += 4;
        final n = byteData.getUint32(offset, _littleEndian);
        offset += 4;
        for (var i = 0; i < n; i++) {
          final d = deserializeParamValue(data, offset: offset);
          outputs.add(d.value);
          offset += d.consumed;
        }
      }
    }

    return (items: items, outputParamValues: outputs);
  }
}
