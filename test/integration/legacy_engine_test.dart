import 'dart:io';

import 'package:odbc_fast/odbc_fast.dart';
import 'package:test/test.dart';

void main() {
  final enabled = Platform.environment['ODBC_TEST_LEGACY_ENGINE'] == '1';
  for (final async in [false, true]) {
    test(
      'should_reject_native_types_when_using_legacy_engine_async_$async',
      () async {
        final locator = ServiceLocator()..initialize(useAsync: async);
        addTearDown(locator.shutdown);
        final service = locator.service;
        (await service.initialize()).getOrThrow();
        final result = await service.connect(
          'Driver={Unavailable Test Driver};',
          options: const ConnectionOptions(nativeTypes: true),
        );
        expect(result.exceptionOrNull(), isA<UnsupportedFeatureError>());
        final dsn = Platform.environment['ODBC_TEST_DSN'];
        if (dsn != null && Platform.environment['ENABLE_E2E_TESTS'] == '1') {
          final id = (await service.connect(dsn)).getOrThrow().id;
          try {
            final rows = (await service.executeQuery(
              'SELECT CAST(1.25 AS float), CAST(1 AS bit)',
              connectionId: id,
            ))
                .getOrThrow()
                .rows;
            expect(rows.single.first, isA<String>());
            expect(rows.single.last, 1);
          } finally {
            (await service.disconnect(id)).getOrThrow();
          }
        }
      },
      skip: enabled ? false : 'Requires ODBC_FAST_NATIVE_LIBRARY from 5.0.8',
    );
  }
}
