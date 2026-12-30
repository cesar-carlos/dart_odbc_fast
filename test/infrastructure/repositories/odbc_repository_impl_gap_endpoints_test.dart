import 'dart:async';
import 'dart:typed_data';

import 'package:odbc_fast/application/repositories/odbc_repository_extensions.dart';
import 'package:odbc_fast/domain/entities/connection_options.dart';
import 'package:odbc_fast/domain/entities/isolation_level.dart';
import 'package:odbc_fast/domain/entities/odbc_metrics.dart'
    show OdbcMetrics, PreparedStatementMetrics;
import 'package:odbc_fast/domain/entities/result_encoding.dart';
import 'package:odbc_fast/domain/entities/xid.dart';
import 'package:odbc_fast/domain/errors/odbc_error.dart';
import 'package:odbc_fast/infrastructure/native/async_native_odbc_connection.dart';
import 'package:odbc_fast/infrastructure/native/errors/structured_error.dart';
import 'package:odbc_fast/infrastructure/native/pool_options.dart';
import 'package:odbc_fast/infrastructure/native/protocol/param_value.dart';
import 'package:odbc_fast/infrastructure/repositories/odbc_repository_impl.dart';
import 'package:test/test.dart';

class _FakeAsyncNativeForGapErrors extends AsyncNativeOdbcConnection {
  _FakeAsyncNativeForGapErrors() : super(requestTimeout: Duration.zero);

  int beginResult = 0;
  String errorMessage = 'native error';
  StructuredError? globalStructuredError;
  StructuredError? connectionStructuredError;

  bool initializeSuccess = true;

  /// When true, [connect] returns 0 to trigger connection failure mapping.
  bool connectReturnsZero = false;

  bool poolSetSizeSuccess = true;

  /// When false, [disconnect] surfaces [ConnectionError] from the repository.
  bool disconnectSuccess = true;

  /// Non-zero means failure in [OdbcRepositoryImpl.clearAllStatements].
  int clearAllStatementsCode = 0;
  int streamMultiStartBatchedResult = 0;
  Uint8List? executeQueryMultiResult = Uint8List(0);
  Completer<Uint8List?>? pendingQuery;

  /// Return value for [xaStart]; `0` maps to repository QueryError.
  int xaStartResult = 7;

  /// Native handles increment each call so each logical connection gets a
  /// distinct string id (`nativeId.toString()` in the repository).
  int _nextNativeConn = 41;

  @override
  Future<bool> initialize() async => initializeSuccess;

  @override
  Future<int> connect(String connectionString, {int timeoutMs = 0}) async {
    if (connectReturnsZero) return 0;
    return ++_nextNativeConn;
  }

  @override
  Future<int> beginTransaction(
    int connectionId,
    int isolationLevel, {
    int savepointDialect = 0,
    int accessMode = 0,
    int lockTimeoutMs = 0,
  }) async =>
      beginResult;

  @override
  Future<String?> validateConnectionString(String connectionString) async =>
      'rejected by fake';

  @override
  Future<int> prepare(
    int connectionId,
    String sql, {
    int timeoutMs = 0,
  }) async =>
      100;

  @override
  Future<String> getError() async => errorMessage;

  @override
  Future<Uint8List?> executeQueryParams(
    int connectionId,
    String sql,
    List<ParamValue> params, {
    int? maxBufferBytes,
    int? initialBufferBytes,
    Duration? timeout,
    ResultEncoding resultEncoding = ResultEncoding.rowMajor,
    int fetchSize = 0,
  }) async =>
      null;

  @override
  Future<Uint8List?> executeQueryParamBuffer(
    int connectionId,
    String sql,
    Uint8List? paramBuffer, {
    int? maxBufferBytes,
    int? initialBufferBytes,
    Duration? timeout,
    ResultEncoding resultEncoding = ResultEncoding.rowMajor,
    int fetchSize = 0,
  }) async =>
      pendingQuery?.future;

  @override
  Future<StructuredError?> getStructuredError() async => globalStructuredError;

  @override
  Future<StructuredError?> getStructuredErrorForConnection(
    int connectionId,
  ) async =>
      connectionStructuredError;

  @override
  Future<String?> getDriverCapabilitiesJson(String connectionString) async =>
      '{invalid_json';

  @override
  Future<String?> getConnectionDbmsInfoJson(int connectionId) async =>
      '{invalid_json';

  @override
  Future<void> setLogLevel(int level) async {}

  @override
  Future<int> clearAllStatements() async => clearAllStatementsCode;

  @override
  Future<bool> poolSetSize(int poolId, int newMaxSize) async =>
      poolSetSizeSuccess;

  @override
  Future<int> poolCreate(
    String connectionString,
    int maxSize, {
    PoolOptions? options,
  }) async =>
      0;

  @override
  Future<bool> commitTransaction(int txnId) async => false;

  @override
  Future<bool> rollbackTransaction(int txnId) async => false;

  @override
  Future<bool> createSavepoint(int txnId, String name) async => false;

  @override
  Future<bool> rollbackToSavepoint(int txnId, String name) async => false;

  @override
  Future<bool> releaseSavepoint(int txnId, String name) async => false;

  @override
  Future<int> xaStart(int connectionId, Xid xid) async => xaStartResult;

  @override
  Future<Uint8List?> catalogTables(
    int connectionId, {
    String catalog = '',
    String schema = '',
    int? initialBufferBytes,
    int? maxBufferBytes,
  }) async =>
      null;

  @override
  Future<Uint8List?> catalogColumns(
    int connectionId,
    String table, {
    int? initialBufferBytes,
    int? maxBufferBytes,
  }) async =>
      null;

  @override
  Future<Uint8List?> catalogTypeInfo(
    int connectionId, {
    int? initialBufferBytes,
    int? maxBufferBytes,
  }) async =>
      null;

  @override
  Future<Uint8List?> catalogPrimaryKeys(
    int connectionId,
    String table, {
    int? initialBufferBytes,
    int? maxBufferBytes,
  }) async =>
      null;

  @override
  Future<Uint8List?> catalogForeignKeys(
    int connectionId,
    String table, {
    int? initialBufferBytes,
    int? maxBufferBytes,
  }) async =>
      null;

