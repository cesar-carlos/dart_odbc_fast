// Inspect pool and statement settings without connecting to a database.
import 'package:odbc_fast/odbc_fast.dart';
import 'package:odbc_fast/odbc_fast_native.dart';

import 'common.dart';

void main() {
  const pool = PoolOptions(
    idleTimeout: Duration(minutes: 5),
    maxLifetime: Duration(hours: 1),
    connectionTimeout: Duration(seconds: 30),
  );
  const cache =
      PreparedStatementConfig(maxCacheSize: 100, ttl: Duration(minutes: 10));
  const statement =
      StatementOptions(timeout: Duration(seconds: 5), fetchSize: 500);
  reportExampleProgress('PoolOptions (ms) ${pool.toJson()}');
  reportExampleProgress(
      'Statement cache size=${cache.maxCacheSize} ttl=${cache.ttl} '
      'timeout=${statement.timeout} fetchSize=${statement.fetchSize}');

  final native = OdbcNative();
  try {
    if (!native.init()) throw StateError('Native initialization failed.');
    // The factory uses legacy poolCreate for empty or unsupported options.
    final factory = OdbcPoolFactory(native);
    reportExampleProgress('Pool options supported=${factory.supportsApi}');
  } finally {
    native.dispose();
  }
}
