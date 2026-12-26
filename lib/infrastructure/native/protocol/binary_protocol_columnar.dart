import 'dart:convert';
import 'dart:typed_data';

import 'package:odbc_fast/domain/entities/typed_columnar_result.dart';
import 'package:odbc_fast/infrastructure/native/bindings/native_byte_view.dart';
import 'package:odbc_fast/infrastructure/native/columnar_decompress_ffi.dart';
import 'package:odbc_fast/infrastructure/native/protocol/binary_protocol_cell_decode.dart';
import 'package:odbc_fast/infrastructure/native/protocol/binary_protocol_constants.dart';
import 'package:odbc_fast/infrastructure/native/protocol/binary_protocol_types.dart';
import 'package:odbc_fast/infrastructure/native/protocol/lazy_string.dart';
import 'package:odbc_fast/infrastructure/native/protocol/odbc_type.dart';
import 'package:odbc_fast/infrastructure/native/protocol/protocol_ascii_parse.dart';

const Endian _littleEndian = Endian.little;

ParsedRowBuffer parseColumnarV2ToRowBuffer(
  Uint8List data, {
  NativeByteView? nativeBytes,
}) {
  final source = nativeBytes ?? NativeByteView.fromBytes(data);
  if (data.length < BinaryProtocolConstants.headerSizeColumnarV2) {
    throw const FormatException('Columnar v2: buffer too small');
  }
  final bd = ByteData.sublistView(data);
  final colCount = bd.getUint16(8, _littleEndian);
  final rowCount = bd.getUint32(10, _littleEndian);
  final paySize = bd.getUint32(15, _littleEndian);
  if (data.length < BinaryProtocolConstants.headerSizeColumnarV2 + paySize) {
    throw const FormatException('Columnar v2: truncated payload');
  }
  if (colCount > data.length || (colCount == 0 && rowCount > data.length)) {
    throw FormatException(
      'Columnar v2 header oversized: rows=$rowCount, cols=$colCount, '
      'buffer=${data.length}',
    );
  }
  if (colCount == 0) {
    return ParsedRowBuffer(
      columns: [],
      rows: [],
      rowCount: 0,
      columnCount: 0,
    );
  }
  var off = BinaryProtocolConstants.headerSizeColumnarV2;
  final end = BinaryProtocolConstants.headerSizeColumnarV2 + paySize;
  final columnMetas = <ColumnMetadata>[];
  // A compressed payload can occupy less than one byte per cell. Validate
  // each expanded column before allocating the rectangular result in that case.
  final deferred = rowCount > paySize ~/ colCount ? <Uint8List>[] : null;
  late final rows = List<List<dynamic>>.generate(
    rowCount,
    (_) => List<dynamic>.filled(colCount, null),
  );

  for (var c = 0; c < colCount; c++) {
    if (off + 4 > end) {
      throw const FormatException('Columnar v2: metadata truncated');
    }
    final odbcType = bd.getUint16(off, _littleEndian);
    off += 2;
    final nameLen = bd.getUint16(off, _littleEndian);
    off += 2;
    if (off + nameLen > end) {
      throw const FormatException('Columnar v2: name truncated');
    }
    final name = utf8.decode(
      Uint8List.sublistView(data, off, off + nameLen),
      allowMalformed: true,
    );
    off += nameLen;
    columnMetas.add(ColumnMetadata(name: name, odbcType: odbcType));

    if (off >= end) {
      throw const FormatException('Columnar v2: missing column payload');
    }
    final isCompressed = data[off++];
    final raw = _readColumnarColumnPayload(
      data: data,
      source: source,
      bd: bd,
      off: off,
      end: end,
      isCompressed: isCompressed,
    );
    off = raw.nextOffset;
    // Each cell starts with a null marker, including variable-width values.
    if (rowCount > raw.bytes.length) {
      throw const FormatException('Columnar v2: row cells truncated');
    }
    if (deferred != null) {
      deferred.add(raw.bytes);
      continue;
    }
    fillColumnarRowsIntoRowBuffer(
      odbcType: odbcType,
      raw: raw.bytes,
      columnIndex: c,
      rows: rows,
    );
  }
  if (off != end) {
    throw const FormatException('Columnar v2: extra bytes in column payload');
  }
  if (deferred != null) {
    for (var c = 0; c < deferred.length; c++) {
      fillColumnarRowsIntoRowBuffer(
        odbcType: columnMetas[c].odbcType,
        raw: deferred[c],
        columnIndex: c,
        rows: rows,
      );
    }
  }
  return ParsedRowBuffer(
    columns: columnMetas,
    rows: rows,
    rowCount: rowCount,
    columnCount: colCount,
  );
}

