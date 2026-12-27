import 'package:odbc_fast/odbc_fast.dart';
import 'package:test/test.dart';

import '../../example/bulk_insert_demo.dart' show matchesBulkTarget;
import '../../example/catalog_reflection_demo.dart' show firstTableName;
import '../../example/connection_string_builder_demo.dart' as builders;
import '../../example/multi_result_performance_benchmark.dart'
    show benchmarkTable;
import '../../example/query_result_access_demo.dart' show summarizeScores;

void main() {
  test('should_require_a_matching_sql_server_catalog_for_scratch_writes', () {
    const sql = DatabaseType.sqlServer;
    expect(matchesBulkTarget(sql, 'Test', 'Test'), isTrue);
    expect(matchesBulkTarget(sql, 'Test', null), isFalse);
    expect(matchesBulkTarget(sql, '', ''), isFalse);
    expect(matchesBulkTarget(sql, 'Other', 'Test'), isFalse);
    expect(matchesBulkTarget(DatabaseType.postgresql, 'Test', 'Test'), isFalse);
  });

  test('should_count_text_and_native_numbers_and_skip_only_null_scores', () {
    const result = QueryResult(
      columns: ['SCORE'],
      rows: [
        ['42.5'],
        [null],
        [2],
        [0.5],
      ],
      rowCount: 4,
    );
    expect(summarizeScores(result), (firstId: null, count: 3, total: 45));
  });

  test('should_report_invalid_or_missing_score_instead_of_returning_zero', () {
    for (final column in ['score', 'another']) {
      final result = QueryResult(
        columns: [column],
        rows: const [
          ['bad'],
        ],
        rowCount: 1,
      );
      expect(() => summarizeScores(result), throwsStateError);
    }
  });

  test('should_select_only_the_table_name_from_catalog_metadata', () {
    const tables = QueryResult(
      columns: ['TABLE_CATALOG', 'TABLE_SCHEMA', 'table_name'],
      rows: [
        ['users', 'dbo', null],
        ['app', 'sales', 'orders'],
      ],
      rowCount: 2,
    );
    expect(firstTableName(tables), 'orders');
    const other = QueryResult(
      columns: [
        'schema',
      ],
      rows: [
        ['dbo'],
      ],
      rowCount: 1,
    );
    expect(firstTableName(other), isNull);
  });

  test('should_quote_sql_server_table_components_for_multi_result_benchmarks',
      () {
    expect(benchmarkTable(null), '[sys].[objects]');
    expect(benchmarkTable('orders'), '[orders]');
    expect(benchmarkTable('sales.orders'), '[sales].[orders]');
  });

  test('should_reject_unsafe_or_malformed_table_names_before_execution', () {
    for (final name in [
      'orders; SELECT 1',
      'table--',
      'db..tbl',
      '.tbl',
      'a.b.c',
      '[orders]',
      'x]',
      'a"b',
      'naïve',
      'x' * 129,
    ]) {
      expect(() => benchmarkTable(name), throwsArgumentError, reason: name);
    }
  });

  test('should_keep_credentials_out_of_connection_builder_logs', () async {
    final messages = <String>[];
    final subscription = AppLogger.logger.onRecord.listen(
      (record) => messages.add(record.message),
    );
    addTearDown(subscription.cancel);
    builders.main();
    await Future<void>.delayed(Duration.zero);
    final output = messages.join('\n');
    expect(output, contains('SQL Server'));
    expect(output, contains('Snowflake'));
    expect(
      output,
      isNot(contains(RegExp('PWD=|UID=|secret', caseSensitive: false))),
    );
  });
}
