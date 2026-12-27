// Large row reads without collecting batches or logging every row.
// Run: dart run example/streaming_demo.dart
// Optional: ODBC_STREAM_QUERY, ODBC_STREAM_FETCH_SIZE (default 1000).
// Supply a read-only query for your schema to exercise a large scan.

import 'dart:io';

import 'package:odbc_fast/odbc_fast.dart';

import 'common.dart';

Future<void> main(List<String> args) {
  // --profile uses the preset's recommended encoding explicitly.
  final useProfile = args.contains('--profile');
  final profile = useProfile
      ? switch (Platform.environment['ODBC_PERF_PROFILE']?.toLowerCase()) {
          'balanced' => OdbcUsageProfile.balanced,
          'highthroughput' => OdbcUsageProfile.highThroughput,
          _ => OdbcUsageProfile.balancedServer,
        }
      : OdbcUsageProfile.balancedServer;
  return withExampleConnection(
    (locator, service, connection) async {
      final sql = Platform.environment[
              useProfile ? 'ODBC_PERF_QUERY' : 'ODBC_STREAM_QUERY'] ??
          'SELECT 1 AS id UNION ALL SELECT 2 UNION ALL SELECT 3';
      final fetchSize = positiveExampleEnvInt('ODBC_STREAM_FETCH_SIZE', 1000);
      var batches = 0;
      var rows = 0;
      final stopwatch = Stopwatch()..start();
      final queries = locator.queryService;
      final chunkSize = locator.recommendedStreamChunkSizeBytes;
      final columnar =
          useProfile && locator.recommendedResultEncoding.isColumnar;
      final counts = columnar
          ? queries
              .streamQueryColumnarFor(
                connection,
                sql,
                fetchSize: fetchSize,
                chunkSize: chunkSize,
              )
              .map((batch) => batch.getOrThrow().rowCount)
          : queries
              .streamQueryFor(
                connection,
                sql,
                fetchSize: fetchSize,
                chunkSize: chunkSize,
              )
              .map((batch) => batch.getOrThrow().rowCount);
      // Await asynchronous work here so the consumer controls the rate.
      await for (final count in counts) {
        rows += count;
        batches++;
      }
      stopwatch.stop();
      reportExampleProgress('profile=${profile.name} columnar=$columnar '
          'rows=$rows batches=$batches fetchSize=$fetchSize '
          'chunkBytes=${locator.recommendedStreamChunkSizeBytes} '
          'elapsedUs=${stopwatch.elapsedMicroseconds}');
    },
    profile: profile,
  );
}
