import 'dart:convert';
import 'dart:typed_data';

/// Returns true when every byte is ASCII (≤ 0x7F).
bool isAsciiBytes(Uint8List data) {
  if (data.length >= 64) return data[0] < 128 && _isAsciiBlock(data);
  for (var i = 0; i < data.length; i++) {
    if (data[i] > 0x7F) {
      return false;
    }
  }
  return true;
}

bool _isAsciiBlock(Uint8List data) {
  final words = ByteData.sublistView(data);
  var i = 0;
  for (; i <= data.length - 4; i += 4) {
    if ((words.getUint32(i, Endian.host) & 0x80808080) != 0) return false;
  }
  for (; i < data.length; i++) {
    if (data[i] > 127) return false;
  }
  return true;
}

/// Parses UTF-8 float text without allocating a [String] on the ASCII path.
///
/// Falls back to `utf8.decode` + [double.tryParse] for non-ASCII or formats
/// the fast path does not cover. Returns null when parsing fails.
double? tryParseAsciiFloat64(Uint8List data) {
  if (data.isEmpty) {
    return null;
  }
  if (!isAsciiBytes(data)) {
    final text = utf8.decode(data, allowMalformed: true);
    return double.tryParse(text);
  }
  // Trim ASCII whitespace.
  var start = 0;
  var end = data.length;
  while (start < end && _isAsciiSpace(data[start])) {
    start++;
  }
  while (end > start && _isAsciiSpace(data[end - 1])) {
    end--;
  }
  if (start >= end) {
    return null;
  }
  final special = _tryParseAsciiFloatSpecial(data, start, end);
  if (special != null) {
    return special;
  }
  // Delegate to double.tryParse on a temporary Latin-1/ASCII string without
  // UTF-8 scanning — fromCharCodes is cheaper than utf8.decode for ASCII.
  return double.tryParse(
    String.fromCharCodes(data, start, end),
  );
}

double? _tryParseAsciiFloatSpecial(Uint8List data, int start, int end) {
  final len = end - start;
  if (len == 3 || len == 4) {
    final s = String.fromCharCodes(data, start, end).toLowerCase();
    if (s == 'nan') {
      return double.nan;
    }
    if (s == 'inf' || s == '+inf') {
      return double.infinity;
    }
    if (s == '-inf') {
      return double.negativeInfinity;
    }
  }
  return null;
}

bool _isAsciiSpace(int b) => b == 0x20 || b == 0x09 || b == 0x0a || b == 0x0d;

/// Parses wire bool text (`0`/`1`/`true`/`false`) from bytes when possible.
bool? tryParseAsciiBool(Uint8List data) =>
    tryParseAsciiBoolRange(data, 0, data.length);

bool? tryParseAsciiBoolRange(Uint8List data, int from, int to) {
  var start = from;
  var end = to;
  while (start < end && _isAsciiSpace(data[start])) {
    start++;
  }
  while (end > start && _isAsciiSpace(data[end - 1])) {
    end--;
  }
  final len = end - start;
  if (len == 1) {
    final c = data[start];
    if (c == 0x30) {
      return false; // '0'
    }
    if (c == 0x31) {
      return true; // '1'
    }
  }
  if (len == 4) {
    // true
    if (data[start] == 0x74 || data[start] == 0x54) {
      final a = data[start + 1] | 0x20;
      final b = data[start + 2] | 0x20;
      final c = data[start + 3] | 0x20;
      if (a == 0x72 && b == 0x75 && c == 0x65) {
        return true;
      }
    }
  }
  if (len == 5) {
    // false
    if (data[start] == 0x66 || data[start] == 0x46) {
      final a = data[start + 1] | 0x20;
      final b = data[start + 2] | 0x20;
      final c = data[start + 3] | 0x20;
      final d = data[start + 4] | 0x20;
      if (a == 0x61 && b == 0x6c && c == 0x73 && d == 0x65) {
        return false;
      }
    }
  }
  return null;
}

/// Parses a short ASCII integer (SMALLINT / textual int) without a String
/// when possible. Returns null on failure.
int? tryParseAsciiInt(Uint8List data) {
  if (data.isEmpty || !isAsciiBytes(data)) {
    return null;
  }
  var start = 0;
  var end = data.length;
  while (start < end && _isAsciiSpace(data[start])) {
    start++;
  }
  while (end > start && _isAsciiSpace(data[end - 1])) {
    end--;
  }
  if (start >= end) {
    return null;
  }
  var i = start;
  var negative = false;
  if (data[i] == 0x2d) {
    // '-'
    negative = true;
    i++;
    if (i >= end) {
      return null;
    }
  } else if (data[i] == 0x2b) {
    // '+'
    i++;
    if (i >= end) {
      return null;
    }
  }
  // At most 18 decimal digits always fit. Let the VM check longer
  // magnitudes, including the asymmetric signed minimum, without wrapping.
  if (end - i > 18) {
    return int.tryParse(String.fromCharCodes(data, start, end), radix: 10);
  }
  var value = 0;
  for (; i < end; i++) {
    final c = data[i];
    if (c < 0x30 || c > 0x39) {
      return null;
    }
    value = value * 10 + (c - 0x30);
  }
  return negative ? -value : value;
}

