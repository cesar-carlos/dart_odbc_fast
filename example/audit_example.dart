// Inspect the native audit buffer without printing SQL or clearing history.
import 'package:odbc_fast/odbc_fast.dart';

import 'common.dart';

Future<void> main() =>
    withExampleConnection((locator, service, connection) async {
      final audit = locator.asyncAuditLogger;
      final initial = await audit.getStatus();
      if (initial == null || (!initial.enabled && !await audit.enable())) {
        reportExampleProgress('Audit API unavailable.');
        return;
      }
      try {
        final result = (await locator.queryService.executeQueryFor(
          connection,
          'SELECT 1 AS id',
        ))
            .getOrThrow();
        final events = await audit.getEvents(limit: 20);
        reportExampleProgress(
          'rows=${result.rowCount} auditEvents=${events.length}',
        );
        for (final event in events.take(5)) {
          reportExampleProgress('Audit event type=${event.eventType}');
        }
      } finally {
        if (!initial.enabled) {
          await checkNativeCleanup(audit.disable, 'disable audit');
        }
      }
    });
