// Live multi-result performance sample (buffered + coalesced and batched
// streaming).
// Run: dart run example/multi_result_performance_benchmark.dart
//
// Requires ODBC_TEST_DSN or ODBC_DSN. Optional:
//   ODBC_BENCH_TABLE           - table or schema.table (default sys.objects)
//   ODBC_MULTI_BENCH_ROWS      — rows per SELECT (default 5000)
//   ODBC_MULTI_BENCH_SETS      — SELECT statements in the batch (default 3)
//   ODBC_MULTI_BENCH_WARMUP    — warmup iterations (default 1)
//   ODBC_MULTI_BENCH_ITERS     — timed iterations (default 5)
//   ODBC_MULTI_BENCH_FETCH     — streaming fetchSize (default 1000)
//   ODBC_MULTI_BENCH_CHUNK     — streaming chunkSize (default 1048576)

import 'dart:io';

import 'package:odbc_fast/odbc_fast.dart';
import 'package:result_dart/result_dart.dart';

import 'common.dart';

Future<void> main() => runExampleWithDsn((dsn) async {
      final rows = positiveExampleEnvInt('ODBC_MULTI_BENCH_ROWS', 5000);
      final sets = positiveExampleEnvInt('ODBC_MULTI_BENCH_SETS', 3);
      final warmup = int.parse(exampleEnvOr('ODBC_MULTI_BENCH_WARMUP', '1'));
      if (warmup < 0) throw ArgumentError('Expected a nonnegative warmup.');
      final iters = positiveExampleEnvInt('ODBC_MULTI_BENCH_ITERS', 5);
      final fetchSize = positiveExampleEnvInt('ODBC_MULTI_BENCH_FETCH', 1000);
      final chunkSize =
          positiveExampleEnvInt('ODBC_MULTI_BENCH_CHUNK', 1024 * 1024);
      final sql = _buildBatchSql(rows: rows, sets: sets);

      await _withConnections(dsn, (sync, syncId, asyncSvc, asyncId) async {
        reportExampleProgress(
          'multi-result bench rows=$rows sets=$sets '
          'fetchSize=$fetchSize chunkSize=$chunkSize '
          'warmup=$warmup iters=$iters',
        );
        await _warmup(
          sync,
          syncId,
          asyncSvc,
          asyncId,
          sql,
          warmup,
          fetchSize: fetchSize,
          chunkSize: chunkSize,
        );
        stdout.writeln('warmup done');

        final buffered = await _timeBuffered(sync, syncId, sql, iters);
        final streamSync = await _timeResultStream<QueryResultMultiItem>(
          iters,
          createStream: () => sync.streamQueryMulti(
            syncId,
            sql,
            fetchSize: fetchSize,
            chunkSize: chunkSize,
          ),
          resultSetRows: (item) => item.resultSet?.rowCount ?? 0,
        );
        final streamAsync = await _timeResultStream<QueryResultMultiItem>(
          iters,
          createStream: () => asyncSvc.streamQueryMulti(
            asyncId,
            sql,
            fetchSize: fetchSize,
            chunkSize: chunkSize,
          ),
          resultSetRows: (item) => item.resultSet?.rowCount ?? 0,
        );
        final streamBatches =
            await _timeResultStream<QueryResultMultiBatchItem>(
          iters,
          createStream: () => asyncSvc.streamQueryMultiBatches(
            asyncId,
            sql,
            fetchSize: fetchSize,
            chunkSize: chunkSize,
          ),
          resultSetRows: (item) => item.resultSet?.rowCount ?? 0,
        );

        _printResult('executeQueryMultiFull (sync)', buffered);
        _printResult('streamQueryMulti (sync)', streamSync);
        _printResult('streamQueryMulti (async)', streamAsync);
        _printResult(
          'streamQueryMultiBatches (async, bounded memory)',
          streamBatches,
        );
      });
    });

Future<void> _withConnections(
  String dsn,
  Future<void> Function(IOdbcService, String, IOdbcService, String) compare,
) async {
  final locator = ServiceLocator()..initialize(useAsync: true);
  try {
    final sync = locator.syncService;
    final asyncSvc = locator.asyncService;
    (await sync.initialize()).getOrThrow();
    (await asyncSvc.initialize()).getOrThrow();
    final syncConn = (await sync.connect(dsn)).getOrThrow();
    try {
      final asyncConn = (await asyncSvc.connect(dsn)).getOrThrow();
      try {
        await compare(sync, syncConn.id, asyncSvc, asyncConn.id);
      } finally {
        reportExampleCleanup(
          await asyncSvc.disconnect(asyncConn.id),
          'async disconnect',
        );
      }
    } finally {
      reportExampleCleanup(
        await sync.disconnect(syncConn.id),
        'sync disconnect',
      );
    }
  } finally {
    locator.shutdown();
  }
}

