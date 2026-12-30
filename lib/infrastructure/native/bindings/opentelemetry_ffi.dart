import 'dart:convert';
import 'dart:ffi' as ffi;

import 'package:ffi/ffi.dart';
import 'package:odbc_fast/infrastructure/native/bindings/library_loader.dart';

/// Contract used by telemetry repositories to call native telemetry functions.
abstract class TelemetryNativeClient {
  int initialize([String otlpEndpoint = '']);
  int exportTrace(String traceJson);
  int exportTraceToString(String input);
  int exportSpan(String spanJson);
  int exportMetric(String metricJson);
  int exportEvent(String eventJson);
  int updateTrace(String traceId, String endTime, String attributesJson);
  int updateSpan(String spanId, String endTime, String attributesJson);
  int flush();
  int shutdown();
  String getLastErrorMessage();
}

/// OpenTelemetry FFI wrapper backed by the native ODBC engine library.
///
/// For backward compatibility with previous stub behavior:
/// - Success is returned as `1`
/// - Failure is returned as `0`/non-zero native code
class OpenTelemetryFFI implements TelemetryNativeClient {
  OpenTelemetryFFI() : this._();

  OpenTelemetryFFI._() {
    _library = loadOdbcLibrary();
    _bindSymbols();
  }

  static const int _errorBufferSize = 8 * 1024;

  late final ffi.DynamicLibrary _library;

  ffi.Pointer<
      ffi.NativeFunction<
          ffi.Int32 Function(
            ffi.Pointer<ffi.Int8>,
            ffi.Pointer<ffi.Uint8>,
            ffi.Pointer<ffi.Uint8>,
          )>>? _otelInitPtr;
  ffi.Pointer<
          ffi.NativeFunction<
              ffi.Int32 Function(ffi.Pointer<ffi.Uint8>, ffi.IntPtr)>>?
      _otelExportTracePtr;
  ffi.Pointer<
          ffi.NativeFunction<
              ffi.Int32 Function(ffi.Pointer<ffi.Uint8>, ffi.IntPtr)>>?
      _otelExportTraceToStringPtr;
  ffi.Pointer<
      ffi.NativeFunction<
          ffi.Int32 Function(
            ffi.Pointer<ffi.Uint8>,
            ffi.Pointer<ffi.IntPtr>,
          )>>? _otelGetLastErrorPtr;
  ffi.Pointer<ffi.NativeFunction<ffi.Void Function()>>? _otelCleanupStringsPtr;
  ffi.Pointer<ffi.NativeFunction<ffi.Void Function()>>? _otelShutdownPtr;

  bool _initialized = false;
  String _lastLocalError = '';

  bool get _symbolsAvailable =>
      _otelInitPtr != null &&
      _otelExportTracePtr != null &&
      _otelExportTraceToStringPtr != null &&
      _otelGetLastErrorPtr != null &&
      _otelCleanupStringsPtr != null &&
      _otelShutdownPtr != null;

  void _bindSymbols() {
    try {
      _otelInitPtr = _library.lookup('otel_init');
      _otelExportTracePtr = _library.lookup('otel_export_trace');
      _otelExportTraceToStringPtr =
          _library.lookup('otel_export_trace_to_string');
      _otelGetLastErrorPtr = _library.lookup('otel_get_last_error');
      _otelCleanupStringsPtr = _library.lookup('otel_cleanup_strings');
      _otelShutdownPtr = _library.lookup('otel_shutdown');
    } on Object catch (_) {
      _lastLocalError =
          'OpenTelemetry symbols not found in loaded native library.';
      _otelInitPtr = null;
      _otelExportTracePtr = null;
      _otelExportTraceToStringPtr = null;
      _otelGetLastErrorPtr = null;
      _otelCleanupStringsPtr = null;
      _otelShutdownPtr = null;
    }
  }

  // Native failure code 1 must not alias the legacy success value.
  int _legacySuccessCode(int nativeCode) => switch (nativeCode) {
        0 => 1,
        1 => 0,
        _ => nativeCode,
      };

  /// Initializes telemetry exporter.
  ///
  /// Returns `1` on success to preserve legacy behavior.
  @override
  int initialize([String otlpEndpoint = '']) {
    if (!_symbolsAvailable) {
      return 0;
    }

    final endpointPtr = otlpEndpoint.toNativeUtf8();
    try {
      final result = _otelInitPtr!.asFunction<
          int Function(
            ffi.Pointer<ffi.Int8>,
            ffi.Pointer<ffi.Uint8>,
            ffi.Pointer<ffi.Uint8>,
          )>()(
        endpointPtr.cast<ffi.Int8>(),
        ffi.nullptr,
        ffi.nullptr,
      );
      if (result == 0) {
        _initialized = true;
      } else {
        _captureNativeError();
      }
      return _legacySuccessCode(result);
    } finally {
      malloc.free(endpointPtr);
    }
  }

