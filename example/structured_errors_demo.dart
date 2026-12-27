// Only this synthetic, side-effect-free operation is safe to replay.
import 'package:odbc_fast/odbc_fast.dart';
import 'package:result_dart/result_dart.dart';

import 'common.dart';

Future<void> main() async {
  const errors = <OdbcError>[
    ConnectionError(message: 'connection lost', sqlState: '08S01'),
    QueryError(message: 'duplicate key', sqlState: '23505'),
    ValidationError(message: 'bad parameter'),
    UnsupportedFeatureError(message: 'unsupported', sqlState: '0A000'),
    ResourceLimitReachedError(message: 'pool exhausted'),
    WorkerCrashedError(message: 'worker disconnected'),
    RollbackFailedError(message: 'rollback failed', sqlState: '40001'),
    BulkPartialFailureError(
      rowsInsertedBeforeFailure: 12,
      failedChunks: 1,
      detail: 'timeout',
    ),
  ];
  for (final error in errors) {
    final action = switch (error.category) {
      ErrorCategory.transient => 'check outcome and idempotency policy',
      ErrorCategory.fatal => 'surface to caller',
      ErrorCategory.validation => 'fix input',
      ErrorCategory.connectionLost => 'reconnect without replay',
    };
    reportExampleProgress('${error.code.name} (${error.category.name}) '
        '${error.userMessage} Action: $action');
  }

  // Never retry uncertain transactions or partially applied writes.
  var attempts = 0;
  final result = await RetryHelper.execute<String>(
    () async => ++attempts < 3
        ? const Failure(ConnectionError(message: 'offline', sqlState: '08001'))
        : const Success('ready'),
    const RetryOptions(initialDelay: Duration(milliseconds: 10)),
  );
  reportExampleProgress(
    'RetryHelper result=${result.getOrThrow()} attempts=$attempts',
  );
}
