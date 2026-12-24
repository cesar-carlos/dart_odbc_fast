import 'package:odbc_fast/application/services/i_odbc_service.dart';
import 'package:odbc_fast/core/di/service_locator.dart';
import 'package:odbc_fast/domain/entities/directed_param.dart';
import 'package:odbc_fast/domain/entities/query_result.dart';
import 'package:odbc_fast/domain/errors/odbc_error.dart';
import 'package:odbc_fast/infrastructure/native/protocol/param_value.dart';
import 'package:test/test.dart';

import 'load_env.dart';

typedef ExecutePreparedQuery = Future<List<Object?>> Function(List<ParamValue>);

/// Use only with a disposable test DSN. Writes are limited to batch-local
/// table variables that cease to exist when the statement finishes.
final class LiveQueryFixture {
  LiveQueryFixture.sqlServer() : _database = DatabaseType.sqlServer;
  LiveQueryFixture.sqlite() : _database = DatabaseType.sqlite;

  final DatabaseType _database;
  late IOdbcService _service;
  late String _id;

  void register(String name, void Function() cases) {
    loadTestEnv();
    final required = getTestEnv('ODBC_REQUIRED_TEST_DB') == _database.name;
    final enabled = required ||
        (isE2eEnabled() && isDatabaseType([_database, DatabaseType.unknown]));
    group(
      name,
      () {
        setUpAll(() async {
          final dsn = getTestEnv('ODBC_TEST_DSN');
          if (!isE2eEnabled() ||
              dsn == null ||
              getTestDatabaseType() != _database) {
            fail(
              'Enable E2E and set a disposable $_database ODBC_TEST_DSN',
            );
          }
          final locator = ServiceLocator()..initialize(useAsync: false);
          addTearDown(locator.shutdown);
          _service = locator.syncService;
          (await _service.initialize()).getOrElse(_fail);
          _id = (await _service.connect(dsn)).getOrElse(_fail).id;
          addTearDown(() async {
            (await _service.disconnect(_id)).getOrElse(_fail);
          });
        });
        cases();
      },
      skip: enabled ? false : 'Requires ENABLE_E2E_TESTS=1 and $_database',
    );
  }

  Never _fail(Exception error) {
    if (error is OdbcError) {
      fail(
        '${error.runtimeType} SQLSTATE=${error.sqlState} '
        'native=${error.nativeCode}',
      );
    }
    fail('Unexpected database error ${error.runtimeType}');
  }

  Future<List<Object?>> query(String sql, List<ParamValue> params) async {
    final result = await _service.executeQueryParamValues(_id, sql, params);
    return result.getOrElse(_fail).rows.single;
  }

  Future<QueryResult> directed(String sql, List<DirectedParam> params) async {
    final result = await _service.executeQueryDirectedParams(_id, sql, params);
    return result.getOrElse(_fail);
  }

  Future<List<List<Object?>>> queryMulti(
    String sql,
    List<ParamValue> params,
  ) async {
    final result =
        await _service.executeQueryMultiParamValues(_id, sql, params);
    final sets = result.getOrElse(_fail).resultSets;
    return [for (final set in sets) set.rows.single];
  }

  Future<List<List<Object?>>> streamMulti(
    String sql,
    List<ParamValue> params,
  ) async {
    final rows = <List<Object?>>[];
    final stream = _service.streamQueryMultiParamValues(_id, sql, params);
    await for (final result in stream) {
      final item = result.getOrElse(_fail);
      final set = item.resultSet ?? fail('Expected a result set');
      rows.add(set.rows.single);
    }
    return rows;
  }

  Future<void> prepared(
    String sql,
    Future<void> Function(ExecutePreparedQuery execute) body,
  ) async {
    final handle = (await _service.prepare(_id, sql)).getOrElse(_fail);
    try {
      await body((params) async {
        final result = await _service.executePreparedParamValues(
          _id,
          handle,
          params,
          null,
        );
        return result.getOrElse(_fail).rows.single;
      });
    } finally {
      (await _service.closeStatement(_id, handle)).getOrElse(_fail);
    }
  }
}
