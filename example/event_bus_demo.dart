// Subscribe before the workload. Event delivery is best effort.
import 'package:odbc_fast/odbc_fast.dart';

import 'common.dart';

Future<void> main() => withExampleService((locator, service, dsn) async {
      final subscription = locator.adminService.events.listen((event) {
        // Keep SQL and driver diagnostics out of user-visible output.
        final description = switch (event) {
          ConnectionLost(:final reason) =>
            'ConnectionLost (${reason.runtimeType})',
          AutoReconnectAttempted(:final attempt, :final maxAttempts) =>
            'AutoReconnectAttempted $attempt/$maxAttempts',
          WorkerRecovered() => 'WorkerRecovered',
          PoolResize(:final oldSize, :final newSize) =>
            'PoolResize $oldSize -> $newSize',
          SlowQueryDetected(:final durationMs) =>
            'SlowQueryDetected $durationMs ms',
        };
        reportExampleProgress(description);
      });

      try {
        final connection = (await service.connect(
          dsn,
          options: const ConnectionOptions(
            slowQueryThreshold: Duration.zero,
            queryTimeout: Duration(seconds: 5),
          ),
        ))
            .getOrThrow();
        try {
          (await locator.queryService
                  .executeQueryFor(connection, 'SELECT 1 AS v'))
              .getOrThrow();
        } finally {
          reportExampleCleanup(
            await service.disconnect(connection.id),
            'disconnect',
          );
        }
        final pool = (await service.poolCreate(dsn, 2)).getOrThrow();
        try {
          (await service.poolSetSize(pool, 4)).getOrThrow();
        } finally {
          reportExampleCleanup(await service.poolClose(pool), 'poolClose');
        }
      } finally {
        await Future<void>.delayed(Duration.zero);
        await subscription.cancel();
      }
    });
