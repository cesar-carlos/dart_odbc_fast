// Async concurrency benchmark for worker pool, native pool and streaming.
// Run: dart run example/async_concurrency_benchmark.dart
//
// Columnar scenarios use the native async execute path when available; if the
// engine returns no async request id, the client falls back to blocking
// encode paths (see `fallbacksToBlocking` in JSON output).
//
// Tunables: `ODBC_BENCH_CONNECTION_COUNT`, `ODBC_BENCH_QUERY_COUNT`
// (defaults 4, 24).

import 'dart:convert';
import 'dart:io';

import 'package:odbc_fast/odbc_fast.dart';
import 'package:odbc_fast/odbc_fast_native.dart';

import 'common.dart';

Future<void> main() => runExampleWithDsn((dsn) async {
      final connectionCount =
          positiveExampleEnvInt('ODBC_BENCH_CONNECTION_COUNT', 4);
      final queryCount = positiveExampleEnvInt('ODBC_BENCH_QUERY_COUNT', 24);
      const poolSize = 4;
      const maxInFlight = 4;

      final query = exampleEnvOr('ODBC_BENCH_QUERY', 'SELECT 1 AS value');
      final streamQuery = exampleEnvOr('ODBC_BENCH_STREAM_QUERY', query);
      final results = [
        await _benchWorkerPool(
          label: 'workerCount=1',
          workerCount: 1,
          dsn: dsn,
          connectionCount: connectionCount,
          queryCount: queryCount,
          query: query,
        ),
        await _benchWorkerPool(
          label: 'workerCount=4',
          workerCount: 4,
          dsn: dsn,
          connectionCount: connectionCount,
          queryCount: queryCount,
          query: query,
        ),
        await _benchWorkerPool(
          label: 'workerCount=4 columnar',
          workerCount: 4,
          dsn: dsn,
          connectionCount: connectionCount,
          queryCount: queryCount,
          query: query,
          resultEncoding: ResultEncoding.columnar,
        ),
        await _benchWorkerPool(
          label: 'workerCount=4 columnar compressed',
          workerCount: 4,
          dsn: dsn,
          connectionCount: connectionCount,
          queryCount: queryCount,
          query: query,
          resultEncoding: ResultEncoding.columnarCompressed,
        ),
        await _benchNativePool(
          dsn: dsn,
          poolSize: poolSize,
          taskCount: queryCount,
          maxInFlight: maxInFlight,
          query: query,
        ),
        await _benchPreparedReuse(
          dsn: dsn,
          queryCount: queryCount,
          query: exampleEnvOr('ODBC_BENCH_PREPARED_QUERY', query),
        ),
        await _benchStreaming(
          dsn: dsn,
          workerCount: 4,
          query: streamQuery,
        ),
      ];

      _writeResults(results);
    });

Future<_BenchmarkResult> _benchWorkerPool({
  required String label,
  required int workerCount,
  required String dsn,
  required int connectionCount,
  required int queryCount,
  required String query,
  ResultEncoding resultEncoding = ResultEncoding.rowMajor,
}) async {
  final async = AsyncNativeOdbcConnection(
    workerCount: workerCount,
    maxPendingRequests: queryCount * 8,
    requestTimeout: const Duration(seconds: 60),
  );
  final connections = <int>[];

  try {
    if (!await async.initialize()) throw StateError('Initialization failed.');
    for (var i = 0; i < connectionCount; i++) {
      final id = await async.connect(dsn);
      if (id == 0) throw StateError('Connection failed.');
      connections.add(id);
    }

    final elapsed = await _measure(() {
      return Future.wait(
        List.generate(queryCount, (index) {
          final connId = connections[index % connections.length];
          return _runQuery(
            async,
            connId,
            query,
            resultEncoding: resultEncoding,
          );
        }),
      );
    });

    final stats = async.getWorkerPoolStats();
    return _BenchmarkResult(
      scenario: label,
      workers: workerCount,
      poolSize: null,
      maxInFlight: queryCount,
      queryCount: queryCount,
      elapsedMs: elapsed.inMicroseconds / 1000.0,
      rowsOrBatches: queryCount,
      resultEncoding: resultEncoding,
      stats: stats,
    );
  } finally {
    for (final connId in connections) {
      await checkNativeCleanup(() => async.disconnect(connId), 'disconnect');
    }
    async.dispose();
  }
}

