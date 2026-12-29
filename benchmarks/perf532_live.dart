import 'dart:convert';
import 'dart:io';

import 'package:odbc_fast/infrastructure/native/bindings/odbc_native.dart';
import 'package:odbc_fast/odbc_fast.dart';

/// Read-only fixtures. No application tables, schema changes or DSN defaults.
String _query(String engine, int count, bool numbers) {
  final from = engine == 'oracle' ? ' FROM dual' : '';
  final digits = List.generate(10, (i) => 'SELECT $i$from').join(' UNION ALL ');
  const i = '(a.n + 10*b.n + 100*c.n + 1000*d.n)';
  const text = "'Warehouse central delivery zone'";
  final fields = numbers
      ? 'i AS v0, i AS v1, i AS v2, i AS v3'
      : '$text AS v0, $text AS v1, $text AS v2, $text AS v3';
  return 'WITH digits(n) AS ($digits), seq(i) AS '
      '(SELECT $i FROM digits a CROSS JOIN digits b '
      'CROSS JOIN digits c CROSS JOIN digits d) '
      'SELECT $fields FROM seq WHERE i < $count ORDER BY i';
}

void main() {
  final engine = Platform.environment['ODBC_BENCH_DB']!;
  final native = OdbcNative();
  if (!native.init()) throw StateError('Native initialization failed');
  final dsn = Platform.environment['ODBC_TEST_DSN']!;
  final rotate = Platform.environment['ODBC_BENCH_ROTATE'] == '1';
  var id = native.connect(dsn);
  if (id <= 0) throw StateError('Connection failed for $engine');
  final samples = <String, List<double>>{};
  late final bool disconnected;
  try {
    for (final n in [512, 8192]) {
      for (final mode in ['labels', 'integers', 'compressed']) {
        final integers = mode == 'integers';
        final compressed = mode == 'compressed';
        final sql = _query(engine, n, integers);
        final key = '${mode}_$n';
        final elapsed = samples[key] = [];
        final decode = samples['decode_$key'] = [];
        for (var k = -5; k < 15; k++) {
          stdout.writeln('ready');
          if (stdin.readLineSync() != 'go') {
            throw StateError('Expected paired runner');
          }
          // Optional control for connection-dependent fetch times. Reopen
          // outside the timer and warm the new session with the same query.
          if (rotate && k >= 0 && k % 3 == 0) {
            if (!native.disconnect(id)) throw StateError('Disconnect failed');
            id = native.connect(dsn);
            if (id <= 0) throw StateError('Reconnect failed');
            final warm = native.execQueryParams(
              id,
              sql,
              null,
              resultEncoding: compressed
                  ? ResultEncoding.columnarCompressed
                  : ResultEncoding.rowMajor,
            );
            if (warm == null ||
                BinaryProtocolParser.parse(warm).rowCount != n) {
              throw StateError('Session warmup failed');
            }
          }
          final clock = Stopwatch()..start();
          final data = native.execQueryParams(
            id,
            sql,
            null,
            resultEncoding: compressed
                ? ResultEncoding.columnarCompressed
                : ResultEncoding.rowMajor,
          );
          if (data == null) throw StateError('Fetch failed for $engine $key');
          final split = clock.elapsedTicks;
          final rows = BinaryProtocolParser.parse(data).rows;
          clock.stop();
          if (rows.length != n) throw StateError('Row count for $engine $key');
          for (var i = 0; i < n; i++) {
            final expected =
                integers ? '$i' : 'Warehouse central delivery zone';
            if (rows[i].length != 4 ||
                rows[i].any((v) => v.toString() != expected)) {
              throw StateError('Unexpected value for $engine $key at row $i');
            }
          }
          if (k >= 0) {
            elapsed.add(clock.elapsedTicks * 1e6 / clock.frequency);
            decode.add((clock.elapsedTicks - split) * 1e6 / clock.frequency);
          }
        }
      }
    }
    if (engine == 'mssql') _measureOutputs(native, id, samples);
  } finally {
    disconnected = id <= 0 || native.disconnect(id);
  }
  if (!disconnected) throw StateError('Disconnect failed');
  stdout.writeln(jsonEncode(samples));
}

/// SQL Server local procedures are private to each paired connection.
void _measureOutputs(
  OdbcNative native,
  int id,
  Map<String, List<double>> samples,
) {
  final params = serializeDirectedParams([
    const DirectedParam(
      value: 0,
      type: SqlDataType.int32,
      direction: ParamDirection.output,
    ),
  ]);
  const count = 8;
  const size = 512;
  const digits = '(VALUES (0),(1),(2),(3),(4),(5),(6),(7),(8),(9))';
  final sets = List.generate(
    count,
    (index) => 'SELECT TOP ($size) $index AS n, '
        'REPLICATE(CHAR(65 + $index), 128) AS label '
        'FROM $digits a(n) CROSS JOIN $digits b(n) CROSS JOIN $digits c(n);',
  ).join(' ');
  final create = 'CREATE PROCEDURE #perf532 @v int OUTPUT AS BEGIN '
      'SET NOCOUNT ON; $sets SET @v=42; END';
  if (native.execQueryParams(id, create, null) == null) {
    throw StateError('Temporary procedure creation failed');
  }
  final times = samples['directed_8x512'] = [];
  final fetch = samples['fetch_directed_8x512'] = [];
  for (var k = -5; k < 15; k++) {
    stdout.writeln('ready');
    if (stdin.readLineSync() != 'go') {
      throw StateError('Expected paired runner');
    }
    final clock = Stopwatch()..start();
    final data = native.execQueryParams(
      id,
      '{CALL #perf532(?)}',
      params,
      initialBufferBytes: 1024 * 1024,
    );
    if (data == null) throw StateError('Directed query failed');
    final split = clock.elapsedTicks;
    final result = MultiResultParser.parseMultiWithOutputs(data);
    clock.stop();
    if (result.items.length != count ||
        (result.outputParamValues.single as ParamValueInt32).value != 42) {
      throw StateError('Unexpected result count or output');
    }
    for (var i = 0; i < count; i++) {
      final rows = result.items[i].resultSet!.rows;
      final text = String.fromCharCode(65 + i) * 128;
      if (rows.length != size ||
          rows.any((row) => row.length != 2 || row[0] != i || row[1] != text)) {
        throw StateError('Unexpected result set $i');
      }
    }
    if (k >= 0) {
      times.add(clock.elapsedTicks * 1e6 / clock.frequency);
      fetch.add(split * 1e6 / clock.frequency);
    }
  }
  if (native.execQueryParams(id, 'DROP PROCEDURE #perf532', null) == null) {
    throw StateError('Temporary procedure cleanup failed');
  }
}