String _buildBatchSql({required int rows, required int sets}) {
  final tableName = benchmarkTable(Platform.environment['ODBC_BENCH_TABLE']);
  final parts = <String>[
    for (var i = 0; i < sets; i++) 'SELECT TOP ($rows) * FROM $tableName',
  ];
  return parts.join(';\n');
}

/// Quotes a simple SQL Server table or schema.table for the benchmark.
String benchmarkTable(String? table) {
  final name = table?.trim() ?? '';
  if (name.isEmpty) return '[sys].[objects]';
  final parts = name.split('.');
  final identifier = RegExp(r'^[A-Za-z_][A-Za-z0-9_]{0,127}$');
  if (parts.length > 2 || !parts.every(identifier.hasMatch)) {
    throw ArgumentError(
      'Expected a table or schema.table in ODBC_BENCH_TABLE.',
    );
  }
  return parts.map((part) => '[$part]').join('.');
}

Future<void> _warmup(
  IOdbcService sync,
  String syncId,
  IOdbcService asyncSvc,
  String asyncId,
  String sql,
  int warmup, {
  required int fetchSize,
  required int chunkSize,
}) async {
  for (var i = 0; i < warmup; i++) {
    (await sync.executeQueryMultiFull(syncId, sql)).getOrThrow();
    await for (final result in sync.streamQueryMulti(
      syncId,
      sql,
      fetchSize: fetchSize,
      chunkSize: chunkSize,
    )) {
      result.getOrThrow();
    }
    await for (final result in asyncSvc.streamQueryMulti(
      asyncId,
      sql,
      fetchSize: fetchSize,
      chunkSize: chunkSize,
    )) {
      result.getOrThrow();
    }
    await for (final result in asyncSvc.streamQueryMultiBatches(
      asyncId,
      sql,
      fetchSize: fetchSize,
      chunkSize: chunkSize,
    )) {
      result.getOrThrow();
    }
  }
}

Future<_Timed> _timeBuffered(
  IOdbcService service,
  String connectionId,
  String sql,
  int iters,
) async {
  final samples = <int>[];
  var lastItems = 0;
  var lastRows = 0;
  for (var i = 0; i < iters; i++) {
    final sw = Stopwatch()..start();
    final result = await service.executeQueryMultiFull(connectionId, sql);
    sw.stop();
    final items = result.getOrThrow();
    lastItems = items.items.length;
    lastRows = items.resultSets.fold<int>(
      0,
      (sum, rs) => sum + rs.rowCount,
    );
    samples.add(sw.elapsedMilliseconds);
  }
  return _Timed(samples: samples, items: lastItems, rows: lastRows);
}

Future<_Timed> _timeResultStream<T extends Object>(
  int iters, {
  required Stream<Result<T>> Function() createStream,
  required int Function(T item) resultSetRows,
}) async {
  final samples = <int>[];
  var lastItems = 0;
  var lastRows = 0;
  for (var i = 0; i < iters; i++) {
    final sw = Stopwatch()..start();
    var items = 0;
    var rows = 0;
    await for (final chunk in createStream()) {
      rows += resultSetRows(chunk.getOrThrow());
      items++;
    }
    sw.stop();
    lastItems = items;
    lastRows = rows;
    samples.add(sw.elapsedMilliseconds);
  }
  return _Timed(samples: samples, items: lastItems, rows: lastRows);
}

void _printResult(String name, _Timed timed) {
  final sorted = List<int>.of(timed.samples)..sort();
  final median = sorted[sorted.length ~/ 2];
  final best = sorted.first;
  final worst = sorted.last;
  final rowsPerSec =
      timed.rows > 0 && median > 0 ? (timed.rows * 1000 / median).round() : 0;
  final line = '$name: median=${median}ms best=${best}ms worst=${worst}ms '
      'items=${timed.items} rows=${timed.rows} rows/s≈$rowsPerSec '
      'samples=${timed.samples}';
  reportExampleProgress(line);
}

class _Timed {
  const _Timed({
    required this.samples,
    required this.items,
    required this.rows,
  });

  final List<int> samples;
  final int items;
  final int rows;
}
