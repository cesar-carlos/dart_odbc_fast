/// Unit tests for [IOdbcRepository] ergonomic extensions.
library;

import 'package:odbc_fast/application/repositories/odbc_repository_extensions.dart';
import 'package:odbc_fast/application/services/odbc_service.dart';
import 'package:odbc_fast/domain/entities/connection.dart';
import 'package:odbc_fast/domain/entities/isolation_level.dart';
import 'package:odbc_fast/domain/entities/odbc_event.dart';
import 'package:odbc_fast/domain/entities/param_value.dart';
import 'package:odbc_fast/domain/entities/query_result.dart';
import 'package:odbc_fast/domain/entities/result_encoding.dart';
import 'package:odbc_fast/domain/entities/savepoint_dialect.dart';
import 'package:odbc_fast/domain/entities/transaction_access_mode.dart';
import 'package:odbc_fast/domain/entities/typed_columnar_result.dart';
import 'package:odbc_fast/domain/errors/odbc_error.dart';
import 'package:odbc_fast/domain/helpers/typed_columnar_converter.dart';
import 'package:odbc_fast/domain/repositories/odbc_repository.dart';
import 'package:result_dart/result_dart.dart';
import 'package:test/test.dart';

class _FakeRepository implements IOdbcRepository {
  @override
  Stream<OdbcEvent> get events => const Stream.empty();

  String? capturedConnectionId;
  String? capturedSql;
  List<dynamic>? capturedPositionalParams;
  List<ParamValue>? capturedParamValues;
  ResultEncoding? capturedEncoding;
  IsolationLevel? capturedIsolationLevel;
  int? capturedTxnId;
  bool streamCalled = false;

  static const QueryResult _emptyResult = QueryResult(
    columns: ['c'],
    rows: [
      ['v'],
    ],
    rowCount: 1,
  );

  @override
  Future<Result<QueryResult>> executeQuery(
    String connectionId,
    String sql,
  ) async {
    capturedConnectionId = connectionId;
    capturedSql = sql;
    return const Success(_emptyResult);
  }

  @override
  Future<Result<QueryResult>> executeQueryParamValues(
    String connectionId,
    String sql,
    List<ParamValue> params, {
    ResultEncoding? resultEncoding,
  }) async {
    capturedConnectionId = connectionId;
    capturedSql = sql;
    capturedParamValues = params;
    capturedEncoding = resultEncoding;
    return const Success(_emptyResult);
  }

  @override
  Future<Result<TypedColumnarResult>> executeQueryColumnarParamValues(
    String connectionId,
    String sql,
    List<ParamValue> params,
  ) async {
    capturedConnectionId = connectionId;
    capturedSql = sql;
    capturedParamValues = params;
    capturedEncoding = ResultEncoding.columnar;
    return Success(toTypedColumnar(_emptyResult));
  }

  @override
  Stream<Result<QueryResult>> streamQuery(
    String connectionId,
    String sql, {
    int fetchSize = 1000,
    int? chunkSize,
  }) {
    capturedConnectionId = connectionId;
    capturedSql = sql;
    streamCalled = true;
    return Stream<Result<QueryResult>>.fromIterable(
      <Result<QueryResult>>[const Success(_emptyResult)],
    );
  }

  @override
  Stream<Result<TypedColumnarResult>> streamQueryColumnar(
    String connectionId,
    String sql, {
    int fetchSize = 1000,
    int? chunkSize,
  }) async* {
    await for (final chunk in streamQuery(
      connectionId,
      sql,
      fetchSize: fetchSize,
      chunkSize: chunkSize,
    )) {
      yield chunk.fold(
        (qr) => Success(toTypedColumnar(qr)),
        (e) => Failure<TypedColumnarResult, OdbcError>(e as OdbcError),
      );
    }
  }

  @override
  Future<Result<int>> beginTransaction(
    String connectionId,
    IsolationLevel isolationLevel, {
    SavepointDialect savepointDialect = SavepointDialect.auto,
    TransactionAccessMode accessMode = TransactionAccessMode.readWrite,
    Duration? lockTimeout,
  }) async {
    capturedConnectionId = connectionId;
    capturedIsolationLevel = isolationLevel;
    return const Success(7);
  }

  @override
  Future<Result<Unit>> commitTransaction(String connectionId, int txnId) async {
    capturedConnectionId = connectionId;
    capturedTxnId = txnId;
    return const Success(unit);
  }

