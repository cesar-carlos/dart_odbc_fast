import 'dart:io';

import 'package:test/test.dart';

Future<ProcessResult> _runExampleWithoutDsn(
  String examplePath, [
  List<String> args = const [],
]) {
  return Process.run(
    Platform.resolvedExecutable,
    ['run', examplePath, ...args],
    environment: const {
      'ODBC_EXAMPLE_DISABLE_DSN': '1',
      'ODBC_TEST_DSN': 'DSN=disabled-for-smoke-tests',
      'ODBC_DSN': '',
      'ODBC_ORACLE_REFCURSOR_CALL': '',
      'OTEL_EXPORTER_OTLP_ENDPOINT': '',
    },
    workingDirectory: Directory.current.path,
  );
}

void main() {
  const offlineOutput = {
    'connection_string_builder_demo.dart': ['SQL Server', 'Snowflake'],
    'driver_features_demo.dart': ['UPSERT', 'RETURNING'],
    'native_assets_resolution_demo.dart': [
      'Native library resolution',
      'ODBC_FAST_NATIVE_LIBRARY',
      'dart build cli',
      'ODBC_FAST_PREFER_LOCAL_BUILD',
      'ODBC_FAST_SKIP_DOWNLOAD',
      'Preferred on-disk path',
      'Native engine loaded',
    ],
    'oracle_ref_cursor_demo.dart': ['ODBC_ORACLE_REFCURSOR_CALL not set'],
    'otel_repository_demo.dart': ['OTEL_EXPORTER_OTLP_ENDPOINT not set'],
    'pool_with_options_demo.dart': ['PoolOptions', 'Pool options supported'],
    'structured_errors_demo.dart': ['RetryHelper result=ready attempts=3'],
    'telemetry_demo.dart': [
      'ODBC.initialize',
      'TelemetryBuffer flushed items=2',
    ],
  };
  const skipped = 'Skipping DB-dependent example.';
  final programs = Directory('example')
      .listSync(recursive: true)
      .whereType<File>()
      .map(
        (file) => file.path.replaceAll(r'\', '/').substring('example/'.length),
      )
      .where((name) => name.endsWith('.dart') && name != 'common.dart')
      .toList()
    ..sort();
  test('should_keep_special_cases_on_runnable_examples', () {
    expect(programs, containsAll(offlineOutput.keys));
  });

  for (final name in programs) {
    test(
      'should_run_${name}_with_database_disabled',
      () async {
        final result = await _runExampleWithoutDsn('example/$name');
        final output = '${result.stdout}\n${result.stderr}';
        expect(result.exitCode, 0, reason: output);
        expect(output, isNot(contains('disabled-for-smoke-tests')));
        if (!offlineOutput.containsKey(name)) {
          expect(output, contains('ODBC_EXAMPLE_DISABLE_DSN=1'));
        }
        for (final marker in offlineOutput[name] ?? const [skipped]) {
          expect(output, contains(marker));
        }
        if (name == 'output_param_directions_demo.dart') {
          expect(output, contains('DRT1 scalar/text OUT+INOUT'));
        }
        if (name == 'native_assets_resolution_demo.dart') {
          expect(output, isNot(contains('package:odbc_fast/<lib>')));
        }
      },
      timeout: const Timeout(Duration(seconds: 60)),
    );
  }

  for (final (file, flag) in [
    ('bulk_insert_demo.dart', '--parallel'),
    ('streaming_demo.dart', '--profile'),
    ('catalog_reflection_demo.dart', '--info'),
  ]) {
    test(
      'should_skip_${file}_${flag}_when_database_disabled',
      () async {
        final result = await _runExampleWithoutDsn('example/$file', [flag]);
        expect(result.exitCode, 0, reason: '${result.stderr}');
        expect('${result.stderr}', contains(skipped));
      },
      timeout: const Timeout(Duration(seconds: 60)),
    );
  }
}