/// Decodes a columnar v2 wire message directly into [TypedColumnarResult]
/// without materializing row-major `List<List<dynamic>>`.
TypedColumnarResult parseColumnarV2ToTyped(
  Uint8List data, {
  NativeByteView? nativeBytes,
}) {
  final source = nativeBytes ?? NativeByteView.fromBytes(data);
  if (data.length < BinaryProtocolConstants.headerSizeColumnarV2) {
    throw const FormatException('Columnar v2: buffer too small');
  }
  final bd = ByteData.sublistView(data);
  final readMagic = bd.getUint32(0, _littleEndian);
  if (readMagic != BinaryProtocolConstants.magic) {
    throw FormatException(
      'Invalid magic number: 0x${readMagic.toRadixString(16)}',
    );
  }
  final version = bd.getUint16(4, _littleEndian);
  if (version != BinaryProtocolConstants.protocolVersionColumnarV2) {
    throw FormatException('Not a columnar v2 buffer: version=$version');
  }

  final colCount = bd.getUint16(8, _littleEndian);
  final rowCount = bd.getUint32(10, _littleEndian);
  final paySize = bd.getUint32(15, _littleEndian);
  final end = BinaryProtocolConstants.headerSizeColumnarV2 + paySize;
  if (data.length < end) {
    throw const FormatException('Columnar v2: truncated payload');
  }
  if (colCount > data.length || (colCount == 0 && rowCount > data.length)) {
    throw FormatException(
      'Columnar v2 header oversized: rows=$rowCount, cols=$colCount, '
      'buffer=${data.length}',
    );
  }
  if (colCount == 0) {
    return TypedColumnarResult(columns: const [], rowCount: 0);
  }

  var off = BinaryProtocolConstants.headerSizeColumnarV2;
  final typedColumns = <TypedColumn>[];

  for (var c = 0; c < colCount; c++) {
    if (off + 4 > end) {
      throw const FormatException('Columnar v2: metadata truncated');
    }
    final odbcType = bd.getUint16(off, _littleEndian);
    off += 2;
    final nameLen = bd.getUint16(off, _littleEndian);
    off += 2;
    if (off + nameLen > end) {
      throw const FormatException('Columnar v2: name truncated');
    }
    final name = utf8.decode(
      Uint8List.sublistView(data, off, off + nameLen),
      allowMalformed: true,
    );
    off += nameLen;

    if (off >= end) {
      throw const FormatException('Columnar v2: missing column payload');
    }
    final isCompressed = data[off++];
    final raw = _readColumnarColumnPayload(
      data: data,
      source: source,
      bd: bd,
      off: off,
      end: end,
      isCompressed: isCompressed,
    );
    off = raw.nextOffset;
    // Each cell starts with a null marker, including variable-width values.
    if (rowCount > raw.bytes.length) {
      throw const FormatException('Columnar v2: row cells truncated');
    }
    typedColumns.add(
      _buildTypedColumn(
        name: name,
        odbcType: odbcType,
        raw: raw.bytes,
        rowCount: rowCount,
      ),
    );
  }
  if (off != end) {
    throw const FormatException('Columnar v2: extra bytes in column payload');
  }

  return TypedColumnarResult(columns: typedColumns, rowCount: rowCount);
}

class _ColumnarRawColumn {
  const _ColumnarRawColumn({required this.bytes, required this.nextOffset});

  final Uint8List bytes;
  final int nextOffset;
}

