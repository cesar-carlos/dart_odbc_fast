import 'dart:convert';
import 'dart:io';

import 'package:odbc_fast/infrastructure/native/bindings/odbc_bindings.dart';
import 'package:odbc_fast/infrastructure/native/bindings/odbc_native.dart';
import 'package:odbc_fast/odbc_fast.dart';

/// SQL Server to decoded result, with a separate split at the FFI boundary.
/// Use the same source with both package configs and matching release engines.
void main(List<String> args) {
  final dsn = Platform.environment['ODBC_TEST_DSN'] ??
      (throw StateError('Disposable SQL Server DSN required'));
  final native = OdbcNative();
  if (!native.init()) throw StateError('init');
  final id = native.connect(dsn);
  if (id <= 0) throw StateError('connect');
  final samples = <String, List<int>>{};
  try {
    if (!native.rawBindings.enableNativeTypes(id)) {
      throw StateError('nativeTypes');
    }
    for (final n in [512, 8192]) {
      final sql = 'WITH t AS (SELECT TOP ($n) CAST(ROW_NUMBER() OVER '
          '(ORDER BY (SELECT NULL)) AS int) AS i FROM sys.all_objects a '
          'CROSS JOIN sys.all_objects b) SELECT ';
      final base = DateTime(2024, 5, 6, 12);
      void measure(
        String key,
        String fields,
        List<Object?> Function(int) expected,
        ResultEncoding encoding,
      ) {
        final statement = '$sql$fields FROM t ORDER BY i';
        final name = '${key}_${encoding.name}_$n';
        final total = samples[name] = [];
        final fetch = samples['fetch_$name'] = [];
        final decode = samples['decode_$name'] = [];
        final reference = List.generate(n, (i) => expected(i + 1));
        for (var k = -5; k < (args.contains('--check') ? 1 : 15); k++) {
          if (args.contains('--paired')) {
            stdout.writeln('ready');
            if (stdin.readLineSync() != 'go') throw StateError('paired runner');
          }
          final timer = Stopwatch()..start();
          final frame = native.execQueryParams(
                id,
                statement,
                null,
                resultEncoding: encoding,
              ) ??
              (throw StateError('fetch $name'));
          final split = timer.elapsedMicroseconds;
          final typed = encoding.isColumnar
              ? BinaryProtocolParser.parseColumnarToTyped(frame)
              : null;
          final rowResult =
              encoding.isColumnar ? null : BinaryProtocolParser.parse(frame);
          timer.stop();
          final rows =
              typed == null ? rowResult!.rows : fromTypedColumnar(typed).rows;
          if (rows.length != n) throw StateError('count $name');
          for (var i = 0; i < n; i++) {
            final want = reference[i];
            if (rows[i].length != want.length) throw StateError('width $name');
            for (var j = 0; j < want.length; j++) {
              if (rows[i][j] != want[j]) {
                throw StateError(
                  'value $name $i $j: ${rows[i][j]} vs ${want[j]}',
                );
              }
            }
          }
          if (k >= 0) {
            total.add(timer.elapsedMicroseconds);
            fetch.add(split);
            decode.add(timer.elapsedMicroseconds - split);
          }
        }
      }

      if (Platform.environment['ODBC_BENCH_511'] == '1') {
        for (final enc in ResultEncoding.values) {
          measure(
            'seconds',
            'DATEADD(second,i,'
                "CAST('2024-05-06T12:00:00' AS datetime2(6))) AS dt",
            (i) => [base.add(Duration(seconds: i))],
            enc,
          );
        }
        for (final enc in [
          ResultEncoding.columnar,
          ResultEncoding.columnarCompressed,
        ]) {
          for (final grouped in [true, false]) {
            final fields = List.generate(
              4,
              (j) => "CAST(N'São Paulo - filial ' + "
                  "CAST(${grouped ? '(i-1)/64' : 'i'} AS nvarchar(10)) "
                  'AS nvarchar(40)) AS s$j',
            ).join(',');
            measure(
              grouped ? 'labels' : 'unique',
              fields,
              (i) => List.filled(
                4,
                'São Paulo - filial ${grouped ? (i - 1) ~/ 64 : i}',
              ),
              enc,
            );
          }
        }
        measure(
          'numbers',
          'i AS id, CAST(i+0.25 AS float) AS f, CAST(i%2 AS bit) AS b',
          (i) => [i, i + 0.25, i.isOdd],
          ResultEncoding.columnar,
        );
        for (final enc in [
          ResultEncoding.columnar,
          ResultEncoding.columnarCompressed,
        ]) {
          for (final count in [1, 4]) {
            final fields = List.generate(
              count,
              (j) => 'DATEADD(microsecond,i,'
                  "CAST('2024-05-06T12:00:00' AS datetime2(6))) AS dt$j",
            ).join(',');
            measure(
              'fraction$count',
              fields,
              (i) => List.filled(count, base.add(Duration(microseconds: i))),
              enc,
            );
          }
        }
        measure(
          'identical',
          "CAST('2024-05-06T12:00:00' AS datetime2(6)) AS dt",
          (_) => [base],
          ResultEncoding.columnar,
        );
        continue;
      }
      for (final enc in [
        ResultEncoding.columnar,
        ResultEncoding.columnarCompressed,
      ]) {
        measure(
          'numeric',
          'CAST(i+0.25 AS float) AS f, CAST(i%2 AS bit) AS b, '
              'CAST(i+0.5 AS real) AS r, CAST(1-i%2 AS bit) AS z',
          (i) => [i + 0.25, i.isOdd, i + 0.5, i.isEven],
          enc,
        );
        for (final entry in const {
          'accent': 'São Paulo, ação e café',
          'mixed': 'ação 🙂 1234567890',
          'ascii': 'order total 1234',
          'cjk': '你好世界東京日本語',
        }.entries) {
          if (enc == ResultEncoding.columnarCompressed &&
              entry.key != 'mixed') {
            continue;
          }
          final value = entry.value;
          final fields =
              List.generate(4, (j) => "CAST(N'$value' AS nvarchar(32)) AS s$j")
                  .join(',');
          measure(entry.key, fields, (_) => List.filled(4, value), enc);
        }
      }
      for (final enc in ResultEncoding.values) {
        measure(
          'fraction',
          'DATEADD(microsecond,i,'
              "CAST('2024-05-06T12:00:00' AS datetime2(6))) AS dt",
          (i) => [base.add(Duration(microseconds: i))],
          enc,
        );
      }
      measure(
        'identical',
        "CAST('2024-05-06T12:00:00' AS datetime2(6)) AS dt",
        (_) => [base],
        ResultEncoding.columnar,
      );
    }
  } finally {
    if (!native.disconnect(id)) {
      stderr.writeln('disconnect failed');
      exitCode = 1;
    }
  }
  stdout.writeln(jsonEncode(samples));
}
