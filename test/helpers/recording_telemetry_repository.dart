import 'package:odbc_fast/domain/repositories/itelemetry_repository.dart';
import 'package:odbc_fast/domain/telemetry/entities.dart';

class RecordingTelemetryRepository implements ITelemetryRepository {
  final List<Trace> traces = [];
  final List<Metric> metrics = [];
  final List<TelemetryEvent> events = [];

  @override
  Future<void> exportTrace(Trace trace) async => traces.add(trace);

  @override
  Future<void> exportSpan(Span span) async {}

  @override
  Future<void> exportMetric(Metric metric) async => metrics.add(metric);

  @override
  Future<void> exportEvent(TelemetryEvent event) async => events.add(event);

  @override
  Future<void> updateTrace({
    required String traceId,
    required DateTime endTime,
    Map<String, String> attributes = const {},
  }) async {}

  @override
  Future<void> updateSpan({
    required String spanId,
    required DateTime endTime,
    Map<String, String> attributes = const {},
  }) async {}

  @override
  Future<void> flush() async {}

  @override
  Future<void> shutdown() async {}
}