_ColumnarRawColumn _readColumnarColumnPayload({
  required Uint8List data,
  required NativeByteView source,
  required ByteData bd,
  required int off,
  required int end,
  required int isCompressed,
}) {
  var offset = off;
  if (isCompressed != 0) {
    if (offset + 1 + 4 > end) {
      throw const FormatException('Columnar v2: compressed header truncated');
    }
    final algorithm = data[offset++];
    if (offset + 4 > end) {
      throw const FormatException('Columnar v2: compressed size truncated');
    }
    final compLen = bd.getUint32(offset, _littleEndian);
    offset += 4;
    if (offset + compLen > end) {
      throw const FormatException('Columnar v2: compressed data truncated');
    }
    final comp = source.slice(offset, offset + compLen);
    offset += compLen;
    final nativeInput = compLen == 0 ? null : comp.pointerAt(0);
    final decomp = nativeInput == null
        ? columnarDecompressWithNative(comp.bytes, algorithm)
        : columnarDecompressNativeInput(nativeInput, compLen, algorithm);
    if (decomp == null) {
      final haveApi = isColumnarNativeDecompressAvailable;
      final hint = haveApi
          ? 'odbc_columnar_decompress rejected the payload (wrong '
              'algorithm id, corrupt data, or size mismatch).'
          : 'Native decompress symbols were not loaded.';
      throw FormatException(
        'Columnar v2: native decompress failed '
        '(algorithm=$algorithm, compBytes=$compLen, '
        'odbcDecompressFfi=$haveApi). $hint',
      );
    }
    return _ColumnarRawColumn(bytes: decomp, nextOffset: offset);
  }

  if (offset + 4 > end) {
    throw const FormatException('Columnar v2: raw size truncated');
  }
  final rawLen = bd.getUint32(offset, _littleEndian);
  offset += 4;
  if (offset + rawLen > end) {
    throw const FormatException('Columnar v2: raw data truncated');
  }
  final raw = source.slice(offset, offset + rawLen);
  return _ColumnarRawColumn(bytes: raw.bytes, nextOffset: offset + rawLen);
}

TypedColumn _buildTypedColumn({
  required String name,
  required int odbcType,
  required Uint8List raw,
  required int rowCount,
}) {
  final odbc = OdbcType.fromDiscriminant(odbcType);
  if (odbc == OdbcType.integer) {
    return _decodeInt32Column(name: name, raw: raw, rowCount: rowCount);
  }
  if (odbc == OdbcType.bigInt) {
    return _decodeInt64Column(name: name, raw: raw, rowCount: rowCount);
  }
  if (odbc == OdbcType.float || odbc == OdbcType.doublePrecision) {
    return _decodeFloat64Column(name: name, raw: raw, rowCount: rowCount);
  }
  if (odbc == OdbcType.boolean) {
    return _decodeBooleans(name, raw, rowCount);
  }
  if (!binaryProtocolLazyStringsActive &&
      (odbc == OdbcType.varchar || odbc == OdbcType.nVarchar)) {
    return _decodeStrings(name, raw, rowCount);
  }
  return _decodeObjectColumn(
    name: name,
    odbcType: odbc,
    raw: raw,
    rowCount: rowCount,
  );
}

TypedColumnInt32 _decodeInt32Column({
  required String name,
  required Uint8List raw,
  required int rowCount,
}) {
  final values = Int32List(rowCount);
  final bitmap = Uint8List((rowCount + 7) >> 3);
  final bd = ByteData.sublistView(raw);
  var p = 0;
  for (var i = 0; i < rowCount; i++) {
    if (p >= raw.length) {
      throw const FormatException('Columnar v2: int column truncated');
    }
    final n = raw[p++];
    if (n == 1) {
      setNullBitmapBit(bitmap, i);
      continue;
    }
    if (p + 4 > raw.length) {
      throw const FormatException('Columnar v2: int cell truncated');
    }
    values[i] = bd.getInt32(p, _littleEndian);
    p += 4;
  }
  if (p != raw.length) {
    throw const FormatException('Columnar v2: int column not fully consumed');
  }
  return TypedColumnInt32(name: name, values: values, nullBitmap: bitmap);
}