  @override
  Future<Uint8List?> catalogIndexes(
    int connectionId,
    String table, {
    int? initialBufferBytes,
    int? maxBufferBytes,
  }) async =>
      null;

  @override
  Future<int> bulkInsertArray(
    int connectionId,
    String table,
    List<String> columns,
    Uint8List dataBuffer,
    int rowCount,
  ) async =>
      -1;

  @override
  Future<int> poolGetConnection(int poolId) async => 0;

  @override
  Future<bool> poolHealthCheck(int poolId) async => false;

  @override
  Future<bool> closeStatement(int stmtId) async => true;

  @override
  Future<bool> cancelStatement(int stmtId) async => true;

  @override
  Future<bool> disconnect(int connectionId) async => disconnectSuccess;

  @override
  Future<({int size, int idle})?> poolGetState(int poolId) async => null;

  @override
  Future<bool> poolClose(int poolId) async => false;

  @override
  Future<bool> clearAuditEvents() async => false;

  @override
  Future<bool> setAuditEnabled({required bool enabled}) async => false;

  @override
  Future<OdbcMetrics?> getMetrics() async => null;

  @override
  Future<Map<String, String>?> getVersion() async => null;

  @override
  Future<PreparedStatementMetrics?> getCacheMetrics() async => null;

  @override
  Future<bool> clearStatementCache() async => false;

  @override
  Future<bool> metadataCacheEnable({
    required int maxEntries,
    required int ttlSeconds,
  }) async =>
      false;

  @override
  Future<bool> clearMetadataCache() async => false;

  @override
  Future<String?> getAuditStatusJson() async => '[]';

  @override
  Future<String?> getAuditEventsJson({int limit = 0}) async => '{}';

  @override
  Future<String?> getMetadataCacheStatsJson() async => '{bad_json';

  @override
  Future<String?> poolGetStateJson(int poolId) async => '{bad_json';

  @override
  Future<int> executeAsyncStart(int connectionId, String sql) async => 0;

  @override
  Future<int> streamStartAsync(
    int connectionId,
    String sql, {
    int fetchSize = 1000,
    int chunkSize = 64 * 1024,
    int resultEncodingWire = 0,
  }) async =>
      0;

  @override
  Future<int> asyncPoll(int asyncRequestId) async => 1;

  @override
  Future<Uint8List?> asyncGetResult(
    int asyncRequestId, {
    int? maxBufferBytes,
    int? initialBufferBytes,
  }) async =>
      null;

  @override
  Future<bool> asyncCancel(int asyncRequestId) async => false;

  @override
  Future<bool> asyncFree(int asyncRequestId) async => false;

  @override
  Future<bool> streamCancel(int streamId) async => false;

  @override
  Future<int> streamPollAsync(int streamId) async => 7;

  @override
  Future<Uint8List?> executeQueryMulti(
    int connectionId,
    String sql, {
    int? initialBufferBytes,
    int? maxBufferBytes,
    int fetchSize = 0,
  }) async =>
      pendingQuery == null ? executeQueryMultiResult : pendingQuery!.future;

  @override
  Future<int> streamMultiStartBatched(
    int connectionId,
    String sql, {
    int fetchSize = 1000,
    int chunkSize = 64 * 1024,
    int resultEncodingWire = 0,
    List<int> serializedParams = const <int>[],
  }) async =>
      streamMultiStartBatchedResult;

  @override
  Future<int> streamMultiStartAsync(
    int connectionId,
    String sql, {
    int fetchSize = 1000,
    int chunkSize = 64 * 1024,
    int resultEncodingWire = 0,
    List<int> serializedParams = const <int>[],
  }) async =>
      streamMultiStartBatchedResult;

  @override
  Future<Uint8List?> executeQueryMultiParams(
    int connectionId,
    String sql,
    Uint8List? paramsBuffer, {
    int? initialBufferBytes,
    int? maxBufferBytes,
    int fetchSize = 0,
  }) async =>
      pendingQuery?.future;

  @override
  Future<String?> detectDriver(String connectionString) async => 'TestDriver';

  @override
  void dispose() {}
}

/// [poolGetConnection] returns a non-zero id; [poolReleaseConnection] fails.
class _FakePoolReleaseConnectionFails extends _FakeAsyncNativeForGapErrors {
  @override
  Future<int> poolGetConnection(int poolId) async => 200;

  @override
  Future<bool> poolReleaseConnection(int connectionId) async => false;
}

class _FakePoolBeginTransactionSucceeds extends _FakeAsyncNativeForGapErrors {
  int? lastBeginConnectionId;

  @override
  Future<int> poolGetConnection(int poolId) async => 200;

  @override
  Future<int> beginTransaction(
    int connectionId,
    int isolationLevel, {
    int savepointDialect = 0,
    int accessMode = 0,
    int lockTimeoutMs = 0,
  }) async {
    lastBeginConnectionId = connectionId;
    return 300;
  }
}

class _FailingWorker extends _FakeAsyncNativeForGapErrors {
  final fault = Exception('worker unavailable');
  bool unavailable = true;
  String? payload;

  T _response<T>(T value) {
    if (unavailable) throw fault;
    return value;
  }

  @override
  Future<OdbcMetrics?> getMetrics() async => throw fault;

  @override
  Future<Map<String, String>?> getVersion() async => throw fault;

  @override
  Future<String?> validateConnectionString(String connectionString) async =>
      throw fault;

  @override
  Future<String?> getDriverCapabilitiesJson(String connectionString) async =>
      throw fault;

  @override
  Future<String?> getConnectionDbmsInfoJson(int connectionId) async =>
      throw fault;

  @override
  Future<void> setLogLevel(int level) async => throw fault;

  @override
  Future<bool> setAuditEnabled({required bool enabled}) async => throw fault;

  @override
  Future<bool> clearAuditEvents() async => throw fault;

  @override
  Future<bool> metadataCacheEnable({
    required int maxEntries,
    required int ttlSeconds,
  }) async =>
      throw fault;

  @override
  Future<bool> clearMetadataCache() async => throw fault;

