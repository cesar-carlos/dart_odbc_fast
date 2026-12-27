// Compare two admission policies with the same burst of read-only requests.
import 'package:odbc_fast/odbc_fast_native.dart';

import 'common.dart';

Future<void> main() => runExampleWithDsn((dsn) async {
      for (final mode in [
        AsyncBackpressureMode.failFast,
        AsyncBackpressureMode.waitForSlot,
      ]) {
        final native = AsyncNativeOdbcConnection(
          maxPendingRequests: 2,
          backpressureMode: mode,
          backpressureTimeout: const Duration(seconds: 5),
          requestTimeout: const Duration(seconds: 10),
          autoRecoverOnWorkerCrash: true,
        );
        var recoveries = 0;
        native.onWorkerRecovered = () {
          recoveries++;
          reportExampleProgress('Worker recovered. Discard stale handles.');
        };
        try {
          if (!await native.initialize()) {
            throw StateError('Initialization failed.');
          }
          final id = await native.connect(dsn);
          if (id == 0) throw StateError('Connection failed.');
          try {
            final results = await Future.wait(
              List.generate(10, (_) => _tryQuery(native, id, mode)),
            );
            final ok = results.where((completed) => completed).length;
            reportExampleProgress(
              '${mode.name} completed=$ok rejected=${results.length - ok}',
            );
          } finally {
            await checkNativeCleanup(() => native.disconnect(id), 'disconnect');
          }
          if (mode == AsyncBackpressureMode.waitForSlot && recoveries == 0) {
            // Demonstrate manual recovery after draining all active requests.
            await native.recoverWorker();
            final fresh = await native.connect(dsn);
            if (fresh == 0) throw StateError('Reconnect failed.');
            await checkNativeCleanup(
              () => native.disconnect(fresh),
              'disconnect',
            );
            reportExampleProgress('Recovery callbacks=$recoveries');
          }
        } finally {
          native.dispose();
        }
      }
    });

Future<bool> _tryQuery(
  AsyncNativeOdbcConnection native,
  int id,
  AsyncBackpressureMode mode,
) async {
  try {
    final result = await native.executeAsync(id, 'SELECT 1 AS v');
    if (result == null) throw StateError('Execution failed.');
    return true;
  } on AsyncError catch (error) {
    if (mode == AsyncBackpressureMode.failFast &&
        error.code == AsyncErrorCode.resourceExhausted) {
      return false;
    }
    rethrow;
  }
}
