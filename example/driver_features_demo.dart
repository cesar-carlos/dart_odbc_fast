// Generate static SQL for sample drivers without connecting.
import 'package:odbc_fast/odbc_fast_native.dart';

import 'common.dart';

void main() {
  final native = OdbcNative();
  try {
    if (!native.init()) throw StateError('Native initialization failed.');
    final features = OdbcDriverFeatures(native);
    if (!features.supportsApi) {
      reportExampleProgress('Native dialect API unavailable.');
      return;
    }
    _showSql(features);
  } finally {
    native.dispose();
  }
}

void _showSql(OdbcDriverFeatures features) {
  // Example connection strings per engine — only the Driver/server tokens
  // matter for dialect detection; no actual connect happens.
  const connectionStrings = <String, String>{
    'PostgreSQL': 'Driver={PostgreSQL Unicode};Server=db;Database=app',
    'MySQL': 'Driver={MySQL ODBC 8.0 Driver};Server=db;Database=app',
    'MariaDB': 'Driver={MariaDB ODBC 3.1 Driver};Server=db;Database=app',
    'SQL Server': 'Driver={SQL Server};Server=db;Database=app',
    'Oracle': 'Driver={Oracle in OraClient19Home1};DBQ=db',
    'SQLite': 'Driver={SQLite3 ODBC Driver};Database=/tmp/app.db',
    'Db2': 'Driver={IBM DB2 ODBC DRIVER};Database=APP',
    'Snowflake':
        'Driver={SnowflakeDSIIDriver};Server=acct.snowflakecomputing.com',
  };

  const insertSql = 'INSERT INTO users (name, email) VALUES (?, ?)';
  const session = SessionOptions(
    applicationName: 'odbc_fast_demo',
    timezone: 'UTC',
    schema: 'public',
    charset: 'utf8mb4',
  );
  for (final entry in connectionStrings.entries) {
    final upsert = features.buildUpsertSql(
      connectionString: entry.value,
      table: 'users',
      columns: const ['id', 'name', 'email'],
      conflictColumns: const ['id'],
    );
    final returning = features.appendReturningClause(
      connectionString: entry.value,
      sql: insertSql,
      verb: DmlVerb.insert,
      columns: const ['id', 'created_at'],
    );
    final init = features.getSessionInitSql(
      connectionString: entry.value,
      options: session,
    );
    reportExampleProgress('${entry.key}\n'
        '  UPSERT ${upsert ?? "(unsupported)"}\n'
        '  RETURNING ${returning ?? "(unsupported)"}\n'
        '  Session ${init?.join("; ") ?? "(none)"}');
  }
}
