// Opt-in Oracle SYS_REFCURSOR example.
//
// The Oracle ODBC path uses a DRT1 `ParamValueRefCursorOut` marker. The native
// engine strips the corresponding `?`, executes the call, reads cursor result
// sets with SQLMoreResults, and exposes them in QueryResult.refCursorResults
// via the RC1 trailer.
//
// Run only against an Oracle DSN and a procedure that returns SYS_REFCURSOR:
//
//   ODBC_TEST_DSN=...
//   ODBC_ORACLE_REFCURSOR_CALL="{CALL my_pkg.open_cursor(?)}"
//   dart run example/oracle_ref_cursor_demo.dart

import 'dart:io';

import 'package:odbc_fast/odbc_fast.dart';

import 'common.dart';

Future<void> main() async {
  AppLogger.initialize();

  final sql = Platform.environment['ODBC_ORACLE_REFCURSOR_CALL']?.trim();
  if (sql == null || sql.isEmpty) {
    const message =
        'ODBC_ORACLE_REFCURSOR_CALL not set; skipping Oracle ref cursor demo.';
    stderr.writeln(message);
    AppLogger.warning(message);
    return;
  }

  await withExampleConnection(
    (locator, service, connection) async {
      final result = (await service.executeQueryDirectedParams(
        connection.id,
        sql,
        const [
          DirectedParam(
            value: ParamValueRefCursorOut(),
            direction: ParamDirection.output,
          ),
        ],
      ))
          .getOrThrow();
      reportExampleProgress(
        'Oracle ref cursor result sets: ${result.refCursorResults.length}',
      );
      for (final (index, cursor) in result.refCursorResults.indexed) {
        reportExampleProgress('cursor[$index] rows=${cursor.rowCount} '
            'columns=${cursor.columns.length}');
      }
    },
    profile: OdbcUsageProfile.legacy,
  );
}