  @override
  Future<int> xaStart(int connectionId, Xid xid) async => throw fault;

  @override
  Future<String?> getAuditStatusJson() async => _response(payload);
  @override
  Future<String?> getAuditEventsJson({int limit = 0}) async =>
      _response(payload);
  @override
  Future<String?> getMetadataCacheStatsJson() async => _response(payload);
  @override
  Future<List<Xid>?> xaRecover(int connectionId) async => _response(null);
  @override
  Future<int> xaResumePrepared(int connectionId, Xid xid) async => _response(0);
  @override
  Future<int> executeAsyncStart(int connectionId, String sql) async =>
      throw fault;
  @override
  Future<int> streamStartAsync(
    int connectionId,
    String sql, {
    int fetchSize = 1000,
    int chunkSize = 64 * 1024,
    int resultEncodingWire = 0,
  }) async =>
      throw fault;
  @override
  Future<bool> streamCancel(int streamId) async => throw fault;
  @override
  Future<bool> asyncCancel(int asyncRequestId) async => throw fault;
  @override
  Future<bool> asyncFree(int asyncRequestId) async => throw fault;
  @override
  Future<Uint8List?> asyncGetResult(
    int asyncRequestId, {
    int? maxBufferBytes,
    int? initialBufferBytes,
  }) async =>
      throw fault;
  int status = -2;
  @override
  Future<int> streamPollAsync(int streamId) async => _response(status);
  @override
  Future<int> asyncPoll(int asyncRequestId) async => _response(status);
  @override
  Future<Uint8List?> executeQueryMulti(
    int connectionId,
    String sql, {
    int? initialBufferBytes,
    int? maxBufferBytes,
    int fetchSize = 0,
  }) async =>
      throw const QueryError(message: 'multi failed');
  @override
  Future<Uint8List?> executeQueryMultiParams(
    int connectionId,
    String sql,
    Uint8List? paramsBuffer, {
    int? initialBufferBytes,
    int? maxBufferBytes,
    int fetchSize = 0,
  }) async =>
      throw const QueryError(message: 'multi failed');
}

