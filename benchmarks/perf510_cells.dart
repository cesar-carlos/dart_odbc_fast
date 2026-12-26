import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:odbc_fast/domain/entities/typed_columnar_result.dart';
import 'package:odbc_fast/infrastructure/native/protocol/binary_protocol_columnar.dart';

const Endian le = Endian.little;
Uint8List frame(int type, List<Uint8List?> cells) {
  final b = BytesBuilder();
  void u16(int x) =>
      b.add((ByteData(2)..setUint16(0, x, le)).buffer.asUint8List());
  void u32(int x) =>
      b.add((ByteData(4)..setUint32(0, x, le)).buffer.asUint8List());
  final len = cells.fold<int>(0, (s, v) => s + (v == null ? 1 : 5 + v.length));
  u32(0x4f444243);
  u16(2);
  u16(0);
  u16(1);
  u32(cells.length);
  b.addByte(0);
  u32(10 + len);
  u16(type);
  u16(1);
  b
    ..addByte(116)
    ..addByte(0);
  u32(len);
  for (final v in cells) {
    b.addByte(v == null ? 1 : 0);
    if (v != null) {
      u32(v.length);
      b.add(v);
    }
  }
  return b.takeBytes();
}

void main() => measureCells([parseColumnarV2ToTyped]);

/// Alternate parsers on the same frame when invoked by the paired runner.
void measureCells(
  List<TypedColumnarResult Function(Uint8List)> parsers, {
  bool reverse = false,
}) {
  final all = <String, Object>{};
  for (final n in [512, 8192]) {
    for (final kind in [
      'f64',
      'bit',
      'f64Text',
      'bitText',
      'sameSecond',
      'differentSeconds',
      'identical',
      'intText',
      if (Platform.environment['ODBC_BENCH_511'] == '1') ...[
        'labels',
        'unique',
        'minutes',
        'hours',
        'pairs',
      ],
    ]) {
      final stamps = kind == 'pairs' ||
          kind == 'minutes' ||
          kind == 'hours' ||
          kind == 'sameSecond' ||
          kind == 'differentSeconds' ||
          kind == 'identical';
      final type = stamps
          ? 6
          : kind.startsWith('f64')
              ? 15
              : kind.startsWith('bit')
                  ? 13
                  : 1;
      final expected = <Object?>[];
      final input = frame(
        type,
        List.generate(n, (i) {
          if (i % 7 == 0) {
            expected.add(null);
            return null;
          }
          if (type == 15) {
            final x = i + 0.25;
            expected.add(x);
            if (kind == 'f64Text') return ascii.encode(x.toString());
            return Uint8List(9)
              ..[0] = 255
              ..buffer.asByteData().setFloat64(1, x, le);
          }
          if (type == 13) {
            expected.add(i.isOdd);
            return kind == 'bit'
                ? Uint8List.fromList([i % 2])
                : ascii.encode(i.isOdd ? 'true' : 'false');
          }
          if (stamps) {
            final dt = DateTime(
              2024,
              5,
              6,
              kind == 'pairs'
                  ? 12 + i ~/ 2
                  : kind == 'hours'
                      ? i + 12
                      : 12,
              kind == 'minutes' ? i : 0,
              kind == 'pairs'
                  ? i % 2
                  : kind == 'differentSeconds'
                      ? i
                      : 0,
              0,
              kind == 'identical' ? 123456 : 123456 + i,
            );
            expected.add(dt);
            return ascii.encode(dt.toIso8601String().replaceAll('T', ' '));
          }
          if (kind == 'labels' || kind == 'unique') {
            final text = 'São Paulo - filial ${kind == 'labels' ? i ~/ 64 : i}';
            expected.add(text);
            return utf8.encode(text);
          }
          expected.add('label$i');
          return ascii.encode('label$i');
        }),
      );
      final samples = List.generate(parsers.length, (_) => <double>[]);
      final repeat = stamps ? 1 : (32768 ~/ n);
      final iterations = stamps ? 21 : 35;
      for (var k = -6; k < iterations; k++) {
        for (var j = 0; j < parsers.length; j++) {
          final variant = (k + j + (reverse ? 1 : 0)) % parsers.length;
          final parse = parsers[variant];
          final output = List<TypedColumnarResult?>.filled(repeat, null);
          final t = Stopwatch()..start();
          for (var z = 0; z < repeat; z++) {
            output[z] = parse(input);
          }
          t.stop();
          for (final o in output) {
            final c = o!.columns.single;
            if (c.length != n || o.rowCount != n || c.name != 't') {
              throw StateError('metadata');
            }
            for (var r = 0; r < n; r++) {
              final Object? value = c.isNullAt(r)
                  ? null
                  : c is TypedColumnFloat64
                      ? c.values[r]
                      : (c as TypedColumnObject).values[r];
              if (value != expected[r] || value is DateTime && value.isUtc) {
                throw StateError('mismatch $kind $n $r');
              }
            }
          }
          if (k >= 0) {
            samples[variant].add(t.elapsedTicks * 1e6 / t.frequency / repeat);
          }
        }
      }
      all['${kind}_$n'] = parsers.length == 1 ? samples.single : samples;
    }
  }
  stdout.writeln(jsonEncode(all));
}
