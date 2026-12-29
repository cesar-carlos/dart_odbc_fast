import 'dart:convert';
import 'dart:typed_data';

import 'package:odbc_fast/infrastructure/native/protocol/lazy_string.dart';
import 'package:odbc_fast/infrastructure/native/protocol/odbc_type.dart';
import 'package:odbc_fast/infrastructure/native/protocol/protocol_ascii_parse.dart';
import 'package:odbc_fast/infrastructure/native/protocol/protocol_byte_accumulator.dart';

// Reuse only a successful parse from this column and frame. Preserve the
// local offset selected by Dart for that second, even before the epoch.
DateTime? reuseTemporalCell(
  Uint8List bytes,
  Uint8List previous,
  DateTime time, [
  TimestampHour? hour,
]) {
  if (bytes.length != previous.length || bytes.length > 32) return null;
  for (var i = 0; i < bytes.length; i++) {
    if (bytes[i] == previous[i]) continue;
    if (i < 14) {
      hour?.reset();
      return null;
    }
    if (time.isUtc || !isBlockTimestamp(bytes)) return null;
    if (i < 20) return hour?.reuse(bytes, previous, time);
    final micros = blockMicroseconds(bytes);
    final oldMicros = blockMicroseconds(previous);
    if (micros == null || oldMicros == null) return null;
    return DateTime.fromMicrosecondsSinceEpoch(
      time.microsecondsSinceEpoch - oldMicros + micros,
    );
  }
  return DateTime.fromMicrosecondsSinceEpoch(
    time.microsecondsSinceEpoch,
    isUtc: time.isUtc,
  );
}

/// Active lazy-string mode for the current parse call.
bool binaryProtocolLazyStringsActive = false;

void setBinaryProtocolLazyStrings({required bool active}) {
  binaryProtocolLazyStringsActive = active;
}

void setNullBitmapBit(Uint8List bitmap, int row) {
  final byteIndex = row >> 3;
  final bit = 1 << (row & 0x7);
  bitmap[byteIndex] |= bit;
}

/// Converts binary cell data to a Dart value based on the protocol
/// discriminant.
Object? decodeProtocolCell(Uint8List data, int odbcType) {
  final type = OdbcType.fromDiscriminant(odbcType);
  if (type == OdbcType.binary) {
    ProtocolByteAccumulator.protectBacking(data);
    return data;
  }
  if (type == OdbcType.integer) {
    if (data.length >= 4) {
      return readInt32Le(data);
    }
    return decodeProtocolText(data);
  }
  if (type == OdbcType.bigInt) {
    if (data.length >= 8) {
      return readInt64Le(data);
    }
    return decodeProtocolText(data);
  }
  if (type == OdbcType.float || type == OdbcType.doublePrecision) {
    if (data.length == 9 && data[0] == 0xff) {
      return ByteData.sublistView(data).getFloat64(1, Endian.little);
    }
    // Dual-support: prefer ASCII float text (incl. "Infinity"/"NaN"), then
    // 8-byte LE IEEE-754 from native cell_reader / block_fetch.
    final parsed = tryParseAsciiFloat64(data);
    if (parsed != null) {
      return parsed;
    }
    if (data.length == 8) {
      return ByteData.sublistView(data).getFloat64(0, Endian.little);
    }
    return decodeProtocolText(data);
  }
  if (type == OdbcType.boolean) {
    // Dual-support: single 0/1 byte or ASCII bool text.
    if (data.length == 1 && (data[0] == 0 || data[0] == 1)) {
      return data[0] == 1;
    }
    final parsed = tryParseAsciiBool(data);
    if (parsed != null) {
      return parsed;
    }
    return decodeProtocolText(data);
  }
  if (type == OdbcType.smallInt) {
    final parsed = tryParseAsciiInt(data);
    if (parsed != null) {
      return parsed;
    }
    return decodeProtocolText(data);
  }
  if (type == OdbcType.date ||
      type == OdbcType.timestamp ||
      type == OdbcType.timestampWithTz ||
      type == OdbcType.datetimeOffset ||
      type == OdbcType.time) {
    final parsed = tryParseAsciiDateTime(data);
    if (parsed != null) {
      return parsed;
    }
    return decodeProtocolText(data);
  }
  return decodeProtocolText(data);
}

/// Little-endian i32 without allocating a [ByteData] view.
int readInt32Le(Uint8List data, [int offset = 0]) {
  final v = data[offset] |
      (data[offset + 1] << 8) |
      (data[offset + 2] << 16) |
      (data[offset + 3] << 24);
  return v.toSigned(32);
}

