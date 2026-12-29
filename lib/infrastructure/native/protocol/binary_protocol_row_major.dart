import 'dart:typed_data';

import 'package:odbc_fast/infrastructure/native/protocol/binary_protocol_cell_decode.dart';
import 'package:odbc_fast/infrastructure/native/protocol/binary_protocol_constants.dart';
import 'package:odbc_fast/infrastructure/native/protocol/binary_protocol_reader.dart';
import 'package:odbc_fast/infrastructure/native/protocol/binary_protocol_types.dart';
import 'package:odbc_fast/infrastructure/native/protocol/odbc_type.dart';

ParsedRowBuffer parseRowMajorV1(Uint8List data) {
  final reader = BinaryProtocolBufferReader(data);

  final readMagic = reader.readUint32();
  if (readMagic != BinaryProtocolConstants.magic) {
    throw FormatException(
      'Invalid magic number: 0x${readMagic.toRadixString(16)}',
    );
  }

  final version = reader.readUint16();
  if (version != BinaryProtocolConstants.protocolVersionRowMajor) {
    throw FormatException('Not a v1 buffer in parseRowMajorV1: $version');
  }

  final columnCount = reader.readUint16();
  final rowCount = reader.readUint32();
  reader.readUint32();

  if (columnCount > data.length || rowCount > data.length) {
    throw FormatException(
      'v1 buffer header oversized: rows=$rowCount, cols=$columnCount, '
      'buffer=${data.length}',
    );
  }
  if (columnCount > 0 && rowCount > data.length ~/ columnCount) {
    throw FormatException(
      'v1 buffer header inconsistent: rows=$rowCount, cols=$columnCount '
      'cannot fit in buffer=${data.length}',
    );
  }

  var temporal = false;
  List<ProtocolTextCache?>? labels;
  final columns = <ColumnMetadata>[];
  final columnTypes = List<OdbcType>.filled(columnCount, OdbcType.varchar);
  for (var i = 0; i < columnCount; i++) {
    final odbcType = reader.readUint16();
    final nameLen = reader.readUint16();
    final name = reader.readString(nameLen);
    columns.add(ColumnMetadata(name: name, odbcType: odbcType));
    final type = OdbcType.fromDiscriminant(odbcType);
    columnTypes[i] = type;
    if (type == OdbcType.timestamp || type == OdbcType.date) {
      temporal = true;
    } else if ((type == OdbcType.varchar || type == OdbcType.nVarchar) &&
        !binaryProtocolLazyStringsActive) {
      labels ??= List<ProtocolTextCache?>.filled(columnCount, null);
      labels[i] = ProtocolTextCache();
    }
  }

  // Retain only short, successfully decoded values in this frame.
  final previous =
      temporal ? List<(Uint8List, DateTime)?>.filled(columnCount, null) : null;
  final hours = temporal
      ? [
          for (final type in columnTypes)
            if (type == OdbcType.timestamp) TimestampHour() else null,
        ]
      : null;
  final rows = List<List<dynamic>>.generate(rowCount, (_) {
    final row = List<dynamic>.filled(columnCount, null);
    for (var c = 0; c < columnCount; c++) {
      final isNull = reader.readUint8();
      if (isNull != 1) {
        final cellLen = reader.readUint32();
        final type = columnTypes[c];
        // Decode fixed-width integers from the frame ByteData by offset so
        // we do not allocate a ByteData view per cell.
        if (type == OdbcType.integer && cellLen >= 4) {
          row[c] = reader.readInt32Le();
          if (cellLen > 4) {
            reader.skip(cellLen - 4);
          }
        } else if (type == OdbcType.bigInt && cellLen >= 8) {
          row[c] = reader.readInt64Le();
          if (cellLen > 8) {
            reader.skip(cellLen - 8);
          }
        } else {
          final label = labels?[c];
          if (label != null) {
            row[c] = reader.readText(cellLen, label);
            continue;
          }
          final cellBytes = reader.readBytes(cellLen);
          if (previous != null &&
              (type == OdbcType.timestamp || type == OdbcType.date) &&
              cellLen <= 32) {
            final last = previous[c];
            if (last != null) {
              final cached =
                  reuseTemporalCell(cellBytes, last.$1, last.$2, hours?[c]);
              if (cached != null) {
                row[c] = cached;
                continue;
              }
            }
            final value = decodeProtocolCell(cellBytes, columns[c].odbcType);
            if (value is DateTime) previous[c] = (cellBytes, value);
            row[c] = value;
          } else {
            row[c] = decodeProtocolCell(cellBytes, columns[c].odbcType);
          }
        }
      }
    }
    return row;
  });

  return ParsedRowBuffer(
    columns: columns,
    rows: rows,
    rowCount: rowCount,
    columnCount: columnCount,
  );
}
