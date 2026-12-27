// Explicit opt-in. Never log the exporter URL or raw telemetry exceptions.
import 'dart:io';

import 'package:odbc_fast/odbc_fast.dart';
import 'package:odbc_fast/odbc_fast_native.dart';

import 'common.dart';

Future<void> main() async {
  final endpoint = Platform.environment['OTEL_EXPORTER_OTLP_ENDPOINT']?.trim();
  if (endpoint == null || endpoint.isEmpty) {
    reportExampleProgress(
      'OTEL_EXPORTER_OTLP_ENDPOINT not set. Skipping export.',
    );
    return;
  }
  final repo = TelemetryRepositoryImpl(OpenTelemetryFFI(), batchSize: 10);
  final init = await repo.initialize(otlpEndpoint: endpoint);
  if (init.exceptionOrNull() case final error?) {
    reportExampleError(error, 'initialize exporter');
    // Failed initialization leaves a periodic buffer timer in this CLI.
    await stderr.flush();
    exit(1);
  }

  try {
    await repo.exportTrace(
      Trace(
        traceId: 'demo-trace-id',
        name: 'otel.repository.demo',
        startTime: DateTime.now().toUtc(),
      ),
    );
    (await repo.exportMetric(
      Metric(
        name: 'otel.demo.metric',
        value: 1,
        unit: 'count',
        timestamp: DateTime.now().toUtc(),
      ),
    ))
        .getOrThrow();
    (await repo.flush()).getOrThrow();
    reportExampleProgress('Telemetry buffer flushed.');
  } on TelemetryException catch (error) {
    reportExampleError(error, 'export telemetry');
  } finally {
    reportExampleCleanup(await repo.shutdown(), 'shutdown exporter');
  }
}
