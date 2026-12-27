// SQL Server only. Use a disposable database and name it in ODBC_BULK_DATABASE.
// --parallel reserves one pool checkout for DDL. Partial writes are possible
// across connections. Never replay a failed batch automatically.
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:odbc_fast/odbc_fast.dart';

import 'common.dart';

Future<void> main(List<String> args) {
  if (args.isEmpty) {
    return withExampleConnection(
      (_, service, connection) => _insert(service, connection.id),
      profile: OdbcUsageProfile.balancedServer,
    );
  }
  if (args.length != 1 || args.single != '--parallel') {
    throw ArgumentError('Use --parallel or omit the flag.');
  }
  return withExamplePool((locator, service, poolId) async {
    final requested = positiveExampleEnvInt('ODBC_BULK_PARALLELISM', 4);
    final slots = min(requested, locator.recommendedPoolMaxSize - 1);
    if (slots < 1) throw StateError('Parallel bulk requires two pool slots.');
    final connection = (await service.poolGetConnection(poolId)).getOrThrow();
    try {
      await _insert(service, connection.id, poolId: poolId, parallelism: slots);
    } finally {
      reportExampleCleanup(
        await service.poolReleaseConnection(connection.id),
        'poolReleaseConnection',
      );
    }
  });
}

Future<void> _insert(
  IOdbcService service,
  String id, {
  int? poolId,
  int parallelism = 1,
}) async {
  final rows = positiveExampleEnvInt('ODBC_BULK_ROWS', 10000);
  final batchRows = positiveExampleEnvInt(
    'ODBC_BULK_BATCH_ROWS',
    poolId == null ? 1000 : 5000,
  );
  final info = (await service.getConnectionDbmsInfo(id)).getOrThrow();
  if (!matchesBulkTarget(
    info.databaseType,
    info.currentCatalog,
    Platform.environment['ODBC_BULK_DATABASE'],
  )) {
    reportExampleProgress(
      'Skipping writes. Set ODBC_BULK_DATABASE to the test catalog.',
    );
    return;
  }

  final table = 'odbc_bulk_demo_${DateTime.now().microsecondsSinceEpoch}';
  (await service.executeQuery(
    'CREATE TABLE [$table] (id INT NOT NULL PRIMARY KEY, '
    'name NVARCHAR(64) NOT NULL)',
    connectionId: id,
  ))
      .getOrThrow();
  try {
    var inserted = 0;
    final stopwatch = Stopwatch()..start();
    for (var offset = 0; offset < rows; offset += batchRows) {
      final count = min(batchRows, rows - offset);
      final builder = buildBulkDemoBatch(table, offset, count);
      final columns = builder.columnNames;
      final payload = builder.build();
      final result = poolId == null
          ? await service.bulkInsert(id, table, columns, payload, count)
          : await service.bulkInsertParallel(
              poolId,
              table,
              columns,
              payload,
              count,
              parallelism: parallelism,
            );
      inserted += result.getOrThrow();
    }
    stopwatch.stop();
    reportExampleProgress(
        'rows=$inserted batchRows=$batchRows parallelism=$parallelism '
        'elapsedUs=${stopwatch.elapsedMicroseconds}');
  } finally {
    reportExampleCleanup(
      await service.executeQuery('DROP TABLE [$table]', connectionId: id),
      'dropBulkDemoTable',
    );
  }
}

/// Allows the sample DDL only on an explicitly selected SQL Server catalog.
bool matchesBulkTarget(DatabaseType type, String catalog, String? expected) =>
    type == DatabaseType.sqlServer &&
    catalog.trim().isNotEmpty &&
    catalog == expected;

/// Builds one bounded batch using typed numeric buffers.
BulkInsertBuilder buildBulkDemoBatch(String table, int offset, int count) {
  final ids = Int32List(count);
  for (var row = 0; row < count; row++) {
    ids[row] = offset + row + 1;
  }
  return BulkInsertBuilder()
      .table(table)
      .addColumnInt32('id', ids)
      .addColumnText(
        'name',
        List<String>.generate(count, (row) => 'row-${offset + row + 1}'),
        maxLen: 64,
      );
}