TypedColumnInt64 _decodeInt64Column({
  required String name,
  required Uint8List raw,
  required int rowCount,
}) {
  final values = Int64List(rowCount);
  final bitmap = Uint8List((rowCount + 7) >> 3);
  final bd = ByteData.sublistView(raw);
  var p = 0;
  for (var i = 0; i < rowCount; i++) {
    if (p >= raw.length) {
      throw const FormatException('Columnar v2: bigint column truncated');
    }
    final n = raw[p++];
    if (n == 1) {
      setNullBitmapBit(bitmap, i);
      continue;
    }
    if (p + 8 > raw.length) {
      throw const FormatException('Columnar v2: bigint cell truncated');
    }
    values[i] = bd.getInt64(p, _littleEndian);
    p += 8;
  }
  if (p != raw.length) {
    throw const FormatException(
      'Columnar v2: bigint column not fully consumed',
    );
  }
  return TypedColumnInt64(name: name, values: values, nullBitmap: bitmap);
}

/// Read tagged doubles directly, retaining both legacy wire formats.
TypedColumnFloat64 _decodeFloat64Column({
  required String name,
  required Uint8List raw,
  required int rowCount,
}) {
  final values = Float64List(rowCount);
  final bitmap = Uint8List((rowCount + 7) >> 3);
  final bd = ByteData.sublistView(raw);
  var p = 0;
  for (var i = 0; i < rowCount; i++) {
    if (p >= raw.length) {
      throw const FormatException('Columnar v2: float column truncated');
    }
    final n = raw[p++];
    if (n == 1) {
      setNullBitmapBit(bitmap, i);
      continue;
    }
    if (p + 4 > raw.length) {
      throw const FormatException('Columnar v2: float len truncated');
    }
    final bl = bd.getUint32(p, _littleEndian);
    p += 4;
    if (p + bl > raw.length) {
      throw const FormatException('Columnar v2: float data truncated');
    }
    values[i] = bl == 9 && raw[p] == 0xff
        ? bd.getFloat64(p + 1, _littleEndian)
        : _shortDecimal(raw, p, p + bl) ??
            _parseFloat64CellBytes(Uint8List.sublistView(raw, p, p + bl));
    p += bl;
  }
  if (p != raw.length) {
    throw const FormatException(
      'Columnar v2: float column not fully consumed',
    );
  }
  return TypedColumnFloat64(name: name, values: values, nullBitmap: bitmap);
}

// With at most 15 digits, both operands are exactly representable as
// doubles. One division rounds once. Delegate longer or special forms to
// the original parser, including exponents, whitespace and legacy binary.
double? _shortDecimal(Uint8List raw, int start, int end) {
  if (start == end || end - start > 15) return null;
  final negative = raw[start] == 45;
  final firstDigit = negative ? start + 1 : start;
  var magnitude = 0;
  var scale = 1;
  var fractional = false;
  var digits = 0;
  for (var j = firstDigit; j < end; j++) {
    final byte = raw[j];
    if (byte == 46 && !fractional) {
      fractional = true;
      continue;
    }
    final digit = byte - 48;
    if (digit < 0 || digit > 9) return null;
    magnitude = magnitude * 10 + digit;
    if (fractional) scale *= 10;
    digits++;
  }
  if (digits == 0) return null;
  final value = magnitude / scale;
  return negative ? -value : value;
}

double _parseFloat64CellBytes(Uint8List bytes) {
  // Prefer legacy UTF-8 float text first so ASCII specials like "Infinity"
  // (exactly 8 bytes) are not misread as IEEE-754 payloads.
  final parsed = tryParseAsciiFloat64(bytes);
  if (parsed != null) {
    return parsed;
  }
  if (bytes.length == 8) {
    return ByteData.sublistView(bytes).getFloat64(0, Endian.little);
  }
  final text = utf8.decode(bytes, allowMalformed: true);
  throw FormatException('Columnar v2: cannot parse float cell "$text"');
}

