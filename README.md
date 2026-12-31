# ODBC Fast - Rust-native ODBC for Dart

[![CI](https://github.com/cesar-carlos/dart_odbc_fast/actions/workflows/ci.yml/badge.svg)](https://github.com/cesar-carlos/dart_odbc_fast/actions/workflows/ci.yml)
[![E2E Multi-DB](https://github.com/cesar-carlos/dart_odbc_fast/actions/workflows/e2e_multidb.yml/badge.svg)](https://github.com/cesar-carlos/dart_odbc_fast/actions/workflows/e2e_multidb.yml)
[![codecov](https://codecov.io/gh/cesar-carlos/dart_odbc_fast/branch/main/graph/badge.svg)](https://codecov.io/gh/cesar-carlos/dart_odbc_fast)

`odbc_fast` is an ODBC data access package for Dart backed by an in-repo Rust engine over `dart:ffi`.

Current package version: **5.3.3**. See the [changelog](CHANGELOG.md) for release history and [4.x migration notes](CHANGELOG.md#500---2026-10-03).

## Installation

Use a Dart 3 SDK with build hook support. Install the ODBC driver for your database and configure its connection string or DSN. Windows provides the ODBC Driver Manager. On Linux, install unixODBC. See the [build guide](doc/BUILD.md) for native library resolution and source builds.

```yaml
dependencies:
  odbc_fast: ^5.3.3
```

Run `dart pub get`. Application code imports `package:odbc_fast/odbc_fast.dart`. For direct FFI access, use `package:odbc_fast/odbc_fast_native.dart`.

### Optional native numeric results

Pass `options: const ConnectionOptions(nativeTypes: true)` to
`service.connect` to receive ODBC REAL, FLOAT and DOUBLE as Dart `double`,
and BIT as `bool`. This applies to regular connections, including prepared
queries and streams. SQL NULL stays null. DECIMAL keeps its existing mapping.
The default remains compatible with 5.0.8, including the driver's textual
float representation and integer BIT values. The option requires an engine
with native type support. Older engines report an unsupported feature at
connection time. Pooled checkouts keep their existing defaults.

### Describe a query before execution

Use the concrete `OdbcService` that opened the direct connection
(`locator.syncService` or `locator.asyncService`). The optional extension
requires a matching native engine and PostgreSQL with Unicode psqlODBC.

```dart
if (await service.supportsDescribeQuery(connectionId)) {
  final result = await service.describeQuery(connectionId, 'SELECT 1 AS id');
  final columns = result.getOrThrow();
  // columns.first.ordinal == 1, columns.first.sqlType == 4 (SQL_INTEGER)
}
```

The probe inspects the live driver without SQL. Description prepares one
unbound SELECT without execution or retry. It can still contact the server.
Use trusted SQL and handle a failed result even after a successful probe.
See [prepared metadata](doc/Features/queries.md#prepared-metadata) for restrictions.

### Deploying a Dart CLI

Run `dart build cli --target=bin/main.dart` from your application directory.
On Dart 3.11.5, `dart compile exe` rejects dependencies with build hooks
even if your code never imports `odbc_fast`.

Ship the entire `build/cli/<platform>/bundle/` directory. The executable in
`bin/` finds `lib/libodbc_engine.so` on Linux or `lib/odbc_engine.dll` on
Windows automatically. If you see `ODBC engine library not found`, check
that `lib/` is still next to `bin/`. For a custom location, point
`ODBC_FAST_NATIVE_LIBRARY` to the file or, on Linux, add its directory to
`LD_LIBRARY_PATH`. See the [deployment examples](doc/BUILD.md#deploying-a-dart-cli).

## Quick Start (High-level service)

For a general-purpose async application, select `OdbcUsageProfile.balanced` explicitly. Calling `initialize()` without a profile selects the synchronous legacy preset. Replace `DSN=MyDsn` with your configured connection string.

```dart
import 'dart:io';

import 'package:odbc_fast/odbc_fast.dart';

void reportFailure(Object error) {
  exitCode = 1;
  if (error is OdbcError) {
    stderr.writeln('${error.code.name}: ${error.userMessage}');
  } else {
    stderr.writeln('The database operation could not be completed.');
  }
}

Future<void> main() async {
  AppLogger.initialize();
  final locator = ServiceLocator();
  try {
    locator.initialize(profile: OdbcUsageProfile.balanced);
    final service = locator.service;
    (await service.initialize()).getOrThrow();
    final connection = (await service.connect(
      'DSN=MyDsn',
      options: locator.recommendedConnectionOptions,
    )).getOrThrow();
    try {
      final result = (await locator.queryService.executeQueryParamValues(
        connection.id,
        'SELECT CAST(? AS INTEGER) AS id',
        const [ParamValueInt32(1)],
      )).getOrThrow();
      final id = result.reader().scalar<int>('id', ignoreCase: true);
      stdout.writeln('rows=${result.rowCount} id=$id');
    } finally {
      final disconnected = await service.disconnect(connection.id);
      disconnected.fold((_) {}, reportFailure);
    }
  } on Object catch (error, stackTrace) {
    reportFailure(error);
    AppLogger.severe('Database operation failed', error, stackTrace);
  } finally {
    locator.shutdown();
  }
}
```

The CLI boundary catches `getOrThrow()` failures, prints the presentation
message and keeps technical diagnostics in the logger. Disconnect is checked
separately, and shutdown runs after initialization or query failures.
Adapt the sample SELECT for your driver's dialect; connection settings stay
outside SQL parameter values. Runnable version:
[quick_start_balanced_demo.dart](example/quick_start_balanced_demo.dart).

## Choosing a query API

| Workload | API and usage |
| --- | --- |
| A bounded result consumed by row | Use `executeQueryParamValues` with bound values. Reuse one `result.reader()` for named lookups. |
| A large scan consumed by row | Process each batch from `streamQuery` before requesting more. Retaining every batch also retains its rows. |
| Processing values by column | Use `executeQueryColumnarParamValues` or `streamQueryColumnar` and resolve the typed columns once per batch. [Typed column example](example/typed_columnar_demo.dart) |
| Several result sets | Use `executeQueryMultiParamValues` for bounded results or `streamQueryMultiBatches` for incremental processing. [Multi-result batches](example/multi_result_batches_demo.dart) |
| Repeated SQL or batch writes | Prepare once and bind each set of values. For bulk inserts, send bounded batches and compare parallel execution on your own driver. [Bulk insert example](example/bulk_insert_demo.dart) |

The [performance guide](doc/PERFORMANCE.md) explains fetch sizes, worker profiles and how to measure the path your application actually uses.

## Transactions and recovery

Use `OdbcError.userMessage` for display. Inspect `code`, `sqlState`,
`nativeCode` and `details.secondaryErrors` for diagnostics. Driver messages
and causes can contain sensitive data. With a 5.3.0 engine, parallel bulk
inserts can return `BulkPartialFailureError`. Its `rowsInsertedBeforeFailure`
counts confirmed rows from successful chunks regardless of completion order.
Failed chunks may also have written rows. Reconcile with the database before
retrying. Older libraries provide only the legacy diagnostic.

For buffered DML results from `executeQueryMultiFull` or
`executeQueryMultiParamValues`, inspect each count item before committing.
`item.knownRowCount` is nullable. `item.rowCountStatus` distinguishes
`known`, `suppressed` (SQL Server NOCOUNT) and `unavailable`. A result set
has no count status. Legacy `rowCounts` remains unchanged, including zeros
when a count was suppressed. Older engines cannot verify zero. Triggers can
produce extra counts, so avoid summing them to infer a single write's effect.

The updated PostgreSQL engine verifies `TransactionAccessMode.readOnly` at
begin time. Older engines may accept the hint without enforcing it. SQL Server
continues to treat it as a no-op. Use database permissions for access control.
`cancelStatement` reports an unsupported feature. Set a prepared statement
timeout when the driver supports one.

Use the [transaction helper](example/run_in_transaction_demo.dart) for local transactions. For distributed transactions, check the driver's [XA capabilities](doc/CAPABILITIES_v3.md) before using `runInXaTransaction`. [XA example](example/xa_2pc_demo.dart)

Reconnection restores the connection for subsequent operations. Enable query replay only for operations that are safe to repeat. If a timeout or completion failure leaves `OdbcError.details.outcomeUnknown` set, reconcile the transaction outcome before retrying a write.

## Documentation

- [Runnable examples](example/README.md) for connection strings, pooling, streaming and writes
- [Type and parameter mapping](doc/notes/TYPE_MAPPING.md) and [driver capabilities](doc/CAPABILITIES_v3.md)
- [Implementation index](doc/Features/README.md) for contributors, with source and tests by task
- [Architecture](doc/ARCHITECTURE.md), [test commands](doc/TESTING.md) and [documentation index](doc/README.md)

## Support

If this project helps you, consider supporting the maintainer via Pix:

- `cesar_carlos@msn.com`

## License

MIT (see [LICENSE](LICENSE)).
