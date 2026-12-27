// SQLGetInfo identifies the live driver even for DSN-only connections.
// Use --info for capabilities or ODBC_EXAMPLE_TABLE for a specific table.
import 'dart:io';

import 'package:odbc_fast/odbc_fast.dart';

import 'common.dart';

Future<void> main(List<String> args) => withExampleConnection(
      (locator, service, connection) async {
        final id = connection.id;
        final info = (await service.getConnectionDbmsInfo(id)).getOrThrow();
        final caps = info.capabilities;
        reportExampleProgress(
          '${info.dbmsName} ${info.dbmsVersion} (${info.engineId}) '
          'driver=${caps.driverName} ${caps.driverVersion} '
          'prepared=${caps.supportsPreparedStatements} '
          'batch=${caps.supportsBatchOperations} '
          'streaming=${caps.supportsStreaming}',
        );
        if (args.contains('--info')) return;

        final requested = Platform.environment['ODBC_EXAMPLE_TABLE']?.trim();
        final table = requested != null && requested.isNotEmpty
            ? requested
            : firstTableName(
                (await service.catalogTables(connectionId: id)).getOrThrow(),
              );
        if (table == null) {
          reportExampleProgress('No named tables found.');
          return;
        }
        final keys = (await service.catalogPrimaryKeys(id, table)).getOrThrow();
        final foreign =
            (await service.catalogForeignKeys(id, table)).getOrThrow();
        final indexes = (await service.catalogIndexes(id, table)).getOrThrow();
        reportExampleProgress(
          'Table $table, metadata rows for primary keys=${keys.rowCount} '
          'foreign keys=${foreign.rowCount} indexes=${indexes.rowCount}',
        );
      },
      profile: OdbcUsageProfile.legacy,
    );

/// Reads the table name independently of driver column order and casing.
String? firstTableName(QueryResult tables) {
  final reader = tables.reader();
  for (var row = 0; row < tables.rowCount; row++) {
    final name = reader.cellAs<String>(row, 'TABLE_NAME', ignoreCase: true);
    if (name != null && name.trim().isNotEmpty) return name;
  }
  return null;
}