TypedColumn _decodeObjectColumn({
  required String name,
  required OdbcType odbcType,
  required Uint8List raw,
  required int rowCount,
}) {
  final kind = _typedKindForOdbcType(odbcType);
  final bd = ByteData.sublistView(raw);
  var p = 0;

  Uint8List? readCellBytes() {
    if (p >= raw.length) {
      throw const FormatException('Columnar v2: object column truncated');
    }
    final n = raw[p++];
    if (n == 1) {
      return null;
    }
    if (odbcType == OdbcType.binary) {
      if (p + 4 > raw.length) {
        throw const FormatException('Columnar v2: binary len truncated');
      }
      final bl = bd.getUint32(p, _littleEndian);
      p += 4;
      if (p + bl > raw.length) {
        throw const FormatException('Columnar v2: binary data truncated');
      }
      final bytes = Uint8List.sublistView(raw, p, p + bl);
      p += bl;
      return bytes;
    }
    if (p + 4 > raw.length) {
      throw const FormatException('Columnar v2: varchar len truncated');
    }
    final bl = bd.getUint32(p, _littleEndian);
    p += 4;
    if (p + bl > raw.length) {
      throw const FormatException('Columnar v2: varchar data truncated');
    }
    final bytes = Uint8List.sublistView(raw, p, p + bl);
    p += bl;
    return bytes;
  }

  Object? readCell() {
    final bytes = readCellBytes();
    if (bytes == null || odbcType == OdbcType.binary) return bytes;
    // The column metadata already resolved the wire type for all rows.
    if (odbcType == OdbcType.varchar || odbcType == OdbcType.nVarchar) {
      return decodeProtocolText(bytes);
    }
    return decodeProtocolCell(bytes, odbcType.discriminant);
  }

  TypedColumn build(List<Object?> Function() fill) {
    final values = fill();
    if (p != raw.length) {
      throw const FormatException(
        'Columnar v2: object column not fully consumed',
      );
    }
    return _typedObjectColumnForKind(name, kind, values);
  }

  switch (kind) {
    case TypedColumnKind.bytes:
      final values = List<Uint8List?>.filled(rowCount, null);
      for (var i = 0; i < rowCount; i++) {
        values[i] = readCell() as Uint8List?;
      }
      if (p != raw.length) {
        throw const FormatException(
          'Columnar v2: object column not fully consumed',
        );
      }
      return TypedColumnObject<Uint8List>(
        name: name,
        kind: kind,
        values: values,
      );
    case TypedColumnKind.string:
      if (binaryProtocolLazyStringsActive) {
        final values = List<Object?>.filled(rowCount, null);
        for (var i = 0; i < rowCount; i++) {
          values[i] = readCell();
        }
        if (p != raw.length) {
          throw const FormatException(
            'Columnar v2: object column not fully consumed',
          );
        }
        return TypedColumnObject<Object>(
          name: name,
          kind: kind,
          values: values,
        );
      }
      final values = List<String?>.filled(rowCount, null);
      for (var i = 0; i < rowCount; i++) {
        final v = readCell();
        if (v == null) {
          values[i] = null;
        } else if (v is String) {
          values[i] = v;
        } else {
          values[i] = v.toString();
        }
      }
      if (p != raw.length) {
        throw const FormatException(
          'Columnar v2: object column not fully consumed',
        );
      }
      return TypedColumnObject<String>(
        name: name,
        kind: kind,
        values: values,
      );
    case TypedColumnKind.dateTime:
      return _decodeDateTimes(name, raw, rowCount, odbcType);
    case TypedColumnKind.bool_:
    case TypedColumnKind.decimal:
    case TypedColumnKind.unknown:
    case TypedColumnKind.int32:
    case TypedColumnKind.int64:
    case TypedColumnKind.float64:
      // Primitive types are dispatched earlier in _buildTypedColumn.
      return build(() {
        final values = List<Object?>.filled(rowCount, null);
        for (var i = 0; i < rowCount; i++) {
          values[i] = readCell();
        }
        return values;
      });
  }
}

