// FFI bindings mirror exported C symbol names; snake_case identifiers are
// intentional for 1:1 native API mapping.
// ignore_for_file: non_constant_identifier_names

part of 'odbc_bindings.dart';

mixin _OdbcBindingsStream on _OdbcBindingsState {
  void _bindStream() {
    _odbc_stream_start_ptr = _dylib.lookup('odbc_stream_start');
    try {
      _odbc_stream_start_async_ptr = _dylib.lookup('odbc_stream_start_async');
      _odbc_stream_multi_start_batched_ptr =
          _dylib.lookup('odbc_stream_multi_start_batched');
      _odbc_stream_multi_start_async_ptr =
          _dylib.lookup('odbc_stream_multi_start_async');
      _odbc_stream_poll_async_ptr = _dylib.lookup('odbc_stream_poll_async');
    } on Object catch (_) {
      _odbc_stream_start_async_ptr = null;
      _odbc_stream_multi_start_batched_ptr = null;
      _odbc_stream_multi_start_async_ptr = null;
      _odbc_stream_poll_async_ptr = null;
    }
    _odbc_stream_fetch_ptr = _dylib.lookup('odbc_stream_fetch');
    _odbc_stream_cancel_ptr = _dylib.lookup('odbc_stream_cancel');
    _odbc_stream_close_ptr = _dylib.lookup('odbc_stream_close');
    _odbc_stream_start_batched_ptr = _dylib.lookup('odbc_stream_start_batched');
    try {
      _odbc_stream_start_batched_options_ptr =
          _dylib.lookup('odbc_stream_start_batched_options');
    } on Object catch (_) {
      _odbc_stream_start_batched_options_ptr = null;
    }
    try {
      _odbc_stream_start_batched_params_ptr =
          _dylib.lookup('odbc_stream_start_batched_params');
      _odbc_stream_start_batched_params_options_ptr =
          _dylib.lookup('odbc_stream_start_batched_params_options');
    } on Object catch (_) {
      _odbc_stream_start_batched_params_ptr = null;
      _odbc_stream_start_batched_params_options_ptr = null;
    }
    try {
      _odbc_stream_start_async_options_ptr =
          _dylib.lookup('odbc_stream_start_async_options');
    } on Object catch (_) {
      _odbc_stream_start_async_options_ptr = null;
    }
    try {
      _odbc_stream_start_async_params_ptr =
          _dylib.lookup('odbc_stream_start_async_params');
      _odbc_stream_start_async_params_options_ptr =
          _dylib.lookup('odbc_stream_start_async_params_options');
    } on Object catch (_) {
      _odbc_stream_start_async_params_ptr = null;
      _odbc_stream_start_async_params_options_ptr = null;
    }
    try {
      _odbc_stream_multi_start_batched_options_ptr =
          _dylib.lookup('odbc_stream_multi_start_batched_options');
      _odbc_stream_multi_start_async_options_ptr =
          _dylib.lookup('odbc_stream_multi_start_async_options');
    } on Object catch (_) {
      _odbc_stream_multi_start_batched_options_ptr = null;
      _odbc_stream_multi_start_async_options_ptr = null;
    }
    try {
      _odbc_stream_multi_start_batched_params_options_ptr =
          _dylib.lookup('odbc_stream_multi_start_batched_params_options');
      _odbc_stream_multi_start_async_params_options_ptr =
          _dylib.lookup('odbc_stream_multi_start_async_params_options');
    } on Object catch (_) {
      _odbc_stream_multi_start_batched_params_options_ptr = null;
      _odbc_stream_multi_start_async_params_options_ptr = null;
    }
  }

  late final ffi.Pointer<ffi.NativeFunction<odbc_stream_start_func>>
      _odbc_stream_start_ptr;
  late final int Function(int, ffi.Pointer<Utf8>, int) _odbc_stream_start_fn =
      _odbc_stream_start_ptr
          .asFunction<int Function(int, ffi.Pointer<Utf8>, int)>();

  ffi.Pointer<ffi.NativeFunction<odbc_stream_start_async_func>>?
      _odbc_stream_start_async_ptr;
  late final int Function(int, ffi.Pointer<Utf8>, int, int)?
      _odbc_stream_start_async_fn = _odbc_stream_start_async_ptr
          ?.asFunction<int Function(int, ffi.Pointer<Utf8>, int, int)>();

  ffi.Pointer<ffi.NativeFunction<odbc_stream_multi_start_batched_func>>?
      _odbc_stream_multi_start_batched_ptr;
  late final int Function(int, ffi.Pointer<Utf8>, int)?
      _odbc_stream_multi_start_batched_fn = _odbc_stream_multi_start_batched_ptr
          ?.asFunction<int Function(int, ffi.Pointer<Utf8>, int)>();

  ffi.Pointer<ffi.NativeFunction<odbc_stream_multi_start_async_func>>?
      _odbc_stream_multi_start_async_ptr;
  late final int Function(int, ffi.Pointer<Utf8>, int)?
      _odbc_stream_multi_start_async_fn = _odbc_stream_multi_start_async_ptr
          ?.asFunction<int Function(int, ffi.Pointer<Utf8>, int)>();

  ffi.Pointer<ffi.NativeFunction<odbc_stream_poll_async_func>>?
      _odbc_stream_poll_async_ptr;
  late final int Function(int, ffi.Pointer<ffi.Int32>)?
      _odbc_stream_poll_async_fn = _odbc_stream_poll_async_ptr
          ?.asFunction<int Function(int, ffi.Pointer<ffi.Int32>)>();

  late final ffi.Pointer<ffi.NativeFunction<odbc_stream_fetch_func>>
      _odbc_stream_fetch_ptr;
  late final int Function(
    int,
    ffi.Pointer<ffi.Uint8>,
    int,
    ffi.Pointer<ffi.Uint32>,
    ffi.Pointer<ffi.Uint8>,
  ) _odbc_stream_fetch_fn = _odbc_stream_fetch_ptr.asFunction<
      int Function(
        int,
        ffi.Pointer<ffi.Uint8>,
        int,
        ffi.Pointer<ffi.Uint32>,
        ffi.Pointer<ffi.Uint8>,
      )>();

  late final ffi.Pointer<ffi.NativeFunction<odbc_stream_cancel_func>>
      _odbc_stream_cancel_ptr;
  late final int Function(int) _odbc_stream_cancel_fn =
      _odbc_stream_cancel_ptr.asFunction<int Function(int)>();

  late final ffi.Pointer<ffi.NativeFunction<odbc_stream_close_func>>
      _odbc_stream_close_ptr;
  late final int Function(int) _odbc_stream_close_fn =
      _odbc_stream_close_ptr.asFunction<int Function(int)>();

  late final ffi.Pointer<ffi.NativeFunction<odbc_stream_start_batched_func>>
      _odbc_stream_start_batched_ptr;
  late final int Function(int, ffi.Pointer<Utf8>, int, int)
      _odbc_stream_start_batched_fn = _odbc_stream_start_batched_ptr
          .asFunction<int Function(int, ffi.Pointer<Utf8>, int, int)>();

  ffi.Pointer<ffi.NativeFunction<odbc_stream_start_batched_options_func>>?
      _odbc_stream_start_batched_options_ptr;
  late final int Function(int, ffi.Pointer<Utf8>, int, int, int)?
      _odbc_stream_start_batched_options_fn =
      _odbc_stream_start_batched_options_ptr
          ?.asFunction<int Function(int, ffi.Pointer<Utf8>, int, int, int)>();

  ffi.Pointer<ffi.NativeFunction<odbc_stream_start_batched_params_func>>?
      _odbc_stream_start_batched_params_ptr;
  late final int Function(
    int,
    ffi.Pointer<Utf8>,
    ffi.Pointer<ffi.Uint8>,
    int,
    int,
    int,
  )? _odbc_stream_start_batched_params_fn =
      _odbc_stream_start_batched_params_ptr?.asFunction<
          int Function(
            int,
            ffi.Pointer<Utf8>,
            ffi.Pointer<ffi.Uint8>,
            int,
            int,
            int,
          )>();

  ffi.Pointer<
          ffi.NativeFunction<odbc_stream_start_batched_params_options_func>>?
      _odbc_stream_start_batched_params_options_ptr;
  late final int Function(
    int,
    ffi.Pointer<Utf8>,
    ffi.Pointer<ffi.Uint8>,
    int,
    int,
    int,
    int,
  )? _odbc_stream_start_batched_params_options_fn =
      _odbc_stream_start_batched_params_options_ptr?.asFunction<
          int Function(
            int,
            ffi.Pointer<Utf8>,
            ffi.Pointer<ffi.Uint8>,
            int,
            int,
            int,
            int,
          )>();

  ffi.Pointer<ffi.NativeFunction<odbc_stream_start_async_options_func>>?
      _odbc_stream_start_async_options_ptr;
  late final int Function(int, ffi.Pointer<Utf8>, int, int, int)?
      _odbc_stream_start_async_options_fn = _odbc_stream_start_async_options_ptr
          ?.asFunction<int Function(int, ffi.Pointer<Utf8>, int, int, int)>();

  ffi.Pointer<ffi.NativeFunction<odbc_stream_start_async_params_func>>?
      _odbc_stream_start_async_params_ptr;
  late final int Function(
    int,
    ffi.Pointer<Utf8>,
    ffi.Pointer<ffi.Uint8>,
    int,
    int,
    int,
  )? _odbc_stream_start_async_params_fn =
      _odbc_stream_start_async_params_ptr?.asFunction<
          int Function(
            int,
            ffi.Pointer<Utf8>,
            ffi.Pointer<ffi.Uint8>,
            int,
            int,
            int,
          )>();

  ffi.Pointer<ffi.NativeFunction<odbc_stream_start_async_params_options_func>>?
      _odbc_stream_start_async_params_options_ptr;
  late final int Function(
    int,
    ffi.Pointer<Utf8>,
    ffi.Pointer<ffi.Uint8>,
    int,
    int,
    int,
    int,
  )? _odbc_stream_start_async_params_options_fn =
      _odbc_stream_start_async_params_options_ptr?.asFunction<
          int Function(
            int,
            ffi.Pointer<Utf8>,
            ffi.Pointer<ffi.Uint8>,
            int,
            int,
            int,
            int,
          )>();

  ffi.Pointer<ffi.NativeFunction<odbc_stream_multi_start_batched_options_func>>?
      _odbc_stream_multi_start_batched_options_ptr;
  late final int Function(int, ffi.Pointer<Utf8>, int, int, int)?
      _odbc_stream_multi_start_batched_options_fn =
      _odbc_stream_multi_start_batched_options_ptr
          ?.asFunction<int Function(int, ffi.Pointer<Utf8>, int, int, int)>();

  ffi.Pointer<ffi.NativeFunction<odbc_stream_multi_start_async_options_func>>?
      _odbc_stream_multi_start_async_options_ptr;
  late final int Function(int, ffi.Pointer<Utf8>, int, int, int)?
      _odbc_stream_multi_start_async_options_fn =
      _odbc_stream_multi_start_async_options_ptr
          ?.asFunction<int Function(int, ffi.Pointer<Utf8>, int, int, int)>();

  ffi.Pointer<
          ffi
          .NativeFunction<odbc_stream_multi_start_batched_params_options_func>>?
      _odbc_stream_multi_start_batched_params_options_ptr;
  late final int Function(
    int,
    ffi.Pointer<Utf8>,
    ffi.Pointer<ffi.Uint8>,
    int,
    int,
    int,
    int,
  )? _odbc_stream_multi_start_batched_params_options_fn =
      _odbc_stream_multi_start_batched_params_options_ptr?.asFunction<
          int Function(
            int,
            ffi.Pointer<Utf8>,
            ffi.Pointer<ffi.Uint8>,
            int,
            int,
            int,
            int,
          )>();

  ffi.Pointer<
          ffi
          .NativeFunction<odbc_stream_multi_start_async_params_options_func>>?
      _odbc_stream_multi_start_async_params_options_ptr;
  late final int Function(
    int,
    ffi.Pointer<Utf8>,
    ffi.Pointer<ffi.Uint8>,
    int,
    int,
    int,
    int,
  )? _odbc_stream_multi_start_async_params_options_fn =
      _odbc_stream_multi_start_async_params_options_ptr?.asFunction<
          int Function(
            int,
            ffi.Pointer<Utf8>,
            ffi.Pointer<ffi.Uint8>,
            int,
            int,
            int,
            int,
          )>();

  /// True when the loaded native library exports columnar batched streaming
  /// (`odbc_stream_start_batched_options`, v4.2+).
  bool get supportsStreamResultEncodingOptions =>
      _odbc_stream_start_batched_options_ptr != null;

  /// True when batched streaming with params accepts explicit wire encoding.
  bool get supportsStreamStartParamsOptions =>
      _odbc_stream_start_batched_params_options_ptr != null;

  /// True when batched streaming accepts a parameter buffer.
  bool get supportsStreamStartParams =>
      _odbc_stream_start_batched_params_ptr != null;

  /// True when async batched streaming accepts explicit wire encoding
  /// (`odbc_stream_start_async_options`, v4.2+).
  bool get supportsStreamAsyncEncodingOptions =>
      _odbc_stream_start_async_options_ptr != null;

  /// True when async batched streaming accepts a parameter buffer.
  bool get supportsStreamAsyncStartParams =>
      _odbc_stream_start_async_params_ptr != null;

  /// True when multi-result batched streaming accepts explicit wire encoding
  /// (`odbc_stream_multi_start_batched_options`, v4.2+).
  bool get supportsMultiResultStreamEncodingOptions =>
      _odbc_stream_multi_start_batched_options_ptr != null;

  /// True when multi-result async streaming accepts explicit wire encoding.
  bool get supportsMultiResultStreamAsyncEncodingOptions =>
      _odbc_stream_multi_start_async_options_ptr != null;

  bool get supportsAsyncStreamApi =>
      _odbc_stream_start_async_ptr != null &&
      _odbc_stream_poll_async_ptr != null;

  /// True when the loaded native library exports
  /// `odbc_stream_multi_start_batched` (added in v3.3.0). Used by
  /// `OdbcNative.streamMultiStartBatched` to refuse silently on older
  /// binaries.

  bool get supportsMultiResultStream =>
      _odbc_stream_multi_start_batched_ptr != null;

  /// True when the loaded native library exports
  /// `odbc_transaction_begin_v2` (added in Sprint 4.1). Callers that need
  /// the `accessMode` (`READ ONLY` / `READ WRITE`) parameter should gate
  /// on this flag; older binaries silently fall back to v1, which is
  /// equivalent to always passing `accessMode = readWrite`.

  bool get supportsAsyncMultiResultStream =>
      _odbc_stream_multi_start_async_ptr != null &&
      _odbc_stream_poll_async_ptr != null;

  int odbc_stream_start(
    int connId,
    ffi.Pointer<Utf8> sql,
    int chunkSize,
  ) =>
      _odbc_stream_start_fn(connId, sql, chunkSize);

  int? odbc_stream_start_async(
    int connId,
    ffi.Pointer<Utf8> sql,
    int fetchSize,
    int chunkSize,
  ) {
    final fn = _odbc_stream_start_async_fn;
    if (fn == null) return null;
    return fn(connId, sql, fetchSize, chunkSize);
  }

  /// Starts a streaming multi-result batch in batched mode.
  /// Returns `null` if the native library predates v3.3.0.

  int? odbc_stream_multi_start_batched(
    int connId,
    ffi.Pointer<Utf8> sql,
    int chunkSize,
  ) {
    final fn = _odbc_stream_multi_start_batched_fn;
    if (fn == null) return null;
    return fn(connId, sql, chunkSize);
  }

  /// Starts a streaming multi-result batch in async mode (poll + fetch).
  /// Returns `null` if the native library predates v3.3.0.

  int? odbc_stream_multi_start_async(
    int connId,
    ffi.Pointer<Utf8> sql,
    int chunkSize,
  ) {
    final fn = _odbc_stream_multi_start_async_fn;
    if (fn == null) return null;
    return fn(connId, sql, chunkSize);
  }

  int? odbc_stream_poll_async(int streamId, ffi.Pointer<ffi.Int32> outStatus) {
    final fn = _odbc_stream_poll_async_fn;
    if (fn == null) return null;
    return fn(streamId, outStatus);
  }

  int odbc_stream_fetch(
    int streamId,
    ffi.Pointer<ffi.Uint8> outBuf,
    int bufLen,
    ffi.Pointer<ffi.Uint32> outWritten,
    ffi.Pointer<ffi.Uint8> hasMore,
  ) =>
      _odbc_stream_fetch_fn(streamId, outBuf, bufLen, outWritten, hasMore);

  int odbc_stream_cancel(int streamId) => _odbc_stream_cancel_fn(streamId);

  int odbc_stream_close(int streamId) => _odbc_stream_close_fn(streamId);

  int odbc_stream_start_batched(
    int connId,
    ffi.Pointer<Utf8> sql,
    int fetchSize,
    int chunkSize,
  ) =>
      _odbc_stream_start_batched_fn(connId, sql, fetchSize, chunkSize);

  int? odbc_stream_start_batched_options(
    int connId,
    ffi.Pointer<Utf8> sql,
    int fetchSize,
    int chunkSize,
    int resultEncoding,
  ) {
    final fn = _odbc_stream_start_batched_options_fn;
    if (fn == null) return null;
    return fn(connId, sql, fetchSize, chunkSize, resultEncoding);
  }

  int? odbc_stream_start_batched_params(
    int connId,
    ffi.Pointer<Utf8> sql,
    ffi.Pointer<ffi.Uint8> paramsBuffer,
    int paramsLen,
    int fetchSize,
    int chunkSize,
  ) {
    final fn = _odbc_stream_start_batched_params_fn;
    if (fn == null) return null;
    return fn(connId, sql, paramsBuffer, paramsLen, fetchSize, chunkSize);
  }

  int? odbc_stream_start_batched_params_options(
    int connId,
    ffi.Pointer<Utf8> sql,
    ffi.Pointer<ffi.Uint8> paramsBuffer,
    int paramsLen,
    int fetchSize,
    int chunkSize,
    int resultEncoding,
  ) {
    final fn = _odbc_stream_start_batched_params_options_fn;
    if (fn == null) return null;
    return fn(
      connId,
      sql,
      paramsBuffer,
      paramsLen,
      fetchSize,
      chunkSize,
      resultEncoding,
    );
  }

  int? odbc_stream_start_async_options(
    int connId,
    ffi.Pointer<Utf8> sql,
    int fetchSize,
    int chunkSize,
    int resultEncoding,
  ) {
    final fn = _odbc_stream_start_async_options_fn;
    if (fn == null) return null;
    return fn(connId, sql, fetchSize, chunkSize, resultEncoding);
  }

  int? odbc_stream_start_async_params(
    int connId,
    ffi.Pointer<Utf8> sql,
    ffi.Pointer<ffi.Uint8> paramsBuffer,
    int paramsLen,
    int fetchSize,
    int chunkSize,
  ) {
    final fn = _odbc_stream_start_async_params_fn;
    if (fn == null) return null;
    return fn(connId, sql, paramsBuffer, paramsLen, fetchSize, chunkSize);
  }

  int? odbc_stream_start_async_params_options(
    int connId,
    ffi.Pointer<Utf8> sql,
    ffi.Pointer<ffi.Uint8> paramsBuffer,
    int paramsLen,
    int fetchSize,
    int chunkSize,
    int resultEncoding,
  ) {
    final fn = _odbc_stream_start_async_params_options_fn;
    if (fn == null) return null;
    return fn(
      connId,
      sql,
      paramsBuffer,
      paramsLen,
      fetchSize,
      chunkSize,
      resultEncoding,
    );
  }

  int? odbc_stream_multi_start_batched_options(
    int connId,
    ffi.Pointer<Utf8> sql,
    int fetchSize,
    int chunkSize,
    int resultEncoding,
  ) {
    final fn = _odbc_stream_multi_start_batched_options_fn;
    if (fn == null) return null;
    return fn(connId, sql, fetchSize, chunkSize, resultEncoding);
  }

  int? odbc_stream_multi_start_async_options(
    int connId,
    ffi.Pointer<Utf8> sql,
    int fetchSize,
    int chunkSize,
    int resultEncoding,
  ) {
    final fn = _odbc_stream_multi_start_async_options_fn;
    if (fn == null) return null;
    return fn(connId, sql, fetchSize, chunkSize, resultEncoding);
  }

  bool get supportsMultiResultStreamParams =>
      _odbc_stream_multi_start_batched_params_options_ptr != null;

  bool get supportsAsyncMultiResultStreamParams =>
      _odbc_stream_multi_start_async_params_options_ptr != null;

  int? odbc_stream_multi_start_batched_params_options(
    int connId,
    ffi.Pointer<Utf8> sql,
    ffi.Pointer<ffi.Uint8> paramsBuffer,
    int paramsLen,
    int fetchSize,
    int chunkSize,
    int resultEncoding,
  ) {
    final fn = _odbc_stream_multi_start_batched_params_options_fn;
    if (fn == null) return null;
    return fn(
      connId,
      sql,
      paramsBuffer,
      paramsLen,
      fetchSize,
      chunkSize,
      resultEncoding,
    );
  }

  int? odbc_stream_multi_start_async_params_options(
    int connId,
    ffi.Pointer<Utf8> sql,
    ffi.Pointer<ffi.Uint8> paramsBuffer,
    int paramsLen,
    int fetchSize,
    int chunkSize,
    int resultEncoding,
  ) {
    final fn = _odbc_stream_multi_start_async_params_options_fn;
    if (fn == null) return null;
    return fn(
      connId,
      sql,
      paramsBuffer,
      paramsLen,
      fetchSize,
      chunkSize,
      resultEncoding,
    );
  }
}