  /// Exports a single trace JSON payload.
  @override
  int exportTrace(String traceJson) {
    if (!_initialized) {
      throw Exception('Not initialized');
    }
    if (!_symbolsAvailable) {
      return -1;
    }

    final bytes = utf8.encode(traceJson);
    final ptr = malloc<ffi.Uint8>(bytes.length);
    try {
      ptr.asTypedList(bytes.length).setAll(0, bytes);
      final result = _otelExportTracePtr!
          .asFunction<int Function(ffi.Pointer<ffi.Uint8>, int)>()(
        ptr,
        bytes.length,
      );
      if (result != 0) {
        _captureNativeError();
      }
      return _legacySuccessCode(result);
    } finally {
      malloc.free(ptr);
    }
  }

  /// Exports trace data to an output buffer (native behavior dependent).
  @override
  int exportTraceToString(String input) {
    if (!_initialized) {
      throw Exception('Not initialized');
    }
    if (!_symbolsAvailable) {
      return -1;
    }

    final encoded = utf8.encode(input);
    final len = encoded.isEmpty ? 1 : encoded.length;
    final out = malloc<ffi.Uint8>(len);
    try {
      if (encoded.isNotEmpty) {
        out.asTypedList(len).setAll(0, encoded);
      } else {
        out.value = 0;
      }
      final result = _otelExportTraceToStringPtr!
          .asFunction<int Function(ffi.Pointer<ffi.Uint8>, int)>()(
        out,
        len,
      );
      if (result != 0) {
        _captureNativeError();
      }
      return _legacySuccessCode(result);
    } finally {
      malloc.free(out);
    }
  }

  @override
  int exportSpan(String spanJson) => exportTrace(spanJson);
  @override
  int exportMetric(String metricJson) => exportTrace(metricJson);
  @override
  int exportEvent(String eventJson) => exportTrace(eventJson);

  @override
  int updateTrace(String traceId, String endTime, String attributesJson) =>
      _exportUpdate('trace_id', traceId, endTime, attributesJson);

  @override
  int updateSpan(String spanId, String endTime, String attributesJson) =>
      _exportUpdate('span_id', spanId, endTime, attributesJson);

  int _exportUpdate(String key, String id, String endTime, String attributes) {
    final Object? decoded;
    try {
      decoded = jsonDecode(attributes);
    } on FormatException {
      _lastLocalError = 'Invalid telemetry attributes JSON';
      return 0;
    }
    return exportTrace(
      jsonEncode({
        key: id,
        'end_time': endTime,
        'attributes': decoded,
      }),
    );
  }

  @override
  int flush() => 1;

  @override
  int shutdown() {
    final shutdownPtr = _otelShutdownPtr;
    if (shutdownPtr != null) {
      shutdownPtr.asFunction<void Function()>()();
    }
    _initialized = false;
    return 1;
  }

  String _readNativeLastError() {
    final getErrorPtr = _otelGetLastErrorPtr;
    if (getErrorPtr == null) {
      return _lastLocalError;
    }

    final buffer = malloc<ffi.Uint8>(_errorBufferSize);
    final len = malloc<ffi.IntPtr>()..value = _errorBufferSize;
    try {
      final result = getErrorPtr.asFunction<
          int Function(
            ffi.Pointer<ffi.Uint8>,
            ffi.Pointer<ffi.IntPtr>,
          )>()(
        buffer,
        len,
      );
      if (result != 0) {
        return _lastLocalError;
      }

      final nativeLen = len.value;
      if (nativeLen <= 0) {
        return '';
      }
      final safeLen =
          nativeLen > _errorBufferSize ? _errorBufferSize : nativeLen;
      final bytes =
          buffer.asTypedList(safeLen).takeWhile((b) => b != 0).toList();
      return utf8.decode(bytes, allowMalformed: true);
    } finally {
      malloc
        ..free(buffer)
        ..free(len);
    }
  }

  void _captureNativeError() {
    final nativeError = _readNativeLastError();
    if (nativeError.isNotEmpty && nativeError != 'No error') {
      _lastLocalError = nativeError;
    }
  }

  @override
  String getLastErrorMessage() {
    final nativeError = _readNativeLastError();
    if (nativeError.isNotEmpty && nativeError != 'No error') {
      return nativeError;
    }
    return _lastLocalError;
  }
}
