import 'dart:async';
import 'dart:convert';
import 'dart:math' show Random, min;

import 'package:odbc_fast/domain/errors/telemetry_error.dart';
import 'package:odbc_fast/domain/repositories/itelemetry_repository.dart';
import 'package:odbc_fast/domain/telemetry/entities.dart';
import 'package:odbc_fast/infrastructure/native/bindings/opentelemetry_ffi.dart';
import 'package:odbc_fast/infrastructure/native/telemetry/console.dart';
import 'package:odbc_fast/infrastructure/native/telemetry/telemetry_buffer.dart';
import 'package:result_dart/result_dart.dart';

/// Record of a telemetry export failure for fallback tracking.
class TelemetryFailureRecord {
  const TelemetryFailureRecord({
    required this.timestamp,
    required this.error,
    required this.exporter,
  });
  final DateTime timestamp;
  final TelemetryException error;
  final String exporter;
}

/// Implementation of [ITelemetryRepository] using OpenTelemetry FFI
/// with buffering.
///
/// Provides concrete implementation of telemetry repository interface,
/// translating domain telemetry operations into native OpenTelemetry
/// calls via FFI with in-memory batching.
///
/// Features:
/// - Batching: Accumulates telemetry data before export
/// - Periodic flushing: Auto-flushes based on time interval
/// - Reduced FFI overhead: Fewer native calls
/// - Error handling: Returns [ResultDart] types for recovery
/// - Retry logic: Exponential backoff for transient failures
///
/// Example:
/// ```dart
/// final ffi = OpenTelemetryFFI();
/// final repository = TelemetryRepositoryImpl(
///   ffi,
///   batchSize: 100,
///   flushInterval: Duration(seconds: 30),
/// );
/// repository.initialize();
/// ```
class TelemetryRepositoryImpl implements ITelemetryRepository {
  /// Creates a new [TelemetryRepositoryImpl] instance.
  ///
  /// The `_ffi` parameter provides access to native OpenTelemetry functions.
  /// [batchSize] specifies how many items to buffer before auto-flush.
  /// [flushInterval] specifies how often to auto-flush buffered data.
  /// [maxRetries] specifies the maximum number of retry attempts for exports.
  /// [retryBaseDelay] is the initial delay before first retry.
  /// [retryMaxDelay] is the maximum delay between retries.
  /// Set [fallbackExporter] to switch exporters after repeated failures.
  TelemetryRepositoryImpl(
    this._ffi, {
    int batchSize = 100,
    Duration flushInterval = const Duration(seconds: 30),
    int maxRetries = 3,
    Duration retryBaseDelay = const Duration(milliseconds: 100),
    Duration retryMaxDelay = const Duration(seconds: 10),
  })  : _buffer = TelemetryBuffer(
          batchSize: batchSize,
          flushInterval: flushInterval,
        ),
        _retry = _RetryHelper(
          maxRetries: maxRetries,
          baseDelay: retryBaseDelay,
          maxDelay: retryMaxDelay,
        ) {
    _buffer.onFlush = () => unawaited(_flushInBackground());
  }

  final TelemetryNativeClient _ffi;
  final TelemetryBuffer _buffer;
  final _RetryHelper _retry;
  bool _isInitialized = false;
  TelemetryExporter? _currentExporter;

  /// Configuration for automatic fallback behavior.
  ///
  /// Controls when to switch from OTLP to ConsoleExporter.
  int consecutiveFailureThreshold = 3;
  Duration failureCheckInterval = const Duration(seconds: 30);
  TelemetryExporter? fallbackExporter;

  /// Updates the active exporter.
  ///
  /// Monitors failures and switches to fallback if needed.
  void _updateExporterIfNeeded(TelemetryExporter? exporter) {
    if (fallbackExporter != null && exporter != _currentExporter) {
      _currentExporter = exporter;
    }
  }

  /// Sets the fallback exporter to use.
  ///
  /// Call this to configure a ConsoleExporter to be used when OTLP fails.
  /// The exporter will receive all failed telemetry data.
  void setFallbackExporter(ConsoleExporter exporter) {
    fallbackExporter = exporter;
    _updateExporterIfNeeded(exporter);
  }

