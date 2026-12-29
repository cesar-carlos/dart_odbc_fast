import 'dart:convert';
import 'dart:typed_data';

import 'package:odbc_fast/infrastructure/native/protocol/binary_protocol_cell_decode.dart';
import 'package:odbc_fast/infrastructure/native/protocol/binary_protocol_row_major.dart'
    as candidate;
import 'package:odbc_fast/infrastructure/native/protocol/binary_protocol_types.dart';
import 'package:odbc_fast/infrastructure/native/protocol/bulk_insert_builder.dart';

/// Alternate both revisions in one AOT process. Validate all retained results
/// outside the timer, including the runs that warm up the allocator.
void bench<T>(
  String name,
  int repeat,
  List<T Function()> funcs,
  void Function(T) check,
) {
  for (final f in funcs) {
    check(f());
  }
  for (var reverse = 0; reverse < 2; reverse++) {
    for (var k = -6; k < 35; k++) {
      final times = [0.0, 0.0];
      for (var j = 0; j < 2; j++) {
        final ix = (k + reverse + j) % 2;
        final f = funcs[ix];
        final outputs = List<T?>.filled(repeat, null);
        final t = Stopwatch()..start();
        for (var i = 0; i < repeat; i++) {
          outputs[i] = f();
        }
        t.stop();
        times[ix] = t.elapsedTicks * 1e6 / t.frequency / repeat;
        for (final out in outputs) {
          check(out as T);
        }
      }
      if (k >= 0) print('$name,$reverse,${times[0]},${times[1]}');
    }
  }
}

String label(String kind, int i, int c) {
  final code =
      (kind == 'labels' || kind == 'mixed' || kind == 'legacy') ? i ~/ 64 : i;
  return switch (kind) {
    'short' => 'x$code',
    'ascii' => 'customer-$c-$code',
    'long' => "$c-${'a' * 150}-São-$code",
    _ => 'São Paulo - setor $c filial $code',
  };
}

typedef Parser = ParsedRowBuffer Function(Uint8List);
typedef Builder = Uint8List Function() Function(List<String>, List<bool>, bool);

void rows(int n, String kind, Parser beforeParser) {
  final w = BytesBuilder(copy: false);
  void u16(int x) =>
      w.add((ByteData(2)..setUint16(0, x, Endian.little)).buffer.asUint8List());
  void u32(int x) =>
      w.add((ByteData(4)..setUint32(0, x, Endian.little)).buffer.asUint8List());
  // Four columns, interleaved NULLs and a deliberately unaligned frame.
  final types = switch (kind) {
    'ints' => [2, 2, 2, 2],
    'mixed' => [2, 1, 8, 2],
    _ => [1, 8, 1, 8]
  };
  u32(0x4f444243);
  u16(1);
  u16(4);
  u32(n);
  u32(0);
  for (var c = 0; c < 4; c++) {
    u16(types[c]);
    u16(1);
    w.addByte(97 + c);
  }
  final expected = List.generate(
    n,
    (r) => List<Object?>.generate(4, (c) {
      if ((r + c) % 7 == 0) {
        w.addByte(1);
        return null;
      }
      w.addByte(0);
      if (types[c] == 2) {
        u32(4);
        u32(r + c);
        return r + c;
      }
      final value = label(kind, r, c);
      final raw = utf8.encode(value);
      u32(raw.length);
      w.add(raw);
      return value;
    }),
  );
  final bytes = w.takeBytes();
  ByteData.sublistView(bytes).setUint32(12, bytes.length - 16, Endian.little);
  final outer = Uint8List(bytes.length + 13)
    ..setRange(9, 9 + bytes.length, bytes);
  final frame = Uint8List.sublistView(outer, 9, 9 + bytes.length);
  void verify(ParsedRowBuffer p) {
    if (p.rowCount != n ||
        p.columns.length != 4 ||
        p.columnNames.join() != 'abcd') {
      throw StateError('shape');
    }
    for (var r = 0; r < n; r++) {
      for (var c = 0; c < 4; c++) {
        final v = p.rows[r][c];
        if (v != expected[r][c]) throw StateError('$kind-$n-$r-$c: $v');
      }
    }
  }

  bench<ParsedRowBuffer>(
    'read_${kind}_$n',
    (2048 ~/ n).clamp(1, 128),
    [() => beforeParser(frame), () => candidate.parseRowMajorV1(frame)],
    verify,
  );
  setBinaryProtocolLazyStrings(active: true);
  try {
    final a = beforeParser(frame);
    final b = candidate.parseRowMajorV1(frame);
    for (var r = 0; r < n; r++) {
      for (var c = 0; c < 4; c++) {
        if (a.rows[r][c].runtimeType != b.rows[r][c].runtimeType ||
            b.rows[r][c].toString() != expected[r][c].toString()) {
          throw StateError('lazy');
        }
      }
    }
  } finally {
    setBinaryProtocolLazyStrings(active: false);
  }
}

Uint8List Function() prepare(
  List<String> values,
  List<bool> mask,
  bool legacy,
) {
  final builder = BulkInsertBuilder()
    ..table('t')
    ..addColumnText(
      'text_value',
      values,
      nullable: true,
      maxLen: 256,
      isNull: mask,
    );
  return () => builder.build(
        version: legacy ? BulkPayloadVersion.legacy : BulkPayloadVersion.v2,
      );
}

void bulk(int n, String kind, Builder beforeBuilder) {
  final values = List.generate(n, (i) => label(kind, i, 0));
  final mask = List.generate(n, (i) => i % 7 == 0);
  final before = beforeBuilder(values, mask, kind == 'legacy');
  final after = prepare(values, mask, kind == 'legacy');
  final expected = before();
  void verify(Uint8List actual) {
    if (actual.length != expected.length) throw StateError('length');
    for (var i = 0; i < actual.length; i++) {
      if (actual[i] != expected[i]) throw StateError('byte $i');
    }
  }

  bench<Uint8List>(
    'bulk_${kind}_$n',
    (2048 ~/ n).clamp(1, 128),
    [before, after],
    verify,
  );
}

void measure(Parser beforeParser, Builder beforeBuilder) {
  for (final n in [8, 512, 8192]) {
    for (final kind in [
      'labels',
      'unique',
      'mixed',
      'ascii',
      'short',
      'ints',
      'long',
    ]) {
      rows(n, kind, beforeParser);
    }
    for (final kind in ['labels', 'unique', 'ascii', 'legacy']) {
      bulk(n, kind, beforeBuilder);
    }
  }
}
