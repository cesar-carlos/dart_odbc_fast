import 'package:odbc_fast/odbc_fast.dart';
import 'package:test/test.dart';

import '../helpers/load_env.dart' as env;

void main() {
  env.loadTestEnv();
  final required = env.getTestEnv('ODBC_REQUIRED_TEST_DB') == 'sqlServer';
  final enabled = env.isE2eEnabled() &&
      env.getTestDatabaseType() == env.DatabaseType.sqlServer;
  for (final async in [false, true]) {
    test(
      'should_isolate_binary_numeric_types_when_async_$async',
      () async {
        if (!enabled) fail('Disposable SQL Server required');
        final dsn = env.getTestEnv('ODBC_TEST_DSN')!;
        final locator = ServiceLocator()..initialize(useAsync: async);
        addTearDown(locator.shutdown);
        final service = locator.service;
        (await service.initialize()).getOrThrow();
        final id = (await service.connect(
          dsn,
          options: const ConnectionOptions(nativeTypes: true),
        ))
            .getOrThrow()
            .id;
        addTearDown(() async {
          (await service.disconnect(id)).getOrThrow();
        });
        final legacy = (await service.connect(dsn)).getOrThrow().id;
        addTearDown(() async {
          (await service.disconnect(legacy)).getOrThrow();
        });
        const sql = 'SELECT CAST(1.25 AS float) AS f, CAST(1 AS bit) AS b, '
            'CAST(NULL AS float) AS n, CAST(0 AS bit) AS z, '
            'CAST(-2.5 AS real) AS r, CAST(NULL AS bit) AS nb';
        const expected = [1.25, true, null, false, -2.5, null];
        Future<void> checkLegacy() async {
          final row = (await service.executeQuery(sql, connectionId: legacy))
              .getOrThrow()
              .rows
              .single;
          expect(row[0], isA<String>());
          expect(row[1], 1);
          expect(row[3], 0);
        }

        await checkLegacy();
        expect(
          (await service.executeQuery(sql, connectionId: id))
              .getOrThrow()
              .rows
              .single,
          expected,
        );
        const precise = 'SELECT CAST(123456.78901 AS decimal(12,5)) AS d, '
            'CAST(1.0000000000000002 AS float(53)) AS f';
        final typedResult =
            (await service.executeQuery(precise, connectionId: id))
                .getOrThrow();
        final textResult =
            (await service.executeQuery(precise, connectionId: legacy))
                .getOrThrow();
        expect(typedResult.columns, textResult.columns);
        expect(typedResult.rows.single.first, textResult.rows.single.first);
        expect(typedResult.rows.single.last, 1.0000000000000002);
        final col = (await service.executeQueryColumnarParamValues(id, sql))
            .getOrThrow();
        expect(fromTypedColumnar(col).rows.single, expected);
        const mixed = 'SELECT DATEADD(microsecond, v, '
            "CAST('2024-02-29T23:59:59' AS datetime2(6))) AS dt, "
            'CAST(v AS float) AS f, CAST(v%2 AS bit) AS b, '
            "N'ação 東京 🙂' AS label "
            'FROM (VALUES (0),(1),(999999),(1000000)) AS x(v) ORDER BY v';
        final decoded = (await service.executeQueryColumnarParamValues(
          id,
          mixed,
        ))
            .getOrThrow();
        expect(fromTypedColumnar(decoded).rows, [
          for (final us in [0, 1, 999999, 1000000])
            [
              DateTime(2024, 2, 29, 23, 59, 59, 0, us),
              us.toDouble(),
              us.isOdd,
              'ação 東京 🙂',
            ],
        ]);
        final stmt = (await service.prepare(id, sql)).getOrThrow();
        try {
          final result =
              (await service.executePreparedParamValues(id, stmt, [], null))
                  .getOrThrow();
          expect(result.rows.single, expected);
        } finally {
          (await service.closeStatement(id, stmt)).getOrThrow();
        }
        final rows = <List<Object?>>[];
        await for (final part in service.streamQueryColumnar(
          id,
          '$sql UNION ALL $sql UNION ALL $sql',
          fetchSize: 2,
        )) {
          rows.addAll(fromTypedColumnar(part.getOrThrow()).rows);
        }
        expect(rows, [expected, expected, expected]);
        final failure = await service.executeQuery(
          'SELECT * FROM #missing_odbc_510_regression',
          connectionId: id,
        );
        expect(
          failure.exceptionOrNull(),
          isA<OdbcError>().having((e) => e.sqlState, 'SQLSTATE', '42S02'),
        );
        await checkLegacy();
      },
      skip: enabled || required ? false : 'Requires an isolated SQL Server',
    );
  }
}
