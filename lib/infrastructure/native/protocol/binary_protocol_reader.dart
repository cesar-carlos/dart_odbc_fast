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

  int readUint8() => _data[_offset++];

  int readUint16() {
    final value = _byteData.getUint16(_offset, binaryProtocolLittleEndian);
    _offset += 2;
    return value;
  }

  int readUint32() {
    final value = _byteData.getUint32(_offset, binaryProtocolLittleEndian);
    _offset += 4;
    return value;
  }

  String readString(int length) {
    final bytes = Uint8List.sublistView(_data, _offset, _offset + length);
    _offset += length;
    return utf8.decode(bytes, allowMalformed: true);
  }

  String readText(int length, ProtocolTextCache previous) {
    final start = _offset;
    final end = start + length;
    if (end > _data.length) {
      throw const FormatException('Truncated row-major text cell');
    }
    _offset = end;
    return previous.decode(_data, _byteData, start, end);
  }

  Uint8List readBytes(int length) {
    final bytes = Uint8List.sublistView(_data, _offset, _offset + length);
    _offset += length;
    return bytes;
  }

  /// Reads a little-endian i32 from the current offset without allocating.
  int readInt32Le() {
    final value = _byteData.getInt32(_offset, binaryProtocolLittleEndian);
    _offset += 4;
    return value;
  }

  /// Reads a little-endian i64 from the current offset without allocating.
  int readInt64Le() {
    final value = _byteData.getInt64(_offset, binaryProtocolLittleEndian);
    _offset += 8;
    return value;
  }

  void skip(int length) {
    _offset += length;
  }
}