  @override
  Future<Result<Unit>> rollbackTransaction(
    String connectionId,
    int txnId,
  ) async {
    capturedConnectionId = connectionId;
    capturedTxnId = txnId;
    return const Success(unit);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Describer extends _FakeRepository implements QueryDescriptionRepository {
  int attempts = 0;

  @override
  Future<bool> supportsDescribeQuery(String connectionId) async {
    if (connectionId == 'broken') throw StateError('Probe failed');
    return connectionId == 'active';
  }

  @override
  Future<Result<List<PreparedColumnMetadata>>> describeQuery(
    String connectionId,
    String sql,
  ) async {
    attempts++;
    if (sql == 'SELECT bad') {
      return const Failure(QueryError(message: 'Prepare failed'));
    }
    return const Success(
      [PreparedColumnMetadata(name: 'title', ordinal: 1, sqlType: -9)],
    );
  }
}

void main() {
  test('should_fail_closed_on_probe_and_never_replay_on_prepare_failure',
      () async {
    final repo = _Describer();
    final service = OdbcService(repo);
    addTearDown(service.closeEvents);
    expect(await service.supportsDescribeQuery('broken'), isFalse);
    expect(
      (await service.describeQuery('broken', 'SELECT 1')).isError(),
      isTrue,
    );
    expect(repo.attempts, 0);
    final failure = await service.describeQuery('active', 'SELECT bad');
    expect(failure.exceptionOrNull(), isA<QueryError>());
    expect(repo.attempts, 1);
    expect(repo.capturedSql, isNull);
  });

  test('description never falls back to execution on legacy backends',
      () async {
    const sql = 'SELECT title FROM fixture';
    final old = _FakeRepository();
    final legacy = OdbcService(old);
    addTearDown(legacy.closeEvents);
    final refused = await legacy.describeQuery('active', sql);
    expect(refused.exceptionOrNull(), isA<UnsupportedFeatureError>());
    expect(old.capturedSql, isNull);
    final repo = _Describer();
    final service = OdbcService(repo);
    addTearDown(service.closeEvents);
    final missing = await service.describeQuery('unknown', sql);
    expect(missing.isError(), isTrue);
    final metadata = await service.describeQuery('active', sql);
    expect(metadata.getOrThrow().single.sqlType, -9);
    expect(await service.supportsDescribeQuery('active'), isTrue);
    expect(await legacy.supportsDescribeQuery('active'), isFalse);
    expect(repo.attempts, 1);
    expect(repo.capturedSql, isNull);
  });

  late _FakeRepository fake;
  final conn = Connection(
    id: 'conn-repo',
    connectionString: 'DSN=test',
    createdAt: DateTime.utc(2026),
  );

  setUp(() {
    fake = _FakeRepository();
  });

  group('IOdbcRepositoryConnectionOverloads', () {
    test('should_forward_executeQueryFor', () async {
      await fake.executeQueryFor(conn, 'SELECT 1');
      expect(fake.capturedConnectionId, equals('conn-repo'));
      expect(fake.capturedSql, equals('SELECT 1'));
    });

    test('should_forward_executeQueryParamValuesFor', () async {
      await fake.executeQueryParamValuesFor(
        conn,
        'SELECT ?',
        const [ParamValueInt32(1)],
      );
      expect(fake.capturedConnectionId, equals('conn-repo'));
      expect(fake.capturedParamValues, equals(const [ParamValueInt32(1)]));
    });
  });

  group('IOdbcRepositoryTypedParamExtensions', () {
    test('should_convert_objects_before_executeQueryParamValues', () async {
      await fake.executeQueryParamValuesFromObjects(
        'conn-repo',
        'SELECT ?',
        [42],
      );
      expect(fake.capturedParamValues, isNotNull);
      expect(fake.capturedParamValues!.single, isA<ParamValueInt32>());
    });
  });

  group('IOdbcRepositoryQueryExtensions', () {
    test('should_use_columnar_encoding_for_columnar_param_values', () async {
      final result = await fake.executeQueryColumnarParamValues(
        'conn-repo',
        'SELECT c',
        const <ParamValue>[],
      );
      expect(fake.capturedEncoding, equals(ResultEncoding.columnar));
      expect(result.isSuccess(), isTrue);
      expect(result.getOrNull()!.rowCount, equals(1));
    });

    test('streamQueryColumnarFor should_map_stream_chunks', () async {
      final chunk = await fake.streamQueryColumnarFor(conn, 'SELECT 1').first;
      expect(fake.streamCalled, isTrue);
      expect(chunk.isSuccess(), isTrue);
      expect(chunk.getOrNull(), isA<TypedColumnarResult>());
    });
  });

  group('IOdbcRepositoryTransactionExtensions', () {
    test('beginTransactionFor should_apply_readCommitted_default', () async {
      await fake.beginTransactionFor(conn);
      expect(fake.capturedIsolationLevel, equals(IsolationLevel.readCommitted));
    });

    test('runInTransactionFor should_commit_on_success', () async {
      final result = await fake.runInTransactionFor<int>(
        conn,
        (txnId) async => Success<int, Exception>(txnId),
      );
      expect(result.getOrNull(), equals(7));
      expect(fake.capturedTxnId, equals(7));
    });
  });
}