  /// Checks if should trigger fallback.
  ///
  /// Returns true if failures exceed threshold in time window.
  bool _shouldTriggerFallback() {
    if (_currentExporter != null && _currentExporter == fallbackExporter) {
      return false; // Already using fallback
    }

    final now = DateTime.now().toUtc();
    final recentFailures = _recentFailures.where(
      (failure) =>
          failure.timestamp.isAfter(now.subtract(failureCheckInterval)),
    );

    return recentFailures.length >= consecutiveFailureThreshold;
  }

  /// Tracks recent failures for fallback decision.
  final List<TelemetryFailureRecord> _recentFailures = [];

  /// Records a failure for tracking.
  void _recordFailure(TelemetryException error) {
    _recentFailures
      ..add(
        TelemetryFailureRecord(
          timestamp: DateTime.now().toUtc(),
          error: error,
          exporter: _currentExporter?.runtimeType.toString() ?? 'unknown',
        ),
      )
      ..removeWhere(
        (failure) => failure.timestamp.isBefore(
          DateTime.now().toUtc().subtract(failureCheckInterval),
        ),
      );

    // Keep at most one threshold of diagnostics during a prolonged outage.
    if (_recentFailures.length > consecutiveFailureThreshold) {
      _recentFailures.removeAt(0);
    }
    if (_shouldTriggerFallback() && fallbackExporter != null) {
      _updateExporterIfNeeded(fallbackExporter);
    }
  }

  Future<ResultDart<void, TelemetryException>>? _activeFlush;
  TelemetryException? _backgroundFailure;
  static final _exportZone = Object();

  Future<void> _flushInBackground() async {
    final result = await _exportBatch();
    _backgroundFailure ??= result.exceptionOrNull();
  }

  Future<ResultDart<void, TelemetryException>> _exportBatch() {
    // Avoid a deadlock when an exporter calls flush on its own repository.
    if (Zone.current[_exportZone] == this) {
      return Future.value(const Success(unit));
    }
    // Register the future before the exporter runs, even for an empty batch.
    return _activeFlush ??= Future.microtask(
      () => runZoned(_drain, zoneValues: {_exportZone: this}),
    );
  }

  Future<ResultDart<void, TelemetryException>> _drain() async {
    TelemetryException? firstError;
    Future<void> deliver(
      String operation,
      int Function() native,
      Future<ResultDart<void, Exception>> Function(TelemetryExporter) send,
    ) async {
      final exporter = _currentExporter;
      try {
        if (exporter == null) {
          await _retry.execute(() => _checkNative(native(), operation));
        } else {
          final result = await send(exporter);
          final failure = result.exceptionOrNull();
          if (failure != null) throw failure;
        }
      } on Object catch (error, stack) {
        final failure = error is TelemetryException
            ? error
            : TelemetryExportException(
                message: '$operation failed: $error',
                stackTrace: stack,
              );
        _recordFailure(failure);
        firstError ??= failure;
      }
    }

    // Drain snapshots in order. A retry never re-enqueues successful items.
    try {
      while (_buffer.size > 0) {
        final batch = _buffer.flush();
        for (final trace in batch.traces) {
          await deliver(
            'exportTrace',
            () => _ffi.exportTrace(_serializeTrace(trace)),
            (e) => e.exportTrace(trace),
          );
        }
        for (final span in batch.spans) {
          await deliver(
            'exportSpan',
            () => _ffi.exportSpan(_serializeSpan(span)),
            (e) => e.exportSpan(span),
          );
        }
        for (final metric in batch.metrics) {
          await deliver(
            'exportMetric',
            () => _ffi.exportMetric(
              jsonEncode({
                'name': metric.name,
                'timestamp': metric.timestamp.toIso8601String(),
                'value': metric.value,
                'unit': metric.unit,
                'attributes': metric.attributes,
              }),
            ),
            (e) => e.exportMetric(metric),
          );
        }
        for (final event in batch.events) {
          await deliver(
            'exportEvent',
            () => _ffi.exportEvent(
              jsonEncode({
                'name': event.name,
                'timestamp': event.timestamp.toIso8601String(),
                'severity': event.severity.name,
                'message': event.message,
                'context': event.context,
              }),
            ),
            (e) => e.exportEvent(event),
          );
        }
      }
    } finally {
      // No asynchronous gap between observing an empty queue and releasing it.
      _activeFlush = null;
    }
    final error = firstError;
    return error == null ? const Success(unit) : Failure(error);
  }

