import 'dart:io';

import 'package:test/test.dart';

import '../helpers/load_env.dart' as env;

void main() {
  env.loadTestEnv();
  final required = env.getTestEnv('ODBC_REQUIRED_TEST_DB') == 'sqlServer';
  final enabled = Platform.environment['ODBC_EXAMPLE_DISABLE_DSN'] != '1' &&
      env.isE2eEnabled() &&
      env.getTestDatabaseType() == env.DatabaseType.sqlServer;

  // Pin the input so local query overrides cannot affect the assertions.
  const sql = 'SELECT CAST(1 AS INTEGER) AS id, CAST(42.5 AS FLOAT) AS score '
      'UNION ALL SELECT 2, CAST(NULL AS FLOAT)';
  for (final (program, expected) in [
    ('query_result_access_demo', 'scores=1 sum=42.5'),
    ('typed_columnar_demo', 'scoreSum=42.5'),
    ('stream_query_columnar_demo', 'scoreSum=42.5'),
  ]) {
    test(
      'should_sum_nullable_float_when_running_$program',
      () async {
        if (!enabled) fail('Disposable SQL Server required');
        final result = await Process.run(
          Platform.resolvedExecutable,
          ['run', 'example/$program.dart'],
          environment: {
            'ODBC_TEST_DSN': env.getTestEnv('ODBC_TEST_DSN')!,
            'ODBC_READER_QUERY': sql,
            'ODBC_COLUMNAR_QUERY': sql,
          },
        );
        expect(result.exitCode, 0, reason: '${result.stderr}');
        expect(result.stdout, contains('rows=2 '));
        expect(result.stdout, contains(expected));
      },
      skip: enabled || required ? false : 'Requires an isolated SQL Server',
      timeout: const Timeout(Duration(seconds: 60)),
    );
  }
}
