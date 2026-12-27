import 'package:odbc_fast/odbc_fast.dart';
import 'package:test/test.dart';

import '../helpers/load_env.dart' as env;

void main() {
  final dsn = env.getTestEnv('ODBC_DESCRIBE_TEST_DSN');
  final mode = env.getTestEnv('ODBC_DESCRIBE_EXPECT');
  final enabled = env.isE2eEnabled() && mode != null;
  for (final async in [false, true]) {
    test(
      'should_describe_without_executing_when_async_$async',
      () async {
        if (dsn == null ||
            !['current', 'legacy', 'unsupported'].contains(mode)) {
          fail('Explicit disposable PostgreSQL DSN and ABI mode required');
        }
        final locator = ServiceLocator()..initialize(useAsync: async);
        addTearDown(locator.shutdown);
        final service = async ? locator.asyncService : locator.syncService;
        (await service.initialize()).getOrThrow();
        final id = (await service.connect(dsn)).getOrThrow().id;
        try {
          final supported = mode == 'current';
          expect(await service.supportsDescribeQuery(id), supported);
          const sql = '''
            SELECT set_config('odbc_fast.described', 'ran', false)
            AS marker, CAST(1 AS integer) AS "repeated",
            CAST(2 AS numeric(10,2)) AS "repeated"''';
          final result = await service.describeQuery(id, sql);
          if (supported) {
            final columns = result.getOrThrow();
            expect(
              columns.map((c) => c.name),
              ['marker', 'repeated', 'repeated'],
            );
            expect(columns.map((c) => c.ordinal), [1, 2, 3]);
            expect(columns[1].sqlType, 4);
            expect(columns[2].precision, 10);
            expect(columns[2].scale, 2);
            final wide = 'SELECT ${List.filled(1025, '1 AS id').join(',')}';
            final all = (await service.describeQuery(id, wide)).getOrThrow();
            expect(all.last.ordinal, 1025);
            final bad = await service.describeQuery(
              id,
              'SELECT missing_description_column',
            );
            expect(bad.exceptionOrNull(), isA<OdbcError>());
            expect((bad.exceptionOrNull()! as OdbcError).sqlState, '42703');

            expect(
              (await service.describeQuery(id, 'SELECT ?')).isError(),
              isTrue,
            );
          } else {
            expect(result.exceptionOrNull(), isA<UnsupportedFeatureError>());
          }
          final check = await service.executeQuery(
            "SELECT current_setting('odbc_fast.described', true) AS marker",
            connectionId: id,
          );
          expect(check.getOrThrow().rows.single.single, isNull);
        } finally {
          (await service.disconnect(id)).getOrThrow();
        }
        expect(await service.supportsDescribeQuery(id), isFalse);
      },
      skip: enabled ? false : 'Requires opt-in PostgreSQL description fixture',
    );
  }
}