void main() {
  group('repository worker failures', () {
    late _FailingWorker worker;
    late OdbcRepositoryImpl repo;
    late String id;
    final xid = Xid.fromStrings(gtrid: 'recovery');
    setUp(() async {
      worker = _FailingWorker();
      repo = OdbcRepositoryImpl(worker);
      (await repo.initialize()).getOrThrow();
      id = (await repo.connect('DSN=Fake')).getOrThrow().id;
    });
    test('should_keep_the_worker_cause_when_calling_admin_and_xa_operations',
        () async {
      for (final result in [
        await repo.getMetrics(),
        await repo.getVersion(),
        await repo.getDriverCapabilities('DSN=Fake'),
        await repo.getConnectionDbmsInfo(id),
        await repo.setLogLevel(2),
        await repo.getAuditStatus(),
        await repo.getAuditEvents(),
        await repo.metadataCacheStats(),
        await repo.xaStart(id, xid),
        await repo.xaRecover(id),
        await repo.xaResumePrepared(id, xid),
      ]) {
        final error = result.exceptionOrNull();
        expect(error, isA<OdbcError>());
        final details = (error! as OdbcError).details;
        expect(details.cause, same(worker.fault));
        expect(details.stackTrace, isNotNull);
      }
    });
    test('should_distinguish_worker_failure_cancellation_and_poll_errors',
        () async {
      for (final result in [
        await repo.executeAsyncStart(id, 'SELECT 1'),
        await repo.streamStartAsync(id, 'SELECT 1'),
        await repo.asyncPoll(5),
        await repo.streamPollAsync(5),
        await repo.asyncGetResult(5),
        await repo.asyncCancel(5),
        await repo.asyncFree(5),
      ]) {
        final error = result.exceptionOrNull()! as OdbcError;
        expect(error.details.cause, same(worker.fault));
      }
      expect(
        (await repo.cancelStream(5)).exceptionOrNull(),
        isA<UnsupportedFeatureError>(),
      );
      worker.unavailable = false;
      for (final poll in [repo.asyncPoll, repo.streamPollAsync]) {
        worker.status = -2;
        expect((await poll(5)).exceptionOrNull(), isA<CancelledError>());
        worker.status = -1;
        expect((await poll(5)).exceptionOrNull(), isA<QueryError>());
      }
    });
    test('should_keep_typed_failures_for_multi_result_queries', () async {
      for (final result in [
        await repo.executeQueryMultiFull(id, 'SELECT 1'),
        await repo.executeQueryMultiParamValuesFromObjects(
          id,
          'SELECT ?',
          <dynamic>[1],
        ),
      ]) {
        expect(
          result.exceptionOrNull(),
          isA<QueryError>().having((e) => e.message, 'message', 'multi failed'),
        );
      }
    });
    test('should_preserve_validation_and_unsupported_contracts', () async {
      expect(
        (await repo.validateConnectionString('DSN=Fake')).exceptionOrNull(),
        isA<ValidationError>(),
      );
      for (final result in [
        await repo.setAuditEnabled(enabled: true),
        await repo.clearAuditEvents(),
        await repo.metadataCacheEnable(maxEntries: 1, ttlSeconds: 2),
        await repo.clearMetadataCache(),
      ]) {
        expect(
          result.exceptionOrNull(),
          isA<UnsupportedFeatureError>().having(
            (e) => e.message,
            'message',
            contains('worker unavailable'),
          ),
        );
      }
    });
    test('should_distinguish_unavailable_payloads_from_malformed_metadata',
        () async {
      worker.unavailable = false;
      for (final payload in [null, '{truncated']) {
        worker.payload = payload;
        for (final result in [
          await repo.getAuditStatus(),
          await repo.getAuditEvents(),
          await repo.metadataCacheStats(),
        ]) {
          expect(
            result.exceptionOrNull(),
            payload == null
                ? isA<UnsupportedFeatureError>()
                : isA<QueryError>()
                    .having((e) => e.code, 'code', OdbcErrorCode.protocol),
          );
        }
      }
      worker.payload = '[]';
      expect(
        (await repo.metadataCacheStats()).exceptionOrNull(),
        isA<QueryError>().having((e) => e.code, 'code', OdbcErrorCode.protocol),
      );
      expect((await repo.xaRecover(id)).exceptionOrNull(), isA<QueryError>());
      expect(
        (await repo.xaResumePrepared(id, xid)).exceptionOrNull(),
        isA<QueryError>(),
      );
    });
  });
  group('OdbcRepositoryImpl new endpoint error paths', () {
    late _FakeAsyncNativeForGapErrors asyncNative;
    late OdbcRepositoryImpl repository;
    late String connectionId;

    setUp(() async {
      asyncNative = _FakeAsyncNativeForGapErrors();
      repository = OdbcRepositoryImpl(asyncNative);
      await repository.initialize();
      final connResult = await repository.connect('DSN=Fake');
      final connection = connResult.getOrNull();
      expect(connection, isNotNull);
      connectionId = connection!.id;
    });

    test('getDriverCapabilities returns QueryError for invalid JSON', () async {
      final result = await repository.getDriverCapabilities('DSN=Fake');
      expect(result.isSuccess(), isFalse);
      result.fold(
        (_) => fail('Expected failure'),
        (e) {
          expect(e, isA<QueryError>());
          expect((e as QueryError).message, contains('Invalid'));
        },
      );
    });

    test('getConnectionDbmsInfo returns QueryError for invalid JSON', () async {
      final result = await repository.getConnectionDbmsInfo(connectionId);
      expect(result.isSuccess(), isFalse);
      result.fold(
        (_) => fail('Expected failure'),
        (e) {
          expect(e, isA<QueryError>());
          expect((e as QueryError).message, contains('Invalid'));
        },
      );
    });

    test('setLogLevel validates range', () async {
      final high = await repository.setLogLevel(9);
      expect(high.isSuccess(), isFalse);
      high.fold(
        (_) => fail('Expected failure'),
        (e) => expect(e, isA<ValidationError>()),
      );
      final low = await repository.setLogLevel(-1);
      expect(low.isSuccess(), isFalse);
      low.fold(
        (_) => fail('Expected failure'),
        (e) => expect(e, isA<ValidationError>()),
      );
    });

    test(
      'xaStart returns ValidationError when connection id is invalid',
      () async {
        final result = await repository.xaStart(
          'missing-connection',
          Xid.fromStrings(gtrid: 'g'),
        );
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) {
            expect(e, isA<ValidationError>());
            expect(
              (e as ValidationError).message,
              contains('Invalid connection ID'),
            );
          },
        );
      },
    );

    test(
      'xaStart returns QueryError when async xa_start returns zero handle',
      () async {
        asyncNative.xaStartResult = 0;
        final result = await repository.xaStart(
          connectionId,
          Xid.fromStrings(gtrid: 'g'),
        );
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) {
            expect(e, isA<QueryError>());
            expect(
              (e as QueryError).message,
              anyOf(contains('xa_start'), contains('native error')),
            );
          },
        );
      },
    );

    test(
      'executePrepared returns ValidationError when statement id is unknown',
      () async {
        final result = await repository.executePreparedParamValuesFromObjects(
          connectionId,
          99999,
          [],
          null,
        );
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) {
            expect(e, isA<ValidationError>());
            expect(
              (e as ValidationError).message,
              contains('Unknown statement ID'),
            );
          },
        );
      },
    );

    test(
      'executePrepared returns ValidationError when statement belongs to '
      'another connection',
      () async {
        final conn2 = await repository.connect('DSN=Other');
        final id2 = conn2.getOrNull()!.id;
        final prep = await repository.prepare(connectionId, 'SELECT 1');
        final stmtId = prep.getOrNull()!;
        final result = await repository.executePreparedParamValuesFromObjects(
          id2,
          stmtId,
          [],
          null,
        );
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) {
            expect(e, isA<ValidationError>());
            expect(
              (e as ValidationError).message,
              contains('does not belong'),
            );
          },
        );
      },
    );

    test(
      'executePreparedNamed returns ValidationError when statement was not '
      'created with prepareNamed',
      () async {
        final prep = await repository.prepare(connectionId, 'SELECT 1');
        final stmtId = prep.getOrNull()!;
        final result = await repository.executePreparedNamed(
          connectionId,
          stmtId,
          {},
          null,
        );
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) {
            expect(e, isA<ValidationError>());
            expect(
              (e as ValidationError).message,
              contains('prepareNamed'),
            );
          },
        );
      },
    );

    test(
      'executePreparedNamed maps ParameterMissingException to ValidationError',
      () async {
        final prep = await repository.prepareNamed(connectionId, 'SELECT :a');
        final stmtId = prep.getOrNull()!;
        final result = await repository.executePreparedNamed(
          connectionId,
          stmtId,
          {},
          null,
        );
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) {
            expect(e, isA<ValidationError>());
            expect(
              (e as ValidationError).message,
              contains('Missing required parameters'),
            );
          },
        );
      },
    );

    test(
      'closeStatement returns ValidationError when statement id is unknown',
      () async {
        final result = await repository.closeStatement(connectionId, 88888);
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) {
            expect(e, isA<ValidationError>());
            expect(
              (e as ValidationError).message,
              contains('closeStatement'),
            );
          },
        );
      },
    );

    test(
      'closeStatement returns ValidationError when statement belongs to '
      'another connection',
      () async {
        final conn2 = await repository.connect('DSN=CloseStmtOther');
        final id2 = conn2.getOrNull()!.id;
        await repository.prepare(connectionId, 'SELECT 1');
        final result = await repository.closeStatement(id2, 100);
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) {
            expect(e, isA<ValidationError>());
            expect(
              (e as ValidationError).message,
              contains('does not belong'),
            );
          },
        );
      },
    );

    test(
      'cancelStatement returns ValidationError when statement id is unknown',
      () async {
        final result = await repository.cancelStatement(connectionId, 77777);
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) {
            expect(e, isA<ValidationError>());
            expect(
              (e as ValidationError).message,
              contains('cancelStatement'),
            );
          },
        );
      },
    );

    test(
      'cancelStatement returns ValidationError when statement belongs to '
      'another connection',
      () async {
        final conn2 = await repository.connect('DSN=CancelStmtOther');
        final id2 = conn2.getOrNull()!.id;
        await repository.prepare(connectionId, 'SELECT 1');
        final result = await repository.cancelStatement(id2, 100);
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) {
            expect(e, isA<ValidationError>());
            expect(
              (e as ValidationError).message,
              contains('does not belong'),
            );
          },
        );
      },
    );

    test('clearAllStatements succeeds when native returns zero', () async {
      final result = await repository.clearAllStatements();
      expect(result.isSuccess(), isTrue);
    });

    test(
      'clearAllStatements invalidates repository-side prepared statement '
      'metadata',
      () async {
        final prepared = await repository.prepare(connectionId, 'SELECT 1');
        final stmtId = prepared.getOrNull();
        expect(stmtId, isNotNull);

        final clearResult = await repository.clearAllStatements();
        expect(clearResult.isSuccess(), isTrue);

        final executeResult =
            await repository.executePreparedParamValuesFromObjects(
          connectionId,
          stmtId!,
          [],
          null,
        );
        expect(executeResult.isSuccess(), isFalse);
        executeResult.fold(
          (_) => fail('Expected failure'),
          (e) {
            expect(e, isA<ValidationError>());
            expect(
              (e as ValidationError).message,
              contains('Unknown statement ID'),
            );
          },
        );
      },
    );

    test(
      'clearAllStatements returns QueryError when native returns non-zero '
      'code',
      () async {
        asyncNative.clearAllStatementsCode = 7;
        final result = await repository.clearAllStatements();
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<QueryError>()),
        );
      },
    );

    test(
      'streamQueryMulti returns failure without replay when async stream start '
      'returns zero',
      () async {
        asyncNative
          ..streamMultiStartBatchedResult = 0
          ..executeQueryMultiResult = Uint8List(0);

        final items = await repository
            .streamQueryMulti(connectionId, 'SELECT 1')
            .toList();

        expect(items, hasLength(1));
        expect(items.single.exceptionOrNull(), isA<QueryError>());
      },
    );

    test('poolSetSize succeeds when native returns true', () async {
      final result = await repository.poolSetSize(1, 4);
      expect(result.isSuccess(), isTrue);
    });

    test(
      'poolSetSize returns ConnectionError when native returns false',
      () async {
        asyncNative.poolSetSizeSuccess = false;
        final result = await repository.poolSetSize(1, 4);
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<ConnectionError>()),
        );
      },
    );

    test(
      'poolCreate returns ConnectionError when native returns zero pool id',
      () async {
        final result = await repository.poolCreate('DSN=Pool', 3);
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<ConnectionError>()),
        );
      },
    );

    test(
      'commitTransaction returns QueryError when native returns false',
      () async {
        asyncNative.beginResult = 1;
        await repository.beginTransaction(
          connectionId,
          IsolationLevel.readCommitted,
        );
        final result = await repository.commitTransaction(connectionId, 1);
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<QueryError>()),
        );
      },
    );

    test(
      'rollbackTransaction returns QueryError when native returns false',
      () async {
        asyncNative.beginResult = 1;
        await repository.beginTransaction(
          connectionId,
          IsolationLevel.readCommitted,
        );
        final result = await repository.rollbackTransaction(connectionId, 1);
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<QueryError>()),
        );
      },
    );

    test(
      'createSavepoint returns QueryError when native returns false',
      () async {
        asyncNative.beginResult = 9;
        await repository.beginTransaction(
          connectionId,
          IsolationLevel.readCommitted,
        );
        final result = await repository.createSavepoint(connectionId, 9, 'sp');
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<QueryError>()),
        );
      },
    );

    test(
      'rollbackToSavepoint returns QueryError when native returns false',
      () async {
        asyncNative.beginResult = 9;
        await repository.beginTransaction(
          connectionId,
          IsolationLevel.readCommitted,
        );
        final result =
            await repository.rollbackToSavepoint(connectionId, 9, 'sp');
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<QueryError>()),
        );
      },
    );

    test(
      'releaseSavepoint returns QueryError when native returns false',
      () async {
        asyncNative.beginResult = 9;
        await repository.beginTransaction(
          connectionId,
          IsolationLevel.readCommitted,
        );
        final result = await repository.releaseSavepoint(connectionId, 9, 'sp');
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<QueryError>()),
        );
      },
    );

    test(
      'catalogTables returns QueryError when native returns null buffer',
      () async {
        final result = await repository.catalogTables(connectionId);
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<QueryError>()),
        );
      },
    );

    test(
      'catalogColumns returns QueryError when native returns null buffer',
      () async {
        final result = await repository.catalogColumns(connectionId, 't');
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<QueryError>()),
        );
      },
    );

    test(
      'catalogTypeInfo returns QueryError when native returns null buffer',
      () async {
        final result = await repository.catalogTypeInfo(connectionId);
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<QueryError>()),
        );
      },
    );

    test(
      'catalogPrimaryKeys returns QueryError when native returns null buffer',
      () async {
        final result = await repository.catalogPrimaryKeys(connectionId, 't');
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<QueryError>()),
        );
      },
    );

    test(
      'catalogForeignKeys returns QueryError when native returns null buffer',
      () async {
        final result = await repository.catalogForeignKeys(connectionId, 't');
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<QueryError>()),
        );
      },
    );

    test(
      'catalogIndexes returns QueryError when native returns null buffer',
      () async {
        final result = await repository.catalogIndexes(connectionId, 't');
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<QueryError>()),
        );
      },
    );

    test(
      'bulkInsert returns QueryError when native returns negative row count',
      () async {
        final result = await repository.bulkInsert(
          connectionId,
          't',
          const ['c'],
          Uint8List(0),
          0,
        );
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<QueryError>()),
        );
      },
    );

    test(
      'disconnect returns ConnectionError when native returns false',
      () async {
        asyncNative.disconnectSuccess = false;
        final result = await repository.disconnect(connectionId);
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<ConnectionError>()),
        );
      },
    );

    test('poolHealthCheck returns failure with native false', () async {
      // Native false → pool invalid/unhealthy → Failure(ConnectionError).
      final result = await repository.poolHealthCheck(1);
      expect(result.isError(), isTrue);
      expect(result.exceptionOrNull(), isA<ConnectionError>());
    });

    test('closeStatement succeeds when native returns true', () async {
      await repository.prepare(connectionId, 'SELECT 1');
      final result = await repository.closeStatement(connectionId, 100);
      expect(result.isSuccess(), isTrue);
    });

    test('cancelStatement succeeds when native returns true', () async {
      await repository.prepare(connectionId, 'SELECT 1');
      final result = await repository.cancelStatement(connectionId, 100);
      expect(result.isSuccess(), isTrue);
    });

    test(
      'poolGetConnection returns ConnectionError when native returns zero',
      () async {
        final result = await repository.poolGetConnection(1);
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) {
            expect(e, isA<ConnectionError>());
          },
        );
      },
    );

    test(
      'poolGetState returns ConnectionError when native returns null tuple',
      () async {
        final result = await repository.poolGetState(1);
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<ConnectionError>()),
        );
      },
    );

    test(
      'poolClose returns ConnectionError when native returns false',
      () async {
        final result = await repository.poolClose(1);
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<ConnectionError>()),
        );
      },
    );

    test(
      'getMetrics returns QueryError when native returns null metrics',
      () async {
        final result = await repository.getMetrics();
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<QueryError>()),
        );
      },
    );

    test(
      'getVersion returns QueryError when native returns null version map',
      () async {
        final result = await repository.getVersion();
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<QueryError>()),
        );
      },
    );

    test(
      'clearStatementCache returns QueryError when native returns false',
      () async {
        final result = await repository.clearStatementCache();
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<QueryError>()),
        );
      },
    );

    test(
      'getPreparedStatementsMetrics returns QueryError when native returns '
      'null metrics',
      () async {
        final result = await repository.getPreparedStatementsMetrics();
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<QueryError>()),
        );
      },
    );

    test(
      'beginTransaction returns QueryError when native returns zero txn id',
      () async {
        final result = await repository.beginTransaction(
          connectionId,
          IsolationLevel.readCommitted,
        );
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<QueryError>()),
        );
      },
    );

    test(
      'validateConnectionString returns ValidationError when native returns '
      'error text',
      () async {
        final result =
            await repository.validateConnectionString('DSN=ValidateTest');
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) {
            expect(e, isA<ValidationError>());
            expect(
              (e as ValidationError).message,
              'rejected by fake',
            );
          },
        );
      },
    );

    test(
      'setAuditEnabled returns UnsupportedFeatureError when native returns '
      'false',
      () async {
        final result = await repository.setAuditEnabled(enabled: true);
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<UnsupportedFeatureError>()),
        );
      },
    );

    test(
      'clearAuditEvents returns UnsupportedFeatureError when native returns '
      'false',
      () async {
        final result = await repository.clearAuditEvents();
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<UnsupportedFeatureError>()),
        );
      },
    );

    test(
      'metadataCacheEnable returns UnsupportedFeatureError when native '
      'returns false',
      () async {
        final result = await repository.metadataCacheEnable(
          maxEntries: 100,
          ttlSeconds: 60,
        );
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<UnsupportedFeatureError>()),
        );
      },
    );

    test(
      'clearMetadataCache returns UnsupportedFeatureError when native '
      'returns false',
      () async {
        final result = await repository.clearMetadataCache();
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<UnsupportedFeatureError>()),
        );
      },
    );

    test('getAuditStatus returns QueryError for invalid payload format',
        () async {
      final result = await repository.getAuditStatus();
      expect(result.isSuccess(), isFalse);
      result.fold(
        (_) => fail('Expected failure'),
        (e) {
          expect(e, isA<QueryError>());
          expect(
            (e as QueryError).message,
            contains('Invalid audit status payload format'),
          );
        },
      );
    });

    test('getAuditEvents returns QueryError for invalid payload format',
        () async {
      final result = await repository.getAuditEvents();
      expect(result.isSuccess(), isFalse);
      result.fold(
        (_) => fail('Expected failure'),
        (e) {
          expect(e, isA<QueryError>());
          expect(
            (e as QueryError).message,
            contains('Invalid audit events payload format'),
          );
        },
      );
    });

    test('metadataCacheStats returns QueryError for invalid JSON', () async {
      final result = await repository.metadataCacheStats();
      expect(result.isSuccess(), isFalse);
      result.fold(
        (_) => fail('Expected failure'),
        (e) {
          expect(e, isA<QueryError>());
          expect((e as QueryError).message, contains('Invalid'));
        },
      );
    });

    test('poolGetStateDetailed returns QueryError for invalid JSON', () async {
      final result = await repository.poolGetStateDetailed(1);
      expect(result.isSuccess(), isFalse);
      result.fold(
        (_) => fail('Expected failure'),
        (e) {
          expect(e, isA<QueryError>());
          expect((e as QueryError).message, contains('Invalid'));
        },
      );
    });

    test('executeAsyncStart returns failure when native returns zero',
        () async {
      final result =
          await repository.executeAsyncStart(connectionId, 'SELECT 1');
      expect(result.isSuccess(), isFalse);
      result.fold(
        (_) => fail('Expected failure'),
        (e) => expect(e, isA<UnsupportedFeatureError>()),
      );
    });

    test('streamStartAsync returns failure when native returns zero', () async {
      final result =
          await repository.streamStartAsync(connectionId, 'SELECT 1');
      expect(result.isSuccess(), isFalse);
      result.fold(
        (_) => fail('Expected failure'),
        (e) => expect(e, isA<UnsupportedFeatureError>()),
      );
    });

    test(
      'executeQueryParams returns QueryError when native returns null buffer',
      () async {
        final result = await repository.executeQueryParamValuesFromObjects(
          connectionId,
          'SELECT 1',
          <dynamic>[],
        );
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<QueryError>()),
        );
      },
    );

    test(
      'executeQueryParamBuffer returns QueryError when native returns null '
      'buffer',
      () async {
        final result = await repository.executeQueryParamBuffer(
          connectionId,
          'SELECT ?',
          null,
        );
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<QueryError>()),
        );
      },
    );

    for (final operation in ['paramBuffer', 'multi', 'multiParams']) {
      test('should_report_uncertain_timeout_when_${operation}_is_pending',
          () async {
        final pending = Completer<Uint8List?>();
        asyncNative.pendingQuery = pending;
        final connection = (await repository.connect(
          'DSN=Fake',
          options: const ConnectionOptions(
            queryTimeout: Duration(milliseconds: 10),
            blockFetchBatchSize: 64,
            initialResultBufferBytes: 8192,
          ),
        ))
            .getOrNull()!;
        final result = switch (operation) {
          'paramBuffer' => await repository.executeQueryParamBuffer(
              connection.id,
              'SELECT ?',
              serializeParams([const ParamValueInt32(42)]),
            ),
          'multi' => await repository.executeQueryMultiFull(
              connection.id,
              'SELECT 1',
            ),
          _ => await repository.executeQueryMultiParamValuesFromObjects(
              connection.id,
              'SELECT ?',
              [42],
            ),
        };
        pending.complete(Uint8List(0));
        final error = result.exceptionOrNull()! as QueryError;
        expect(error.code, OdbcErrorCode.timeout);
        expect(error.details.outcomeUnknown, isTrue);
        final disconnected = await repository.disconnect(connection.id);
        expect(disconnected.isSuccess(), isTrue);
      });
    }

    test('should_prefer_connection_error_when_param_buffer_returns_null',
        () async {
      asyncNative
        ..connectionStructuredError = StructuredError(
          sqlState: '22003'.codeUnits,
          nativeCode: 8115,
          message: 'out of range',
        )
        ..globalStructuredError = StructuredError(
          sqlState: 'HY000'.codeUnits,
          nativeCode: 1,
          message: 'unrelated diagnostic',
        );
      final result = await repository.executeQueryParamBuffer(
        connectionId,
        'SELECT ?',
        serializeParams([const ParamValueInt32(42)]),
      );
      final error = result.exceptionOrNull()! as QueryError;
      expect(error.sqlState, '22003');
      expect(error.nativeCode, 8115);
    });

    test('detectDriver returns worker driver name', () async {
      final name = await repository.detectDriver('DSN=Any');
      expect(name, 'TestDriver');
    });

    test('asyncPoll returns success with native status', () async {
      final result = await repository.asyncPoll(42);
      expect(result.isSuccess(), isTrue);
      expect(result.getOrNull(), 1);
    });

    test(
      'asyncGetResult returns QueryError when native returns null buffer',
      () async {
        final result = await repository.asyncGetResult(5);
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<QueryError>()),
        );
      },
    );

    test('asyncCancel returns QueryError when native returns false', () async {
      final result = await repository.asyncCancel(3);
      expect(result.isSuccess(), isFalse);
      result.fold(
        (_) => fail('Expected failure'),
        (e) => expect(e, isA<QueryError>()),
      );
    });

    test('asyncFree returns QueryError when native returns false', () async {
      final result = await repository.asyncFree(3);
      expect(result.isSuccess(), isFalse);
      result.fold(
        (_) => fail('Expected failure'),
        (e) => expect(e, isA<QueryError>()),
      );
    });

    test('streamPollAsync returns success with native code', () async {
      final result = await repository.streamPollAsync(9);
      expect(result.isSuccess(), isTrue);
      expect(result.getOrNull(), 7);
    });

    test(
      'cancelStream returns UnsupportedFeatureError when native returns false',
      () async {
        final result = await repository.cancelStream(2);
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<UnsupportedFeatureError>()),
        );
      },
    );

    test(
      'executeQueryMultiFull maps null native buffer to empty multi-result',
      () async {
        final result = await repository.executeQueryMultiFull(
          connectionId,
          'SELECT 1',
        );
        expect(result.isSuccess(), isTrue);
        expect(result.getOrNull()!.items, isEmpty);
      },
    );

    test(
      'executeQueryMultiParams maps null native buffer to failure',
      () async {
        final result = await repository.executeQueryMultiParamValuesFromObjects(
          connectionId,
          'SELECT 1',
          <dynamic>[],
        );
        expect(result.isError(), isTrue);
        expect(result.exceptionOrNull(), isA<QueryError>());
      },
    );

    test(
      'executeQueryNamed returns QueryError when native execute yields null',
      () async {
        final result = await repository.executeQueryNamed(
          connectionId,
          'SELECT :a',
          <String, Object?>{'a': 1},
        );
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<QueryError>()),
        );
      },
    );

    test(
      'validateConnectionString returns ValidationError when string is empty',
      () async {
        final result = await repository.validateConnectionString('');
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) {
            expect(e, isA<ValidationError>());
            expect(
              (e as ValidationError).message,
              contains('cannot be empty'),
            );
          },
        );
      },
    );

    test(
      'getDriverCapabilities returns ValidationError when string is empty',
      () async {
        final result = await repository.getDriverCapabilities('');
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<ValidationError>()),
        );
      },
    );

    test(
      'getConnectionDbmsInfo returns ValidationError for unknown connection '
      'id',
      () async {
        final result =
            await repository.getConnectionDbmsInfo('no-such-connection');
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) {
            expect(e, isA<ValidationError>());
            expect((e as ValidationError).message, contains('Invalid'));
          },
        );
      },
    );

    test(
      'poolCreate returns ValidationError when connection string is empty',
      () async {
        final result = await repository.poolCreate('', 3);
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<ValidationError>()),
        );
      },
    );

    test(
      'poolCreate returns ValidationError when maxSize is not positive',
      () async {
        final result = await repository.poolCreate('DSN=Pool', 0);
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) {
            expect(e, isA<ValidationError>());
            expect(
              (e as ValidationError).message,
              contains('greater than zero'),
            );
          },
        );
      },
    );

    test('poolSetSize returns ValidationError when poolId is not positive',
        () async {
      final result = await repository.poolSetSize(0, 4);
      expect(result.isSuccess(), isFalse);
      result.fold(
        (_) => fail('Expected failure'),
        (e) {
          expect(e, isA<ValidationError>());
          expect((e as ValidationError).message, contains('Invalid pool ID'));
        },
      );
    });

    test(
      'poolSetSize returns ValidationError when newMaxSize is not positive',
      () async {
        final result = await repository.poolSetSize(1, 0);
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) {
            expect(e, isA<ValidationError>());
            expect(
              (e as ValidationError).message,
              contains('greater than zero'),
            );
          },
        );
      },
    );

    test(
      'poolReleaseConnection returns ValidationError for unknown connection '
      'id',
      () async {
        final result =
            await repository.poolReleaseConnection('not-in-repository');
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<ValidationError>()),
        );
      },
    );

    test('asyncPoll returns ValidationError when request id is invalid',
        () async {
      final result = await repository.asyncPoll(0);
      expect(result.isSuccess(), isFalse);
      result.fold(
        (_) => fail('Expected failure'),
        (e) {
          expect(e, isA<ValidationError>());
          expect(
            (e as ValidationError).message,
            contains('async request ID'),
          );
        },
      );
    });

    test(
      'asyncGetResult returns ValidationError when request id is invalid',
      () async {
        final result = await repository.asyncGetResult(0);
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<ValidationError>()),
        );
      },
    );

    test('asyncCancel returns ValidationError when request id is invalid',
        () async {
      final result = await repository.asyncCancel(0);
      expect(result.isSuccess(), isFalse);
      result.fold(
        (_) => fail('Expected failure'),
        (e) => expect(e, isA<ValidationError>()),
      );
    });

    test('asyncFree returns ValidationError when request id is invalid',
        () async {
      final result = await repository.asyncFree(0);
      expect(result.isSuccess(), isFalse);
      result.fold(
        (_) => fail('Expected failure'),
        (e) => expect(e, isA<ValidationError>()),
      );
    });

    test('streamPollAsync returns ValidationError when stream id is invalid',
        () async {
      final result = await repository.streamPollAsync(0);
      expect(result.isSuccess(), isFalse);
      result.fold(
        (_) => fail('Expected failure'),
        (e) {
          expect(e, isA<ValidationError>());
          expect((e as ValidationError).message, contains('stream ID'));
        },
      );
    });

    test('cancelStream returns ValidationError when stream id is invalid',
        () async {
      final result = await repository.cancelStream(0);
      expect(result.isSuccess(), isFalse);
      result.fold(
        (_) => fail('Expected failure'),
        (e) => expect(e, isA<ValidationError>()),
      );
    });

    test(
      'metadataCacheEnable returns ValidationError when maxEntries or ttl '
      'is not positive',
      () async {
        final bad = await repository.metadataCacheEnable(
          maxEntries: 0,
          ttlSeconds: 10,
        );
        expect(bad.isSuccess(), isFalse);
        bad.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<ValidationError>()),
        );
        final badTtl = await repository.metadataCacheEnable(
          maxEntries: 10,
          ttlSeconds: 0,
        );
        expect(badTtl.isSuccess(), isFalse);
        badTtl.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<ValidationError>()),
        );
      },
    );

    test(
      'executeAsyncStart returns ValidationError for unknown connection id',
      () async {
        final result =
            await repository.executeAsyncStart('unknown', 'SELECT 1');
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<ValidationError>()),
        );
      },
    );

    test(
      'streamStartAsync returns ValidationError for unknown connection id',
      () async {
        final result = await repository.streamStartAsync('unknown', 'SELECT 1');
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<ValidationError>()),
        );
      },
    );

    test('detectDriver returns null when connection string is empty', () async {
      final name = await repository.detectDriver('');
      expect(name, isNull);
    });
  });

  group('OdbcRepositoryImpl pool release', () {
    test(
      'beginTransaction accepts connection obtained from poolGetConnection',
      () async {
        final native = _FakePoolBeginTransactionSucceeds();
        addTearDown(native.dispose);
        final repo = OdbcRepositoryImpl(native);
        await repo.initialize();

        final pooled = await repo.poolGetConnection(1);
        expect(pooled.isSuccess(), isTrue);
        final connectionId = pooled.getOrNull()!.id;

        final txn = await repo.beginTransaction(
          connectionId,
          IsolationLevel.readCommitted,
        );

        expect(txn.isSuccess(), isTrue);
        expect(txn.getOrNull(), 300);
        expect(native.lastBeginConnectionId, 200);
      },
    );

    test(
      'poolReleaseConnection returns ConnectionError when native returns '
      'false',
      () async {
        final native = _FakePoolReleaseConnectionFails();
        addTearDown(native.dispose);
        final repo = OdbcRepositoryImpl(native);
        await repo.initialize();
        final got = await repo.poolGetConnection(1);
        expect(got.isSuccess(), isTrue);
        final cid = got.getOrNull()!.id;
        final released = await repo.poolReleaseConnection(cid);
        expect(released.isSuccess(), isFalse);
        released.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<ConnectionError>()),
        );
      },
    );
  });

  group('OdbcRepositoryImpl initialize and connect failures', () {
    test(
      'initialize returns EnvironmentNotInitializedError when native false',
      () async {
        final n = _FakeAsyncNativeForGapErrors()..initializeSuccess = false;
        addTearDown(n.dispose);
        final repo = OdbcRepositoryImpl(n);
        final result = await repo.initialize();
        expect(result.isSuccess(), isFalse);
        result.fold(
          (_) => fail('Expected failure'),
          (e) => expect(e, isA<EnvironmentNotInitializedError>()),
        );
      },
    );

    test('connect returns ConnectionError when native returns zero', () async {
      final n = _FakeAsyncNativeForGapErrors()..connectReturnsZero = true;
      addTearDown(n.dispose);
      final repo = OdbcRepositoryImpl(n);
      final init = await repo.initialize();
      expect(init.isSuccess(), isTrue);
      final result = await repo.connect('DSN=Zero');
      expect(result.isSuccess(), isFalse);
      result.fold(
        (_) => fail('Expected failure'),
        (e) => expect(e, isA<ConnectionError>()),
      );
    });
  });
}