/// Little-endian i64 without allocating a [ByteData] view.
int readInt64Le(Uint8List data, [int offset = 0]) {
  final lo = data[offset] |
      (data[offset + 1] << 8) |
      (data[offset + 2] << 16) |
      (data[offset + 3] << 24);
  final hi = data[offset + 4] |
      (data[offset + 5] << 8) |
      (data[offset + 6] << 16) |
      (data[offset + 7] << 24);
  return (hi.toSigned(32) << 32) | (lo & 0xFFFFFFFF);
}

Object decodeProtocolText(Uint8List data) {
  if (binaryProtocolLazyStringsActive) {
    // Shares [data]'s backing store; the parent frame must stay alive until
    // lazy cells are consumed or decoded.
    return LazyString(data);
  }
  if (isAsciiBytes(data)) {
    return String.fromCharCodes(data);
  }
  return utf8.decode(data, allowMalformed: true);
}

/// Per-column cache for dense runs of local SQL timestamps. Only interpolate
/// when the entire wall-clock hour has normal boundaries in the current zone.
/// Fall back to the Dart constructor for gaps, partial hours and other formats.
final class TimestampHour {
  // Avoid paying for two boundary conversions in sparse series.
  static const _warmup = 6;
  int _remaining = _warmup;
  DateTime? _key;
  int? _start;

  void reset() {
    _remaining = _warmup;
  }

  DateTime? reuse(Uint8List bytes, Uint8List previous, DateTime time) {
    if (_remaining > 0) {
      _remaining--;
      return null;
    }
    if (!isBlockTimestamp(previous)) return null;
    final minute = readAsciiPair(bytes, 14);
    final second = readAsciiPair(bytes, 17);
    final fraction = blockMicroseconds(bytes);
    if (minute == null ||
        minute >= 60 ||
        second == null ||
        second >= 60 ||
        fraction == null) {
      return null;
    }
    if (!identical(_key, time)) {
      _key = time;
      _start = null;
      final century = readAsciiPair(bytes, 0);
      final year = readAsciiPair(bytes, 2);
      final month = readAsciiPair(bytes, 5);
      final day = readAsciiPair(bytes, 8);
      final hour = readAsciiPair(bytes, 11);
      if (century == null ||
          century < 19 ||
          year == null ||
          month == null ||
          day == null ||
          hour == null) {
        return null;
      }
      final y = century * 100 + year;
      final start = DateTime(y, month, day, hour);
      final end = DateTime(y, month, day, hour, 59, 59);
      if (start.year != y ||
          start.month != month ||
          start.day != day ||
          start.hour != hour ||
          start.minute != 0 ||
          start.second != 0 ||
          end.microsecondsSinceEpoch - start.microsecondsSinceEpoch !=
              (Duration.secondsPerHour - 1) * Duration.microsecondsPerSecond) {
        return null;
      }
      _start = start.microsecondsSinceEpoch;
    }
    final origin = _start;
    if (origin == null) return null;
    return DateTime.fromMicrosecondsSinceEpoch(
      origin +
          (minute * 60 + second) * Duration.microsecondsPerSecond +
          fraction,
    );
  }
}

/// Compare equal-length slices ending at byte offsets [a] and [b].
bool sameProtocolText(ByteData data, int a, int b, int size) {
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

/// Reuse at most one short eager label per column within a single frame.
/// Byte positions refer to the validated range in the same buffer.
final class ProtocolTextCache {
  static const _maxLabelBytes = 128;
  static const _decoder = Utf8Decoder(allowMalformed: true);
  int _lastEnd = 0;
  int _lastLength = -1;
  String _lastValue = '';

  String decode(Uint8List data, ByteData bytes, int start, int end) {
    final length = end - start;
    if (length == _lastLength &&
        sameProtocolText(bytes, _lastEnd, end, length)) {
      return _lastValue;
    }
    final value = _isAscii(bytes, start, end)
        ? String.fromCharCodes(data, start, end)
        : _decoder.convert(Uint8List.sublistView(data, start, end));
    if (length <= _maxLabelBytes) {
      _lastEnd = end;
      _lastLength = length;
      _lastValue = value;
    }
    return value;
  }

  bool _isAscii(ByteData bytes, int start, int end) {
    const highBits = (0x80808080 << 32) | 0x80808080;
    var i = start;
    for (; i + 8 <= end; i += 8) {
      if (bytes.getUint64(i, Endian.host) & highBits != 0) {
        return false;
      }
    }
    for (; i < end; i++) {
      if (bytes.getUint8(i) > 127) return false;
    }
    return true;
  }
}
