// ODBC_READER_QUERY must return id and score.
import 'dart:io';

import 'package:odbc_fast/odbc_fast.dart';

import 'common.dart';

Future<void> main() => withExampleConnection(
      (locator, service, connection) async {
        final result = (await locator.queryService.executeQueryFor(
          connection,
          Platform.environment['ODBC_READER_QUERY'] ??
              'SELECT 1 AS id, CAST(42.5 AS FLOAT) AS score '
                  'UNION ALL SELECT 2, CAST(NULL AS FLOAT)',
        ))
            .getOrThrow();
        final summary = summarizeScores(result);
        reportExampleProgress('rows=${result.rowCount} scores=${summary.count} '
            'sum=${summary.total} firstId=${summary.firstId}');
      },
      // Opt in to Dart doubles for FLOAT. DECIMAL may still arrive as text.
      options: const ConnectionOptions(nativeTypes: true),
    );

/// Sums numeric scores, accepting decimal text and skipping SQL NULL.
({int? firstId, int count, num total}) summarizeScores(QueryResult result) {
  final reader = result.reader(); // Column names are fixed at creation.
  if (!reader.hasColumn('score', ignoreCase: true)) {
    throw StateError('Expected a score column.');
  }
  num total = 0;
  var values = 0;
  for (var row = 0; row < result.rowCount; row++) {
    final value = reader.cell(row, 'score', ignoreCase: true);
    if (value == null) continue;
    final score = value is num ? value : num.tryParse(value.toString());
    if (score == null || !score.isFinite) {
      throw StateError('Expected a finite numeric score.');
    }
    total += score;
    values++;
  }
  return (
    firstId: reader.scalar<int>('id', ignoreCase: true),
    count: values,
    total: total
  );
}
