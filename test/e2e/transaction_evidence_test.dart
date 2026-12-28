import 'dart:typed_data';

import 'package:odbc_fast/odbc_fast.dart';
import 'package:test/test.dart';

import '../helpers/load_env.dart';

void main() {
  loadTestEnv();
  final engine = getTestEnv('ODBC_E2E_TRANSACTION_EVIDENCE');
  final enabled = engine == 'postgres' || engine == 'mssql';
  group(
    'transaction evidence',
    () {
      late ServiceLocator locator;
      late IOdbcService service;
      late String id;

      setUp(() async {
        locator = ServiceLocator()
          ..initialize(profile: OdbcUsageProfile.balanced);
        addTearDown(locator.shutdown);
        service = locator.asyncService;
        (await service.initialize()).getOrThrow();
        id = (await service.connect(getTestEnv('ODBC_TEST_DSN')!))
            .getOrThrow()
            .id;
        addTearDown(() async => (await service.disconnect(id)).getOrThrow());
      });

      test('should_preserve_cancel_diagnostics_and_ownership', () async {
        final sync = locator.syncService;
        (await sync.initialize()).getOrThrow();
        final dsn = getTestEnv('ODBC_TEST_DSN')!;
        final syncId = (await sync.connect(dsn)).getOrThrow().id;
        addTearDown(() async => (await sync.disconnect(syncId)).getOrThrow());
        final other = (await service.connect(dsn)).getOrThrow().id;
        addTearDown(() async => (await service.disconnect(other)).getOrThrow());

        for (final (api, owner) in [(sync, syncId), (service, id)]) {
          final stmt = (await api.prepare(owner, 'SELECT 1')).getOrThrow();
          try {
            final result = await api.cancelStatement(owner, stmt);
            expect(
              result.exceptionOrNull(),
              isA<UnsupportedFeatureError>()
                  .having((e) => e.code, 'code', OdbcErrorCode.unsupported)
                  .having((e) => e.sqlState, 'SQLSTATE', '0A000')
                  .having((e) => e.nativeCode, 'native code', 5001),
            );
            if (owner == id && identical(api, service)) {
              final wrong = await api.cancelStatement(other, stmt);
              expect(wrong.exceptionOrNull(), isA<ValidationError>());
            }
          } finally {
            (await api.closeStatement(owner, stmt)).getOrThrow();
          }
          final closed = await api.cancelStatement(owner, stmt);
          expect(closed.exceptionOrNull(), isA<ValidationError>());
        }
      });

      for (final asyncMode in [false, true]) {
        test('should_keep_cancelled_identifier_error_async_$asyncMode',
            () async {
          final api = asyncMode ? service : locator.syncService;
          (await api.initialize()).getOrThrow();
          final owner =
              (await api.connect(getTestEnv('ODBC_TEST_DSN')!)).getOrThrow().id;
          addTearDown(() async => (await api.disconnect(owner)).getOrThrow());
          for (final sql in [
            'SELECT * FROM odbc_fast_531_missing',
            'SELECT * FROM odbc_fast_531_cancelled_orders',
          ]) {
            final control = (await api.executeQuery(sql, connectionId: owner))
                .exceptionOrNull()! as OdbcError;
            expect(control.sqlState, isNotEmpty);
            final events = await api.streamQuery(owner, sql).toList();
            expect(events, hasLength(1));
            final failure = events.single.exceptionOrNull()! as OdbcError;
            expect(failure.sqlState, control.sqlState);
            expect(failure.nativeCode, control.nativeCode);
            expect(failure.code, isNot(OdbcErrorCode.cancelled));
          }
        });
      }

      test('should_isolate_driver_and_pool_failures_when_operations_alternate',
          () async {
        for (final api in [locator.syncService, service]) {
          (await api.initialize()).getOrThrow();
          for (final options in [
            null,
            const ConnectionOptions(loginTimeout: Duration(seconds: 1)),
          ]) {
            final connection = await api
                .connect('Driver={Missing_531_Test_Driver};', options: options);
            final error = connection.exceptionOrNull()! as OdbcError;
            expect(error, isA<ConnectionError>());
            expect(error.sqlState, isNotEmpty);
          }
          final first = await api.poolHealthCheck(87231);
          final state = await api.poolGetState(87232);
          final detail = await api.poolGetStateDetailed(87233);
          for (final (failure, id) in [
            (first.exceptionOrNull(), 87231),
            (state.exceptionOrNull(), 87232),
            (detail.exceptionOrNull(), 87233),
          ]) {
            final error = failure! as OdbcError;
            expect(error.message, contains(id.toString()));
            expect(error.code, OdbcErrorCode.connection);
          }
        }
      });

      test('should_keep_driver_fields_when_pool_health_query_fails', () async {
        final dsn = getTestEnv('ODBC_TEST_DSN')!;
        final pool = (await service.poolCreate(
          '$dsn;Pool_Test_On_Checkout=false;'
          'Pool_Health_Check_Query=SELECT * FROM odbc_fast_531_missing',
          1,
        ))
            .getOrThrow();
        addTearDown(() async => (await service.poolClose(pool)).getOrThrow());
        final error = (await service.poolHealthCheck(pool)).exceptionOrNull()!
            as OdbcError;
        expect(error.sqlState, engine == 'postgres' ? '42P01' : '42S02');
      });

      // Requires a dedicated, disposable database with a table named
      // bulk_diagnostics(n INT PRIMARY KEY). Only touch the generated test key.
      if (getTestEnv('ODBC_E2E_BULK_DIAGNOSTICS') == '1') {
        test('should_preserve_partial_bulk_diagnostics', () async {
          final dsn = getTestEnv('ODBC_TEST_DSN')!;
          for (final api in [locator.syncService, service]) {
            (await api.initialize()).getOrThrow();
            final pool = (await api.poolCreate(dsn, 2)).getOrThrow();
            final key = DateTime.now().microsecondsSinceEpoch % 1000000000;
            final values = Int32List.fromList([key, key]);
            final payload = BulkInsertBuilder()
                .table('bulk_diagnostics')
                .addColumnInt32('n', values)
                .build();
            try {
              final result = await api.bulkInsertParallel(
                pool,
                'bulk_diagnostics',
                ['n'],
                payload,
                2,
                parallelism: 2,
              );
              final error = result.exceptionOrNull();
              expect(error, isA<BulkPartialFailureError>());
              final partial = error! as BulkPartialFailureError;
              expect(partial.rowsInsertedBeforeFailure, 1);
              expect(partial.failedChunks, 1);
              expect(
                partial.sqlState,
                engine == 'postgres' ? '23505' : '23000',
              );
              expect(partial.nativeCode, isNotNull);
              expect(partial.detail, contains('chunk['));
              // Both chunks now hit the same key. Verify secondary evidence
              // survives isolate transport and no additional rows are reported.
              final repeated = await api.bulkInsertParallel(
                pool,
                'bulk_diagnostics',
                ['n'],
                payload,
                2,
                parallelism: 2,
              );
              final both =
                  repeated.exceptionOrNull()! as BulkPartialFailureError;
              expect(both.rowsInsertedBeforeFailure, 0);
              expect(both.failedChunks, 2);
              final second = both.details.secondaryErrors.single;
              expect(second.sqlState, partial.sqlState);
              expect(second.nativeCode, partial.nativeCode);
              expect(partial.details.outcomeUnknown, isTrue);
              final rows = (await service.executeQueryParamValues(
                id,
                'SELECT COUNT(*) FROM bulk_diagnostics WHERE n=?',
                [ParamValueInt32(key)],
              ))
                  .getOrThrow();
              expect(rows.rows.single.single.toString(), '1');
            } finally {
              (await api.poolClose(pool)).getOrThrow();
              (await service.executeQueryParamValues(
                id,
                'DELETE FROM bulk_diagnostics WHERE n=?',
                [ParamValueInt32(key)],
              ))
                  .getOrThrow();
            }
          }
        });
      }

      if (engine == 'postgres') {
        test('should_apply_read_only_before_driver_savepoints', () async {
          final tx = (await service.beginTransaction(
            id,
            isolationLevel: IsolationLevel.repeatableRead,
            accessMode: TransactionAccessMode.readOnly,
          ))
              .getOrThrow();
          try {
            final result = (await service.executeQuery(
              "SELECT current_setting('transaction_read_only'), "
              "current_setting('transaction_isolation')",
              connectionId: id,
            ))
                .getOrThrow();
            expect(result.rows.single, ['on', 'repeatable read']);
          } finally {
            (await service.rollbackTransaction(id, tx)).getOrThrow();
          }
        });
      }
      if (engine == 'mssql') {
        test('should_distinguish_suppression_from_a_real_zero', () async {
          // Table variables live only for the duration of their own batch.
          const sql = 'DECLARE @t TABLE (n int); ';
          final zero = (await service.executeQueryMultiFull(
            id,
            '${sql}SET NOCOUNT OFF; DELETE FROM @t;',
          ))
              .getOrThrow();
          expect(zero.items.single.knownRowCount, 0);
          final mixed = (await service.executeQueryMultiFull(
            id,
            '${sql}SET NOCOUNT OFF; INSERT INTO @t VALUES (1),(2); '
            'SELECT COUNT(*) AS n FROM @t; DELETE FROM @t WHERE n=3;',
          ))
              .getOrThrow();
          expect(mixed.items.map((item) => item.knownRowCount), [2, null, 0]);
          expect(mixed.items[1].rowCountStatus, isNull);
          expect(mixed.items[1].resultSet!.rows.single.single.toString(), '2');
          final suppressed = (await service.executeQueryMultiParamValues(
            id,
            '${sql}SET NOCOUNT ON; INSERT INTO @t VALUES (?);',
            [const ParamValueInt32(1)],
          ))
              .getOrThrow();
          expect(suppressed.rowCounts, [0]);
          expect(suppressed.items.single.knownRowCount, isNull);
          expect(
            suppressed.items.single.rowCountStatus,
            RowCountStatus.suppressed,
          );
        });
      }
    },
    skip: enabled
        ? false
        : 'Set ODBC_E2E_TRANSACTION_EVIDENCE to postgres or mssql '
            'and ODBC_TEST_DSN to an isolated database.',
  );
}