TypedColumnObject<DateTime> _decodeDateTimes(
  String name,
  Uint8List raw,
  int rowCount,
  OdbcType type,
) {
  final values = List<DateTime?>.filled(rowCount, null);
  final bd = ByteData.sublistView(raw);
  final hour = TimestampHour();
  Uint8List? previousBytes;
  DateTime? previous;
  var previousEnd = 0;
  var canonical = false;
  var p = 0;
  for (var i = 0; i < rowCount; i++) {
    if (p >= raw.length) {
      throw const FormatException('Columnar v2: object column truncated');
    }
    if (raw[p++] == 1) continue;
    if (p + 4 > raw.length) {
      throw const FormatException('Columnar v2: varchar len truncated');
    }
    final len = bd.getUint32(p, _littleEndian);
    p += 4;
    final start = p;
    p += len;
    if (p > raw.length) {
      throw const FormatException('Columnar v2: varchar data truncated');
    }
    if (previous != null &&
        previousBytes?.length == 26 &&
        len == 26 &&
        _sameTimestamp(bd, previousEnd, p)) {
      values[i] = DateTime.fromMicrosecondsSinceEpoch(
        previous.microsecondsSinceEpoch,
        isUtc: previous.isUtc,
      );
      continue;
    }
    final bytes = Uint8List.sublistView(raw, start, p);
    if (previous != null && previousBytes != null) {
      DateTime? cached;
      if (canonical && isBlockTimestamp(bytes)) {
        // Check the hour first. Sparse results usually differ here.
        if (!_sameHour(bd, previousEnd, p)) {
          hour.reset();
        } else if (_sameMinuteAndSecond(bd, previousEnd, p)) {
          final fraction = blockMicroseconds(bytes);
          if (fraction != null) {
            final micros = previous.microsecondsSinceEpoch;
            cached = DateTime.fromMicrosecondsSinceEpoch(
              micros - micros % Duration.microsecondsPerSecond + fraction,
            );
          }
        } else {
          cached = hour.reuse(bytes, previousBytes, previous);
        }
      } else {
        cached = reuseTemporalCell(bytes, previousBytes, previous);
      }
      if (cached != null) {
        values[i] = cached;
        continue;
      }
    }
    final value =
        _coerceDateTimeCell(decodeProtocolCell(bytes, type.discriminant));
    values[i] = value;
    previous = value;
    previousBytes = bytes;
    previousEnd = p;
    canonical = value != null && !value.isUtc && isBlockTimestamp(bytes);
  }
  if (p != raw.length) {
    throw const FormatException(
      'Columnar v2: object column not fully consumed',
    );
  }
  return TypedColumnObject<DateTime>(
    name: name,
    kind: TypedColumnKind.dateTime,
    values: values,
  );
}

// Both 26-byte cells have already been bounds checked. Compare the first
// 14 bytes (through HH:) and next six (mm:ss.) independently.
bool _sameHour(ByteData data, int a, int b) =>
    data.getUint64(a - 20, Endian.host) ==
        data.getUint64(b - 20, Endian.host) &&
    data.getUint64(a - 26, Endian.host) == data.getUint64(b - 26, Endian.host);

bool _sameMinuteAndSecond(ByteData data, int a, int b) =>
    data.getUint32(a - 12, Endian.host) ==
        data.getUint32(b - 12, Endian.host) &&
    data.getUint16(a - 8, Endian.host) == data.getUint16(b - 8, Endian.host);

// Compare the fraction first so changing microseconds exit immediately.
bool _sameTimestamp(ByteData data, int a, int b) =>
    data.getUint64(a - 8, Endian.host) == data.getUint64(b - 8, Endian.host) &&
    data.getUint64(a - 16, Endian.host) ==
        data.getUint64(b - 16, Endian.host) &&
    data.getUint64(a - 24, Endian.host) ==
        data.getUint64(b - 24, Endian.host) &&
    data.getUint16(a - 26, Endian.host) == data.getUint16(b - 26, Endian.host);