Future<_BenchmarkResult> _benchNativePool({
  required String dsn,
  required int poolSize,
  required int taskCount,
  required int maxInFlight,
  required String query,
}) async {
  final async = AsyncNativeOdbcConnection(
    workerCount: 4,
    maxPendingRequests: poolSize * 4,
    requestTimeout: const Duration(seconds: 60),
  );
  var poolId = 0;

  try {
    if (!await async.initialize()) throw StateError('Initialization failed.');
    poolId = await async.poolCreate(dsn, poolSize);
    if (poolId == 0) throw StateError('Pool creation failed.');
    var poolConnectMicros = 0;
    var poolQueryMicros = 0;
    final elapsed = await _measure(() {
      return runBoundedExampleTasks(taskCount, maxInFlight, (index) async {
        final checkout = Stopwatch()..start();
        final connId = await async.poolGetConnection(poolId);
        if (connId == 0) throw StateError('Pool checkout failed.');
        checkout.stop();
        poolConnectMicros += checkout.elapsedMicroseconds;
        final querySw = Stopwatch()..start();
        try {
          await _runQuery(async, connId, query);
        } finally {
          querySw.stop();
          poolQueryMicros += querySw.elapsedMicroseconds;
          await checkNativeCleanup(
            () => async.poolReleaseConnection(connId),
            'poolReleaseConnection',
          );
        }
      });
    });

    final stats = async.getWorkerPoolStats();
    return _BenchmarkResult(
      scenario: 'native pool',
      workers: 4,
      poolSize: poolSize,
      maxInFlight: maxInFlight,
      queryCount: taskCount,
      elapsedMs: elapsed.inMicroseconds / 1000.0,
      rowsOrBatches: taskCount,
      resultEncoding: ResultEncoding.rowMajor,
      stats: stats,
      poolConnectMs: (poolConnectMicros / 1000).round(),
      poolQueryMs: (poolQueryMicros / 1000).round(),
    );
  } finally {
    if (poolId > 0) {
      await checkNativeCleanup(() => async.poolClose(poolId), 'poolClose');
    }
    async.dispose();
  }
}

Future<_BenchmarkResult> _benchPreparedReuse({
  required String dsn,
  required int queryCount,
  required String query,
}) async {
  final async = AsyncNativeOdbcConnection(
    requestTimeout: const Duration(seconds: 60),
  );
  var connId = 0;
  var stmtId = 0;

  try {
    if (!await async.initialize()) throw StateError('Initialization failed.');
    connId = await async.connect(dsn);
    if (connId == 0) throw StateError('Connection failed.');
    stmtId = await async.prepare(connId, query);
    if (stmtId == 0) {
      throw StateError('Prepare failed.');
    }

    final elapsed = await _measure(() async {
      for (var i = 0; i < queryCount; i++) {
        final data = await async.executePrepared(
          stmtId,
          const <ParamValue>[],
          0,
          1000,
        );
        if (data == null) {
          throw StateError('Prepared execute failed.');
        }
      }
    });

    return _BenchmarkResult(
      scenario: 'prepared reuse',
      workers: 1,
      poolSize: null,
      maxInFlight: 1,
      queryCount: queryCount,
      elapsedMs: elapsed.inMicroseconds / 1000.0,
      rowsOrBatches: queryCount,
      resultEncoding: ResultEncoding.rowMajor,
      stats: async.getWorkerPoolStats(),
    );
  } finally {
    if (stmtId > 0) {
      await checkNativeCleanup(
        () => async.closeStatement(stmtId),
        'closeStatement',
      );
    }
    if (connId > 0) {
      await checkNativeCleanup(() => async.disconnect(connId), 'disconnect');
    }
    async.dispose();
  }
}

Future<_BenchmarkResult> _benchStreaming({
  required String dsn,
  required int workerCount,
  required String query,
}) async {
  final async = AsyncNativeOdbcConnection(
    workerCount: workerCount,
    requestTimeout: const Duration(seconds: 60),
  );
  var connId = 0;

  try {
    if (!await async.initialize()) throw StateError('Initialization failed.');
    connId = await async.connect(dsn);
    if (connId == 0) throw StateError('Connection failed.');
    var batches = 0;
    final elapsed = await _measure(() async {
      await for (final _ in async.streamQueryBatched(connId, query)) {
        batches++;
      }
    });

    return _BenchmarkResult(
      scenario: 'streaming batched',
      workers: workerCount,
      poolSize: null,
      maxInFlight: 1,
      queryCount: 1,
      elapsedMs: elapsed.inMicroseconds / 1000.0,
      rowsOrBatches: batches,
      resultEncoding: ResultEncoding.rowMajor,
      stats: async.getWorkerPoolStats(),
    );
  } finally {
    if (connId > 0) {
      await checkNativeCleanup(() => async.disconnect(connId), 'disconnect');
    }
    async.dispose();
  }
}

Future<void> _runQuery(
  AsyncNativeOdbcConnection async,
  int connId,
  String query, {
  ResultEncoding resultEncoding = ResultEncoding.rowMajor,
}) async {
  final result = await async.executeQueryParams(
    connId,
    query,
    const <ParamValue>[],
    resultEncoding: resultEncoding,
  );
  if (result == null) {
    throw StateError('Query failed.');
  }
}

Future<Duration> _measure(Future<void> Function() action) async {
  final stopwatch = Stopwatch()..start();
  await action();
  stopwatch.stop();
  return stopwatch.elapsed;
}

