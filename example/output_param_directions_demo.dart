// Encode IN, OUT and INOUT offline. The optional live query binds IN only.
// See doc/notes/TYPE_MAPPING.md for driver-specific output support.
import 'package:odbc_fast/odbc_fast.dart';

import 'common.dart';

Future<void> main() async {
  AppLogger.initialize();

  final drt1 = serializeDirectedParams([
    const DirectedParam(value: 1),
    const DirectedParam(
      value: null,
      direction: ParamDirection.output,
    ),
  ]);
  reportExampleProgress(
    'DRT1 sample: ${drt1.length} bytes (OUT slot as ParamValueNull)',
  );

  final inOnly = paramValuesFromDirected([
    const DirectedParam(value: 42),
    DirectedParam(
      value: 'hi',
      type: SqlDataType.nVarChar(length: 40),
    ),
  ]);
  reportExampleProgress(
    'Legacy v0 from directed (input-only): ${inOnly.length} params',
  );

  final textOut = serializeDirectedParams([
    DirectedParam(
      value: '',
      type: SqlDataType.nVarChar(length: 128),
      direction: ParamDirection.output,
    ),
    const DirectedParam(
      value: 1,
      type: SqlDataType.int32,
      direction: ParamDirection.inOut,
    ),
  ]);
  reportExampleProgress(
    'DRT1 scalar/text OUT+INOUT sample: ${textOut.length} bytes',
  );

  // Binary OUT is rejected locally. Use the Oracle example for REF CURSOR.
  await withExampleConnection(
    (locator, service, connection) async {
      final result = (await service.executeQueryDirectedParams(
        connection.id,
        'SELECT CAST(? AS INT) AS x',
        const [DirectedParam(value: 7)],
      ))
          .getOrThrow();
      reportExampleProgress('Directed input returned ${result.rowCount} rows.');
    },
    profile: OdbcUsageProfile.legacy,
  );
}