  void _checkNative(int status, String operation) {
    if (status == 1) return;
    final reason = _ffi.getLastErrorMessage();
    throw TelemetryExportException(
      message: '$operation failed ($status): $reason',
    );
  }

  String _serializeTrace(Trace trace) {
    final map = {
      'trace_id': trace.traceId,
      'name': trace.name,
      'start_time': trace.startTime.toIso8601String(),
      'end_time': trace.endTime?.toIso8601String(),
      'attributes': trace.attributes,
    };
    return jsonEncode(map);
  }

  String _serializeSpan(Span span) {
    final map = {
      'span_id': span.spanId,
      'parent_span_id': span.parentSpanId,
      'trace_id': span.traceId,
      'name': span.name,
      'start_time': span.startTime.toIso8601String(),
      'end_time': span.endTime?.toIso8601String(),
      'attributes': span.attributes,
    };
    return jsonEncode(map);
  }

  Future<ResultDart<void, TelemetryException>> initialize({
    String otlpEndpoint = 'http://localhost:4318',
  }) async {
    try {
      final initialized = _ffi.initialize(otlpEndpoint) == 1;
      if (initialized) {
        _isInitialized = true;
        return const Success(unit);
      }
      return Failure(
        TelemetryInitializationException(
          message:
              'Failed to initialize telemetry: OTLP endpoint is $otlpEndpoint',
        ),
      );
    } on Exception catch (e) {
      return Failure(
        TelemetryException(
          message: 'Unexpected error during telemetry initialization: $e',
          code: 'INIT_ERROR',
        ),
      );
    }
  }

  @override
  Future<void> exportTrace(Trace trace) async {
    if (!_isInitialized) {
      return;
    }

    if (_buffer.addTrace(trace)) {
      await _flushInBackground();
    }
  }

  @override
  Future<ResultDart<void, TelemetryException>> exportSpan(Span span) async {
    if (!_isInitialized) {
      return const Failure(
        TelemetryException(
          message: 'Telemetry not initialized',
          code: 'NOT_INITIALIZED',
        ),
      );
    }

    if (_buffer.addSpan(span)) return _exportBatch();
    return const Success(unit);
  }

  @override
  Future<ResultDart<void, TelemetryException>> exportMetric(
    Metric metric,
  ) async {
    if (!_isInitialized) {
      return const Failure(
        TelemetryException(
          message: 'Telemetry not initialized',
          code: 'NOT_INITIALIZED',
        ),
      );
    }

    if (_buffer.addMetric(metric)) return _exportBatch();
    return const Success(unit);
  }

  @override
  Future<ResultDart<void, TelemetryException>> exportEvent(
    TelemetryEvent event,
  ) async {
    if (!_isInitialized) {
      return const Failure(
        TelemetryException(
          message: 'Telemetry not initialized',
          code: 'NOT_INITIALIZED',
        ),
      );
    }

    if (_buffer.addEvent(event)) return _exportBatch();
    return const Success(unit);
  }

  @override
  Future<ResultDart<void, TelemetryException>> updateTrace({
    required String traceId,
    required DateTime endTime,
    Map<String, String> attributes = const {},
  }) async {
    if (!_isInitialized) {
      return const Failure(
        TelemetryException(
          message: 'Telemetry not initialized',
          code: 'NOT_INITIALIZED',
        ),
      );
    }

    try {
      final updatedTrace = Trace(
        traceId: traceId,
        name: '',
        startTime: DateTime.now().subtract(const Duration(seconds: 1)),
        endTime: endTime,
        attributes: attributes,
      );
      final traceJson = _serializeTrace(updatedTrace);
      _checkNative(_ffi.exportTrace(traceJson), 'updateTrace');
      return const Success(unit);
    } on Exception catch (error) {
      return Failure(
        TelemetryException(
          message: 'Failed to update trace: $traceId ($error)',
          code: 'UPDATE_TRACE_FAILED',
        ),
      );
    }
  }