double _throughputPerSecond(int units, double elapsedMs) {
  if (elapsedMs <= 0 || units <= 0) return 0;
  return units * 1000.0 / elapsedMs;
}

void _writeResults(List<_BenchmarkResult> results) {
  final format = exampleEnvOr('ODBC_BENCH_OUTPUT', 'text').toLowerCase();
  final outFile = Platform.environment['ODBC_BENCH_OUT_FILE'];
  final content = switch (format) {
    'json' => const JsonEncoder.withIndent('  ').convert(
        results.map((result) => result.toJson()).toList(growable: false),
      ),
    'csv' => _toCsv(results),
    _ => _toText(results),
  };

  if (outFile != null && outFile.isNotEmpty) {
    File(outFile).writeAsStringSync(content);
    stdout.writeln('Benchmark results written to $outFile');
  } else {
    stdout.writeln(content);
  }
}

String _toText(List<_BenchmarkResult> results) {
  return results
      .map(
        (result) => '${result.scenario}: ${result.elapsedMs} ms, '
            'workers=${result.workers}, poolSize=${result.poolSize ?? 0}, '
            'maxInFlight=${result.maxInFlight}, '
            'encoding=${result.resultEncoding.name}, '
            'units=${result.rowsOrBatches}, '
            'routed=${result.stats.totalRouted}, '
            'timeouts=${result.stats.timeouts}, '
            'fallbacks=${result.stats.fallbacksToBlocking}',
      )
      .join('\n');
}

String _toCsv(List<_BenchmarkResult> results) {
  const header = 'scenario,workers,poolSize,maxInFlight,queryCount,elapsedMs,'
      'resultEncoding,'
      'rowsOrBatches,queriesPerSecond,rowsPerSecond,poolConnectMs,poolQueryMs,'
      'totalRouted,timeouts,fallbacksToBlocking,latencyP95Micros';
  final rows = results.map((result) {
    return [
      result.scenario,
      result.workers,
      result.poolSize ?? '',
      result.maxInFlight,
      result.queryCount,
      result.elapsedMs,
      result.resultEncoding.name,
      result.rowsOrBatches,
      result.queriesPerSecond.toStringAsFixed(2),
      result.rowsPerSecond.toStringAsFixed(2),
      result.poolConnectMs ?? '',
      result.poolQueryMs ?? '',
      result.stats.totalRouted,
      result.stats.timeouts,
      result.stats.fallbacksToBlocking,
      result.stats.latencyP95Micros,
    ].join(',');
  });
  return [header, ...rows].join('\n');
}

final class _BenchmarkResult {
  const _BenchmarkResult({
    required this.scenario,
    required this.workers,
    required this.poolSize,
    required this.maxInFlight,
    required this.queryCount,
    required this.elapsedMs,
    required this.rowsOrBatches,
    required this.resultEncoding,
    required this.stats,
    this.poolConnectMs,
    this.poolQueryMs,
  });

  final String scenario;
  final int workers;
  final int? poolSize;
  final int maxInFlight;
  final int queryCount;

  /// Wall time in milliseconds (fractional; avoids int-ms quantization noise
  /// on short smoke runs of tens of milliseconds).
  final double elapsedMs;
  final int rowsOrBatches;
  final ResultEncoding resultEncoding;
  final AsyncWorkerPoolStats stats;
  final int? poolConnectMs;
  final int? poolQueryMs;

  double get queriesPerSecond => _throughputPerSecond(queryCount, elapsedMs);

  /// Approximate rows/s when each completed unit is one logical row
  /// (worker pool, prepared, native pool). Streaming uses batch count as
  /// throughput units.
  double get rowsPerSecond {
    if (scenario == 'streaming batched') {
      return _throughputPerSecond(rowsOrBatches, elapsedMs);
    }
    return _throughputPerSecond(queryCount, elapsedMs);
  }

  Map<String, Object?> toJson() {
    return {
      'scenario': scenario,
      'workers': workers,
      'poolSize': poolSize,
      'maxInFlight': maxInFlight,
      'queryCount': queryCount,
      'elapsedMs': elapsedMs,
      'resultEncoding': resultEncoding.name,
      'rowsOrBatches': rowsOrBatches,
      'queriesPerSecond': queriesPerSecond,
      'rowsPerSecond': rowsPerSecond,
      if (poolConnectMs != null) 'poolConnectMs': poolConnectMs,
      if (poolQueryMs != null) 'poolQueryMs': poolQueryMs,
      'totalRouted': stats.totalRouted,
      'completedRequests': stats.completedRequests,
      'failedRequests': stats.failedRequests,
      'timeouts': stats.timeouts,
      'fallbacksToBlocking': stats.fallbacksToBlocking,
      'cancelAttempts': stats.cancelAttempts,
      'latencyAvgMicros': stats.latencyAvgMicros,
      'latencyP95Micros': stats.latencyP95Micros,
      'latencyMaxMicros': stats.latencyMaxMicros,
    };
  }
}