TypedColumn _typedObjectColumnForKind(
  String name,
  TypedColumnKind kind,
  List<Object?> values,
) {
  return TypedColumnObject<Object>(
    name: name,
    kind: kind,
    values: values,
  );
}

TypedColumnKind _typedKindForOdbcType(OdbcType odbcType) {
  return switch (odbcType) {
    OdbcType.integer => TypedColumnKind.int32,
    OdbcType.bigInt => TypedColumnKind.int64,
    OdbcType.binary => TypedColumnKind.bytes,
    OdbcType.boolean => TypedColumnKind.bool_,
    OdbcType.float || OdbcType.doublePrecision => TypedColumnKind.float64,
    OdbcType.decimal || OdbcType.money => TypedColumnKind.decimal,
    OdbcType.date ||
    OdbcType.timestamp ||
    OdbcType.timestampWithTz ||
    OdbcType.datetimeOffset ||
    OdbcType.time =>
      TypedColumnKind.dateTime,
    _ => TypedColumnKind.string,
  };
}

// Preserve Unicode whitespace and case handling for non-ASCII input.
bool _parseBoolText(Uint8List bytes) {
  final value = decodeProtocolText(bytes);
  final text = value.toString().trim().toLowerCase();
  if (text == '0' || text == 'false') {
    return false;
  }
  if (text == '1' || text == 'true') {
    return true;
  }
  throw FormatException('Columnar v2: cannot parse bool cell "$value"');
}

/// Wire datetime cells are UTF-8 text (see [OdbcType] table); coerce to
/// [DateTime] for [TypedColumnObject].
DateTime? _coerceDateTimeCell(Object? value) {
  if (value == null) {
    return null;
  }
  if (value is DateTime) {
    return value;
  }
  if (value is Uint8List) {
    final fast = tryParseAsciiDateTime(value);
    if (fast != null) {
      return fast;
    }
  }
  if (value is LazyString) {
    final fast = tryParseAsciiDateTime(value.bytes);
    if (fast != null) {
      return fast;
    }
  }
  final text = value is String ? value : value.toString();
  final parsed = DateTime.tryParse(text);
  if (parsed != null) {
    return parsed;
  }
  // SQL Server often emits `YYYY-MM-DD HH:MM:SS` (space); ISO prefers `T`.
  final space = text.indexOf(' ');
  if (space > 0) {
    final withT = '${text.substring(0, space)}T${text.substring(space + 1)}';
    final normalized = DateTime.tryParse(withT);
    if (normalized != null) {
      return normalized;
    }
  }
  throw FormatException(
    'Columnar v2: cannot parse datetime cell "$text"',
  );
}

void fillColumnarRowsIntoRowBuffer({
  required int odbcType,
  required Uint8List raw,
  required int columnIndex,
  required List<List<dynamic>> rows,
}) {
  final odbc = OdbcType.fromDiscriminant(odbcType);
  final bd = ByteData.sublistView(raw);
  var p = 0;
  final rowCount = rows.length;
  for (var i = 0; i < rowCount; i++) {
    if (p >= raw.length) {
      throw const FormatException('Columnar v2: row cells truncated');
    }
    if (odbc == OdbcType.integer) {
      final n = raw[p++];
      if (n == 1) {
        rows[i][columnIndex] = null;
      } else {
        if (p + 4 > raw.length) {
          throw const FormatException('Columnar v2: int cell truncated');
        }
        rows[i][columnIndex] = bd.getInt32(p, _littleEndian);
        p += 4;
      }
    } else if (odbc == OdbcType.bigInt) {
      final n = raw[p++];
      if (n == 1) {
        rows[i][columnIndex] = null;
      } else {
        if (p + 8 > raw.length) {
          throw const FormatException('Columnar v2: bigint cell truncated');
        }
        rows[i][columnIndex] = bd.getInt64(p, _littleEndian);
        p += 8;
      }
    } else {
      final n = raw[p++];
      if (n == 1) {
        rows[i][columnIndex] = null;
      } else {
        if (p + 4 > raw.length) {
          throw const FormatException('Columnar v2: varchar len truncated');
        }
        final bl = bd.getUint32(p, _littleEndian);
        p += 4;
        if (p + bl > raw.length) {
          throw const FormatException('Columnar v2: varchar data truncated');
        }
        final bytes = Uint8List.sublistView(raw, p, p + bl);
        p += bl;
        rows[i][columnIndex] = decodeProtocolCell(bytes, odbcType);
      }
    }
  }
  if (p != raw.length) {
    throw const FormatException('Columnar v2: raw not fully consumed');
  }
}