// Canonical SQL_TIMESTAMP layout from format_timestamp_into.
bool isBlockTimestamp(Uint8List data) =>
    data.length == 26 &&
    data[4] == 0x2d &&
    data[7] == 0x2d &&
    data[10] == 0x20 &&
    data[13] == 0x3a &&
    data[16] == 0x3a &&
    data[19] == 0x2e;

// Callers check the full block length before reading any fixed offset.
int? readAsciiPair(Uint8List b, int i) {
  final x = b[i] - 48;
  final y = b[i + 1] - 48;
  if (x < 0 || x > 9 || y < 0 || y > 9) return null;
  return 10 * x + y;
}

int? blockMicroseconds(Uint8List data) => _readAsciiDigits(data, 20, 6);

/// Fast-path parse for common SQL / ISO datetime ASCII forms.
///
/// Accepts `YYYY-MM-DD`, `YYYY-MM-DD[ T]HH:MM:SS[.fraction]`, and optional
/// trailing `Z`. Returns null when the pattern does not match (caller falls
/// back to [DateTime.tryParse]).
DateTime? tryParseAsciiDateTime(Uint8List data) {
  // The block cursor emits this exact shape for SQL_TIMESTAMP. Parse its
  // digits directly; other driver representations retain the ISO parser.
  if (isBlockTimestamp(data)) {
    final year = _readAsciiDigits(data, 0, 4);
    final month = readAsciiPair(data, 5);
    final day = readAsciiPair(data, 8);
    final hour = readAsciiPair(data, 11);
    final minute = readAsciiPair(data, 14);
    final second = readAsciiPair(data, 17);
    final fraction = blockMicroseconds(data);
    if (year != null &&
        month != null &&
        day != null &&
        hour != null &&
        minute != null &&
        second != null &&
        fraction != null) {
      return DateTime(
        year,
        month,
        day,
        hour,
        minute,
        second,
        fraction ~/ 1000,
        fraction % 1000,
      );
    }
  }
  if (data.isEmpty || !isAsciiBytes(data)) {
    return null;
  }
  var start = 0;
  var end = data.length;
  while (start < end && _isAsciiSpace(data[start])) {
    start++;
  }
  while (end > start && _isAsciiSpace(data[end - 1])) {
    end--;
  }
  final len = end - start;
  if (len < 10) {
    return null;
  }
  // Normalize space separator to 'T' via fromCharCodes for tryParse when
  // the shape looks like a datetime; for pure date use direct fields.
  if (!_looksLikeAsciiDatePrefix(data, start)) {
    return null;
  }
  if (len == 10) {
    final y = _readAsciiDigits(data, start, 4);
    final mo = _readAsciiDigits(data, start + 5, 2);
    final d = _readAsciiDigits(data, start + 8, 2);
    if (y == null || mo == null || d == null) {
      return null;
    }
    if (data[start + 4] != 0x2d || data[start + 7] != 0x2d) {
      return null;
    }
    return DateTime(y, mo, d);
  }
  // Build the string without allocating a List<int> intermediate buffer.
  // When the separator at position 10 is a space, split around it; otherwise
  // convert the slice directly. DateTime.tryParse accepts ISO-8601 with 'T'.
  if (data[start + 10] == 0x20) {
    return DateTime.tryParse(
      '${String.fromCharCodes(data, start, start + 10)}'
      'T'
      '${String.fromCharCodes(data, start + 11, start + len)}',
    );
  }
  return DateTime.tryParse(String.fromCharCodes(data, start, start + len));
}

bool _looksLikeAsciiDatePrefix(Uint8List data, int start) {
  for (var i = 0; i < 4; i++) {
    final c = data[start + i];
    if (c < 0x30 || c > 0x39) {
      return false;
    }
  }
  return data[start + 4] == 0x2d;
}

int? _readAsciiDigits(Uint8List data, int offset, int count) {
  var v = 0;
  for (var i = 0; i < count; i++) {
    final c = data[offset + i];
    if (c < 0x30 || c > 0x39) {
      return null;
    }
    v = v * 10 + (c - 0x30);
  }
  return v;
}