  @override
  Future<ResultDart<void, TelemetryException>> updateSpan({
    required String spanId,
    required DateTime endTime,
    Map<String, String> attributes = const {},
  }) async {
    if (!_isInitialized) {
      return const Failure(
        TelemetryException(
          message: 'Telemetry not initialized',
          code: 'NOT_INITIALIZED',
        ),
      );
    }

    try {
      final updatedSpan = Span(
        spanId: spanId,
        parentSpanId: '',
        traceId: '',
        name: '',
        startTime: DateTime.now().subtract(const Duration(seconds: 1)),
        endTime: endTime,
        attributes: attributes,
      );
      final spanJson = _serializeSpan(updatedSpan);
      _checkNative(_ffi.exportSpan(spanJson), 'updateSpan');
      return const Success(unit);
    } on Exception catch (error) {
      return Failure(
        TelemetryException(
          message: 'Failed to update span: $spanId ($error)',
          code: 'UPDATE_SPAN_FAILED',
        ),
      );
    }
  }

  @override
  Future<ResultDart<void, TelemetryException>> flush() async {
    if (!_isInitialized) {
      return const Failure(
        TelemetryException(
          message: 'Telemetry not initialized',
          code: 'NOT_INITIALIZED',
        ),
      );
    }

    return _flushPending();
  }

  Future<ResultDart<void, TelemetryException>> _flushPending() async {
    final result = await _exportBatch();
    final error = _backgroundFailure;
    _backgroundFailure = null;
    return error == null ? result : Failure(error);
  }

  @override
  Future<ResultDart<void, TelemetryException>> shutdown() async {
    if (!_isInitialized) {
      return const Success(unit);
    }
    _isInitialized = false;
    _buffer.stopPeriodicFlush();
    final result = await _flushPending();
    _buffer.dispose();
    try {
      _checkNative(_ffi.shutdown(), 'shutdown');
      return result;
    } on Exception catch (e) {
      return Failure(
        TelemetryShutdownException(
          message: 'Failed to shutdown telemetry: $e',
        ),
      );
    }
  }
}

/// Retry individual native deliveries, never a buffer insertion or whole batch.
class _RetryHelper {
  _RetryHelper({
    required int maxRetries,
    required Duration baseDelay,
    required Duration maxDelay,
  })  : _maxRetries = maxRetries,
        _baseDelay = baseDelay,
        _maxDelay = maxDelay;

  final int _maxRetries;
  final Duration _baseDelay;
  final Duration _maxDelay;
  final Random _random = Random.secure();

  Future<void> execute(void Function() operation) async {
    for (var attempt = 0;; attempt++) {
      try {
        operation();
        return;
      } on Exception catch (error, stack) {
        if (attempt >= _maxRetries) {
          throw TelemetryExportException(
            message: 'Export failed after $attempt retries: $error',
            attemptNumber: attempt,
            stackTrace: stack,
          );
        }
        await Future<void>.delayed(_calculateDelay(attempt));
      }
    }
  }

  /// Calculates delay for given attempt using exponential backoff with jitter.
  Duration _calculateDelay(int attempt) {
    // Exponential backoff: baseDelay * 2^attempt
    final exponentialDelay = _baseDelay.inMilliseconds * (1 << attempt);

    // Cap at maxDelay
    final cappedDelay = min(exponentialDelay, _maxDelay.inMilliseconds);

    // Add jitter: +/- jitterFactor * delay
    const jitterFactor = 0.1;
    final jitter = (_random.nextDouble() * 2 - 1) * jitterFactor * cappedDelay;
    final finalDelay =
        (cappedDelay + jitter).clamp(0, _maxDelay.inMilliseconds);

    return Duration(milliseconds: finalDelay.toInt());
  }
}
