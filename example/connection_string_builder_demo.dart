// Build locally with placeholders. Supply real credentials only at runtime.
import 'package:odbc_fast/odbc_fast.dart';

import 'common.dart';

void main() {
  final builders = {
    'SQL Server': SqlServerBuilder()
        .server('localhost')
        .port(1433)
        .database('app')
        .trusted()
        .option('Encrypt', 'yes'),
    'PostgreSQL': PostgreSqlBuilder()
        .server('localhost')
        .database('app')
        .credentials('demo', 'placeholder'),
    'MySQL': MySqlBuilder().server('localhost').database('shop'),
    'MariaDB': MariaDbBuilder().server('db.example.com').database('app'),
    'SQLite': SqliteBuilder().database('local.db'),
    'IBM Db2': Db2Builder().server('db2.example.com').database('SAMPLE'),
    'Snowflake': SnowflakeBuilder()
        .server('acct.snowflakecomputing.com')
        .option('Database', 'SAMPLE')
        .option('Warehouse', 'COMPUTE_WH')
        .option('Role', 'ANALYST'),
  };
  for (final entry in builders.entries) {
    // Pass the built string to service.connect. Keep it out of logs.
    final connectionString = entry.value.build();
    if (connectionString.isEmpty) throw StateError('Empty connection string.');
    reportExampleProgress('Built ${entry.key} connection string.');
  }
}