bool _sameText(ByteData data, int a, int b, int size) {
  var x = a;
  var y = b;
  var len = size;
  while (len >= 8) {
    x -= 8;
    y -= 8;
    if (data.getUint64(x, Endian.host) != data.getUint64(y, Endian.host)) {
      return false;
    }
    len -= 8;
  }
  while (len-- > 0) {
    if (data.getUint8(--x) != data.getUint8(--y)) return false;
  }
  return true;
}

TypedColumnObject<bool> _decodeBooleans(
  String name,
  Uint8List raw,
  int rowCount,
) {
  final bd = ByteData.sublistView(raw);
  var p = 0;
  final values = List<bool?>.filled(rowCount, null);
  for (var i = 0; i < rowCount; i++) {
    if (p >= raw.length) {
      throw const FormatException('Columnar v2: bool column truncated');
    }
    if (raw[p++] == 1) continue;
    if (p + 4 > raw.length) {
      throw const FormatException('Columnar v2: bool len truncated');
    }
    final len = bd.getUint32(p, _littleEndian);
    p += 4;
    final end = p + len;
    if (end > raw.length) {
      throw const FormatException('Columnar v2: bool data truncated');
    }
    if (len == 1 && raw[p] <= 1) {
      values[i] = raw[p] == 1;
    } else if (len == 4 && bd.getUint32(p, _littleEndian) == 0x65757274) {
      values[i] = true; // ASCII true
    } else if (len == 5 &&
        raw[p] == 0x66 &&
        bd.getUint32(p + 1, _littleEndian) == 0x65736c61) {
      values[i] = false; // ASCII false
    } else {
      values[i] = tryParseAsciiBoolRange(raw, p, end) ??
          _parseBoolText(Uint8List.sublistView(raw, p, end));
    }
    p = end;
  }
  if (p != raw.length) {
    throw const FormatException(
      'Columnar v2: object column not fully consumed',
    );
  }
  return TypedColumnObject<bool>(
    name: name,
    kind: TypedColumnKind.bool_,
    values: values,
  );
}

// Compare only short, adjacent non-null labels. The previous cell stays
// inside this column's already validated payload, never across frames.
TypedColumnObject<String> _decodeStrings(
  String name,
  Uint8List raw,
  int rowCount,
) {
  const maxLabelBytes = 128;
  const decoder = Utf8Decoder(allowMalformed: true);
  final values = List<String?>.filled(rowCount, null);
  final bd = ByteData.sublistView(raw);
  var p = 0;
  var previousEnd = 0;
  var previousLength = -1;
  String? label;
  for (var i = 0; i < rowCount; i++) {
    if (p >= raw.length) {
      throw const FormatException('Columnar v2: object column truncated');
    }
    if (raw[p++] == 1) continue;
    if (p + 4 > raw.length) {
      throw const FormatException('Columnar v2: varchar len truncated');
    }
    final len = bd.getUint32(p, _littleEndian);
    p += 4;
    final end = p + len;
    if (end > raw.length) {
      throw const FormatException('Columnar v2: varchar data truncated');
    }
    if (len != previousLength ||
        len > maxLabelBytes ||
        !_sameText(bd, previousEnd, end, len)) {
      label = decoder.convert(raw, p, end);
      previousLength = len;
      previousEnd = end;
    }
    values[i] = label;
    p = end;
  }
  if (p != raw.length) {
    throw const FormatException(
      'Columnar v2: object column not fully consumed',
    );
  }
  return TypedColumnObject<String>(
    name: name,
    kind: TypedColumnKind.string,
    values: values,
  );
}
