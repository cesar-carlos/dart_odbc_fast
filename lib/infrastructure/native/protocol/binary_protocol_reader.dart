import 'dart:convert';
import 'dart:typed_data';

import 'package:odbc_fast/infrastructure/native/protocol/binary_protocol_cell_decode.dart';

const Endian binaryProtocolLittleEndian = Endian.little;

/// Internal buffer reader for parsing binary protocol data.
class BinaryProtocolBufferReader {
  BinaryProtocolBufferReader(this._data)
      : _byteData = ByteData.sublistView(_data);

  final Uint8List _data;
  final ByteData _byteData;
  int _offset = 0;

  int _take(int length) {
    final start = _offset;
    if (length < 0 || length > _data.length - start) {
      throw const FormatException('Truncated row-major buffer');
    }
    _offset += length;
    return start;
  }

  int readUint8() => _data[_take(1)];

  int readUint16() => _byteData.getUint16(_take(2), binaryProtocolLittleEndian);

  int readUint32() => _byteData.getUint32(_take(4), binaryProtocolLittleEndian);

  String readString(int length) =>
      utf8.decode(readBytes(length), allowMalformed: true);

  String readText(int length, ProtocolTextCache previous) {
    final start = _take(length);
    return previous.decode(_data, _byteData, start, _offset);
  }

  Uint8List readBytes(int length) {
    final start = _take(length);
    return Uint8List.sublistView(_data, start, _offset);
  }

  /// Reads a little-endian i32 from the current offset without allocating.
  int readInt32Le() => _byteData.getInt32(_take(4), binaryProtocolLittleEndian);

  /// Reads a little-endian i64 from the current offset without allocating.
  int readInt64Le() => _byteData.getInt64(_take(8), binaryProtocolLittleEndian);

  void skip(int length) {
    _take(length);
  }
}
