import 'dart:typed_data';

import 'package:odbc_fast/infrastructure/native/async_native_odbc_connection.dart';
import 'package:odbc_fast/infrastructure/native/native_odbc_connection.dart';
import 'package:odbc_fast/odbc_fast.dart' hide DatabaseType;
import 'package:test/test.dart';

import '../helpers/load_env.dart';
import '../helpers/recording_telemetry_repository.dart';

void main() {
  loadTestEnv();
  final engine = getTestEnv('ODBC_CONTRACT_DB');
  final postgres = engine == 'postgres';
  for (final async in [false, true]) {
    group(
      'instrumented service async=$async',
      () {
        late RecordingTelemetryRepository sink;
        late IOdbcService api;
        late IOdbcRepository repo;
        late String dsn;
        late String id;

        setUp(() async {
          expect(skipUnlessE2eTest(), isNull);
          expect(engine, anyOf('postgres', 'mssql'));
          dsn = getTestEnv('ODBC_TEST_DSN')!;
          expect(
            getTestDatabaseType(),
            postgres ? DatabaseType.postgresql : DatabaseType.sqlServer,
          );
          sink = RecordingTelemetryRepository();
          final locator = ServiceLocator()
            ..initialize(
              useAsync: async,
              telemetry: SimpleTelemetryService(sink),
            );
          addTearDown(locator.shutdown);
          api = locator.service;
          repo = locator.repository;
          (await api.initialize()).getOrThrow();
          id = (await api.connect(dsn)).getOrThrow().id;
          addTearDown(() async => (await api.disconnect(id)).getOrThrow());
        });

        const sql = 'SELECT CAST(? AS INT) AS n';
        const named = 'SELECT CAST(:number AS INT) AS n';
        const params = [ParamValueInt32(42)];
        const args = {'number': 42};

        test('should_reassemble_fragmented_results_across_native_stream_modes',
            () async {
          const query = 'SELECT 11 AS n UNION ALL SELECT 22 ORDER BY n';
          final worker = async ? AsyncNativeOdbcConnection() : null;
          final native = async ? null : NativeOdbcConnection();
          addTearDown(() {
            worker?.dispose();
            native?.dispose();
          });
          expect(await worker?.initialize() ?? native!.initialize(), isTrue);
          final connection = await worker?.connect(dsn) ?? native!.connect(dsn);
          expect(connection, greaterThan(0));
          addTearDown(() async {
            expect(
              await worker?.disconnect(connection) ??
                  native!.disconnect(connection),
              isTrue,
            );
          });
          final buffered =
              worker?.streamQueryBuffer(connection, query, chunkSize: 7) ??
                  native!.streamQueryBuffer(connection, query, chunkSize: 7);
          final reference =
              (await buffered.toList()).expand((b) => b.rows).toList();
          expect(reference.map((r) => r.single.toString()), ['11', '22']);
          for (final mode in ResultEncoding.values) {
            final stream = worker?.streamAsync(
                  connection,
                  query,
                  fetchSize: 1,
                  chunkSize: 7,
                  resultEncodingWire: mode.wireCode,
                ) ??
                native!.streamAsync(
                  connection,
                  query,
                  fetchSize: 1,
                  chunkSize: 7,
                  resultEncoding: mode,
                );
            final batches = await stream.toList();
            expect(
              batches.expand((b) => b.rows).map((r) => r.single.toString()),
              ['11', '22'],
            );
          }
        });

        test('should_retain_bound_values_when_reusing_statements', () async {
          final stmt = (await api.prepare(id, sql)).getOrThrow();
          final other = (await api.prepareNamed(id, named)).getOrThrow();
          try {
            for (final value in [42, -1]) {
              final result = (await api.executePreparedParamValues(
                id,
                stmt,
                [ParamValueInt32(value)],
                null,
              ))
                  .getOrThrow();
              final byName = (await api.executePreparedNamed(
                id,
                other,
                {'number': value},
                null,
              ))
                  .getOrThrow();
              expect(result.rows.single.single.toString(), '$value');
              expect(byName.rows, result.rows);
            }
            expect(
              (await api.cancelStatement(id, stmt)).exceptionOrNull(),
              isA<UnsupportedFeatureError>(),
            );
            (await api.getPreparedStatementsMetrics()).getOrThrow();
          } finally {
            (await api.closeStatement(id, stmt)).getOrThrow();
            (await api.closeStatement(id, other)).getOrThrow();
          }
          expect(
            sink.traces.map((t) => t.name),
            contains('ODBC.executePreparedNamed'),
          );
        });

        test('should_preserve_rows_when_switching_encoding_or_streaming',
            () async {
          final result =
              (await api.executeQueryNamed(id, named, args)).getOrThrow();
          expect(result.rows.single.single.toString(), '42');
          final bound =
              (await api.executeQueryParamValues(id, sql, params)).getOrThrow();
          expect(bound.rows, result.rows);
          final rows = await api
              .streamQueryNamed(id, named, args, fetchSize: 1)
              .toList();
          expect(rows.single.getOrThrow().rows, result.rows);
          final columnar = (await api.executeQueryColumnarParamValues(
            id,
            sql,
            params: params,
          ))
              .getOrThrow();
          expect(columnar.rowCount, 1);
          const two = 'SELECT 1 AS n UNION ALL SELECT 2';
          final batches =
              await api.streamQueryColumnar(id, two, fetchSize: 1).toList();
          expect(
            batches.fold<int>(0, (n, b) => n + b.getOrThrow().rowCount),
            2,
          );
          final normal = await api.streamQuery(id, two, fetchSize: 1).toList();
          expect(normal.expand((c) => c.getOrThrow().rows).length, 2);
        });

        test('should_restore_connection_after_savepoint_and_completion',
            () async {
          final tx = (await api.beginTransaction(
            id,
            savepointDialect:
                postgres ? SavepointDialect.sql92 : SavepointDialect.sqlServer,
          ))
              .getOrThrow();
          (await api.createSavepoint(id, tx, 'sp_contract')).getOrThrow();
          (await api.rollbackToSavepoint(id, tx, 'sp_contract')).getOrThrow();
          if (postgres) {
            (await api.releaseSavepoint(id, tx, 'sp_contract')).getOrThrow();
          }
          (await api.rollbackTransaction(id, tx)).getOrThrow();
          final next = (await api.beginTransaction(id)).getOrThrow();
          (await api.commitTransaction(id, next)).getOrThrow();
          final value = await api.runInTransaction(
            id,
            (_) => api.executeQuery('SELECT 7 AS n', connectionId: id),
          );
          expect(value.getOrThrow().rows.single.single.toString(), '7');
        });

        test('should_reuse_idle_pool_after_release_and_resize', () async {
          final pool = (await api.poolCreate(dsn, 2)).getOrThrow();
          addTearDown(() async => (await api.poolClose(pool)).getOrThrow());
          expect((await api.poolHealthCheck(pool)).getOrThrow(), isTrue);
          final conn = (await api.poolGetConnection(pool)).getOrThrow();
          try {
            final result =
                (await api.executeQuery('SELECT 1 AS n', connectionId: conn.id))
                    .getOrThrow();
            expect(result.rows.single.single.toString(), '1');
            expect(
              (await api.poolGetStateDetailed(pool)).getOrThrow(),
              isNotEmpty,
            );
          } finally {
            (await api.poolReleaseConnection(conn.id)).getOrThrow();
          }
          expect(
            (await api.poolGetState(pool)).getOrThrow().idle,
            greaterThan(0),
          );
          (await api.poolSetSize(pool, 3)).getOrThrow();
          expect((await api.poolHealthCheck(pool)).getOrThrow(), isTrue);
        });

        test('should_record_metadata_operations_without_exporting_credentials',
            () async {
          (await api.validateConnectionString(dsn)).getOrThrow();
          expect((await api.getVersion()).getOrThrow(), isNotEmpty);
          expect(
            (await api.getDriverCapabilities(dsn)).getOrThrow(),
            isNotEmpty,
          );
          (await api.getConnectionDbmsInfo(id)).getOrThrow();
          (await api.getMetrics()).getOrThrow();
          (await api.metadataCacheEnable(maxEntries: 16, ttlSeconds: 30))
              .getOrThrow();
          (await api.metadataCacheStats()).getOrThrow();
          (await api.clearMetadataCache()).getOrThrow();
          (await api.clearStatementCache()).getOrThrow();
          (await api.clearAllStatements()).getOrThrow();
          (await api.setAuditEnabled(enabled: true)).getOrThrow();
          try {
            (await api.getAuditStatus()).getOrThrow();
            (await api.getAuditEvents(limit: 3)).getOrThrow();
            (await api.clearAuditEvents()).getOrThrow();
          } finally {
            (await api.setAuditEnabled(enabled: false)).getOrThrow();
          }
          expect(sink.traces.map((t) => t.name), contains('ODBC.getMetrics'));
          for (final trace in sink.traces) {
            expect(trace.attributes.toString().contains(dsn), isFalse);
          }
        });

        test('should_return_catalog_metadata_for_system_tables', () async {
          final table = postgres ? 'pg_class' : 'objects';
          expect((await api.catalogTypeInfo(id)).getOrThrow().rows, isNotEmpty);
          (await api.catalogTables(
            connectionId: id,
            schema: postgres ? 'pg_catalog' : 'sys',
          ))
              .getOrThrow();
          (await api.catalogColumns(id, table)).getOrThrow();
          (await api.catalogPrimaryKeys(id, table)).getOrThrow();
          (await api.catalogForeignKeys(id, table)).getOrThrow();
          (await api.catalogIndexes(id, table)).getOrThrow();
        });

        test('should_preserve_result_and_release_async_request', () async {
          final request =
              (await api.executeAsyncStart(id, 'SELECT 81 AS n')).getOrThrow();
          try {
            final timer = Stopwatch()..start();
            var status = (await api.asyncPoll(request)).getOrThrow();
            while (status == 0 && timer.elapsed < const Duration(seconds: 5)) {
              await Future<void>.delayed(const Duration(milliseconds: 10));
              status = (await api.asyncPoll(request)).getOrThrow();
            }
            expect(status, 1);
            final result = (await api.asyncGetResult(request)).getOrThrow();
            expect(result.rows.single.single.toString(), '81');
          } finally {
            (await api.asyncFree(request)).getOrThrow();
          }
          expect((await api.asyncCancel(request)).isError(), isTrue);
        });

        if (!postgres) {
          test('should_preserve_nulls_in_direct_and_pooled_bulk_writes',
              () async {
            final table =
                'odbc_contract_${DateTime.now().microsecondsSinceEpoch}';
            (await api.executeQuery(
              'CREATE TABLE [$table] (id INT PRIMARY KEY, '
              'small_n INT NULL, big_n BIGINT NULL, label VARCHAR(30), '
              'amount DECIMAL(12,2), raw_bytes VARBINARY(4), '
              'created DATETIME2)',
              connectionId: id,
            ))
                .getOrThrow();
            addTearDown(
              () async => (await api.executeQuery(
                'DROP TABLE [$table]',
                connectionId: id,
              ))
                  .getOrThrow(),
            );
            final pool = (await api.poolCreate(dsn, 2)).getOrThrow();
            addTearDown(() async => (await api.poolClose(pool)).getOrThrow());
            for (final offset in [0, 2]) {
              const nulls = [false, true];
              final builder = BulkInsertBuilder()
                ..table(table)
                ..addColumnInt32(
                  'id',
                  Int32List.fromList([offset + 1, offset + 2]),
                )
                ..addColumnInt32(
                  'small_n',
                  Int32List.fromList([7, 0]),
                  nullable: true,
                  isNull: nulls,
                )
                ..addColumnInt64(
                  'big_n',
                  Int64List.fromList([5000000000, 0]),
                  nullable: true,
                  isNull: nulls,
                )
                ..addColumnText(
                  'label',
                  ['alpha', ''],
                  nullable: true,
                  isNull: nulls,
                  maxLen: 30,
                )
                ..addColumnDecimal(
                  'amount',
                  ['32.50', '0'],
                  nullable: true,
                  isNull: nulls,
                  maxLen: 16,
                )
                ..addColumnBinary(
                  'raw_bytes',
                  [
                    Uint8List.fromList([0, 1]),
                    Uint8List(0),
                  ],
                  nullable: true,
                  isNull: nulls,
                  maxLen: 4,
                )
                ..addColumnTimestamp(
                  'created',
                  [DateTime.utc(2026), DateTime.utc(2025)],
                  nullable: true,
                  isNull: nulls,
                );
              final payload = builder.build();
              final result = offset == 0
                  ? await api.bulkInsert(
                      id,
                      table,
                      builder.columnNames,
                      payload,
                      2,
                    )
                  : await api.bulkInsertParallel(
                      pool,
                      table,
                      builder.columnNames,
                      payload,
                      2,
                      parallelism: 2,
                    );
              expect(result.getOrThrow(), 2);
            }
            final result = (await api.executeQuery(
              'SELECT COUNT(*) FROM [$table] WHERE '
              '(id IN (1,3) AND small_n=7 AND big_n=5000000000 '
              "AND label='alpha' AND amount=32.50 "
              'AND raw_bytes=0x0001 AND YEAR(created)=2026) '
              'OR (id IN (2,4) AND small_n IS NULL '
              'AND big_n IS NULL AND label IS NULL AND amount IS NULL '
              'AND raw_bytes IS NULL AND created IS NULL)',
              connectionId: id,
            ))
                .getOrThrow();
            expect(result.rows.single.single.toString(), '4');
          });
        }

        test('should_keep_connection_overloads_equivalent_across_encodings',
            () async {
          final conn = (await repo.connect(dsn)).getOrThrow();
          addTearDown(
            () async => (await repo.disconnect(conn.id)).getOrThrow(),
          );
          final stmt = (await repo.prepare(conn.id, sql)).getOrThrow();
          addTearDown(
            () async => (await repo.closeStatement(conn.id, stmt)).getOrThrow(),
          );
          for (final result in [
            await repo.executeQueryParamValuesFromObjectsFor(conn, sql, [42]),
            await repo.executeQueryNamedFor(conn, named, args),
            await repo.executeQueryDirectedParamsFor(
              conn,
              sql,
              const [DirectedParam(value: 42)],
            ),
            await repo.executePreparedParamValuesFromObjectsFor(
              conn,
              stmt,
              [42],
              null,
            ),
            await repo.executeQueryParamBuffer(
              conn.id,
              sql,
              serializeParams(params),
            ),
            await repo.streamQueryFor(conn, 'SELECT 42 AS n').first,
            await repo.streamQueryNamedFor(conn, named, args).first,
          ]) {
            expect(result.getOrThrow().rows.single.single.toString(), '42');
          }
          for (final result in [
            await repo.executeQueryColumnarParamValuesFor(
              conn,
              sql,
              params: params,
            ),
            await repo
                .executeQueryColumnarFromObjectsFor(conn, sql, params: [42]),
          ]) {
            expect(result.getOrThrow().rowCount, 1);
          }
          final multi = (await repo
                  .executeQueryMultiParamValuesFromObjectsFor(conn, sql, [42]))
              .getOrThrow();
          expect(
            multi.items.single.resultSet!.rows.single.single.toString(),
            '42',
          );
          final items = await repo
              .streamQueryMultiBatchesFor(conn, 'SELECT 42 AS n')
              .toList();
          expect(items, isNotEmpty);
          expect(items.every((item) => item.isSuccess()), isTrue);
        });

        test('should_report_native_failures_and_reuse_the_connection',
            () async {
          const missing = 'SELECT * FROM missing_contract_table_49';
          final conn = (await repo.connect(dsn)).getOrThrow();
          addTearDown(
            () async => (await repo.disconnect(conn.id)).getOrThrow(),
          );
          final failed = [
            (await repo.executeQuery(conn.id, missing)).exceptionOrNull(),
            (await repo.executeQueryParamBuffer(conn.id, missing, Uint8List(0)))
                .exceptionOrNull(),
            (await repo.executeQueryParamValues(conn.id, missing, const []))
                .exceptionOrNull(),
            (await repo.executeQueryColumnarParamValues(
              conn.id,
              missing,
              const [],
            ))
                .exceptionOrNull(),
            (await repo.executeQueryMultiFull(conn.id, missing))
                .exceptionOrNull(),
            (await repo
                    .executeQueryMultiParamValues(conn.id, missing, const []))
                .exceptionOrNull(),
            (await repo.streamQueryMultiBatchesFor(conn, missing).single)
                .exceptionOrNull(),
            (await repo.streamQueryColumnarFor(conn, missing).single)
                .exceptionOrNull(),
            (await repo.streamQueryFor(conn, missing).single).exceptionOrNull(),
          ];
          expect(failed, everyElement(isA<OdbcError>()));
          expect(
            (await repo.executeQueryFor(conn, 'SELECT 1 AS n'))
                .getOrThrow()
                .rowCount,
            1,
          );
        });

        if (postgres) {
          test('should_recover_and_resolve_a_prepared_postgres_branch',
              () async {
            final xid = Xid.fromStrings(
              gtrid: 'resume-${DateTime.now().microsecondsSinceEpoch}',
              bqual: 'probe',
            );
            final session = (await repo.connect(dsn)).getOrThrow();
            try {
              final transaction =
                  (await repo.xaStart(session.id, xid)).getOrThrow();
              expect(await transaction.end(), isTrue);
              expect(await transaction.prepare(), isTrue);
            } finally {
              (await repo.disconnect(session.id)).getOrThrow();
            }
            try {
              expect((await repo.xaRecover(id)).getOrThrow(), contains(xid));
              final adopted =
                  (await repo.xaResumePrepared(id, xid)).getOrThrow();
              expect(await adopted.rollbackPrepared(), isTrue);
              expect(
                (await repo.xaRecover(id)).getOrThrow(),
                isNot(contains(xid)),
              );
            } finally {
              if ((await repo.xaRecover(id)).getOrThrow().contains(xid)) {
                final cleanup =
                    (await repo.xaResumePrepared(id, xid)).getOrThrow();
                expect(await cleanup.rollbackPrepared(), isTrue);
              }
            }
          });
          test('should_complete_postgres_xa_with_no_orphan_branch', () async {
            final xid = Xid.fromStrings(
              gtrid: 'contract-${DateTime.now().microsecondsSinceEpoch}',
              bqual: 'test',
            );
            for (final onePhase in [true, false]) {
              final result = await api.runInXaTransaction(
                id,
                xid,
                (_) => api.executeQuery('SELECT 42 AS n', connectionId: id),
                onePhase: onePhase,
              );
              expect(result.getOrThrow().rows.single.single.toString(), '42');
              expect(
                (await api.xaRecover(id)).getOrThrow(),
                isNot(contains(xid)),
              );
            }
          });
        } else {
          test('should_preserve_order_across_multi_result_apis', () async {
            const query = 'SELECT 42 AS n; SELECT 99 AS n';
            const bound = '$sql; SELECT 99 AS n';
            expect(
              (await api.executeQueryMulti(id, query))
                  .getOrThrow()
                  .rows
                  .single
                  .single
                  .toString(),
              '42',
            );
            final full =
                (await api.executeQueryMultiFull(id, query)).getOrThrow();
            final values =
                (await api.executeQueryMultiParamValues(id, bound, params))
                    .getOrThrow();
            for (final result in [full, values]) {
              expect(
                result.items
                    .map((i) => i.resultSet!.rows.single.single.toString()),
                ['42', '99'],
              );
            }
            for (final stream in [
              api.streamQueryMulti(id, query),
              api.streamQueryMultiParamValues(id, bound, params),
            ]) {
              final items = await stream.toList();
              expect(
                items.map(
                  (i) =>
                      i.getOrThrow().resultSet!.rows.single.single.toString(),
                ),
                ['42', '99'],
              );
            }
            for (final stream in [
              api.streamQueryMultiBatches(id, query),
              api.streamQueryMultiBatchesParamValues(id, bound, params),
            ]) {
              final items = await stream.toList();
              expect(
                items.map(
                  (i) =>
                      i.getOrThrow().resultSet!.rows.single.single.toString(),
                ),
                ['42', '99'],
              );
            }
          });
        }
      },
      skip: engine == null
          ? 'Requires ODBC_CONTRACT_DB and disposable ODBC_TEST_DSN'
          : false,
    );
  }
}
