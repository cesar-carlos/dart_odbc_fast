import 'dart:convert';
import 'dart:typed_data';

import 'package:odbc_fast/odbc_fast.dart';

const le = Endian.little;
Uint8List frame(bool columnar, List<String?> stamps) {
  final bytes = BytesBuilder();
  void u16(int v) =>
      bytes.add((ByteData(2)..setUint16(0, v, le)).buffer.asUint8List());
  void u32(int v) =>
      bytes.add((ByteData(4)..setUint32(0, v, le)).buffer.asUint8List());
  final rawSize = stamps.fold<int>(0, (size, x) => size + (x == null ? 1 : 31));
  u32(0x4f444243);
  u16(columnar ? 2 : 1);
  if (columnar) u16(0);
  u16(1);
  u32(stamps.length);
  if (columnar) bytes.addByte(0);
  u32(rawSize + (columnar ? 10 : 5));
  u16(6);
  u16(1);
  bytes.addByte(116);
  if (columnar) {
    bytes.addByte(0);
    u32(rawSize);
  }
  for (final s in stamps) {
    if (s == null) {
      bytes.addByte(1);
      continue;
    }
    bytes.addByte(0);
    u32(s.length);
    bytes.add(ascii.encode(s));
  }
  return bytes.takeBytes();
}

void main() {
  for (final count in [512, 4096]) {
    for (final repeat in [64, 1]) {
      final stamps = List.generate(count, (i) {
        if (i % 7 == 0) return null;
        final secs = i ~/ repeat;
        String pad(int v) => v.toString().padLeft(2, '0');
        return "2024-05-06 12:${pad(secs ~/ 60 % 60)}:${pad(secs % 60)}.${(123456 + secs).toString()}";
      });
      final expected =
          stamps.map((s) => s == null ? null : DateTime.parse(s)).toList();
      final row = frame(false, stamps);
      final col = frame(true, stamps);
      final samples = [<int>[], <int>[]];
      for (var i = -5; i < 15; i++) {
        for (var j = 0; j < 2; j++) {
          final path = (i + j) % 2;
          final t = Stopwatch()..start();
          final rows = path == 0 ? BinaryProtocolParser.parse(row).rows : null;
          final typed =
              path == 1 ? BinaryProtocolParser.parseColumnarToTyped(col) : null;
          t.stop();
          final values = typed?.column<TypedColumnObject<DateTime>>('t').values;
          if ((rows?.length ?? values?.length) != count)
            throw StateError('bad count');
          for (var r = 0; r < count; r++) {
            final actual = rows != null ? rows[r].single : values?[r];
            if (actual != expected[r]) throw StateError('mismatch at $r');
          }
          if (i >= 0) samples[path].add(t.elapsedMicroseconds);
        }
      }
      for (final list in samples) {
        list.sort();
        print(
          '$count run=$repeat ${identical(list, samples[0]) ? "rows" : "typed"} us: ${list[3]} ${list[7]} ${list[11]} n=${list.length} samples=${jsonEncode(list)}',
        );
      }
    }
  }
}
