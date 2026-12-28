// FFI bindings must match native C/Rust symbol names exactly.

library;

import 'dart:ffi' as ffi;

part 'odbc_bindings_connection.dart';
part 'odbc_bindings_query.dart';
part 'odbc_bindings_stream.dart';
part 'odbc_bindings_transaction.dart';
part 'odbc_bindings_xa.dart';
part 'odbc_bindings_pool.dart';
part 'odbc_bindings_types.dart';

/// Shared native library handle for [OdbcBindings] mixins.
abstract class _OdbcBindingsState {
  _OdbcBindingsState(this._dylib);

  final ffi.DynamicLibrary _dylib;
}

/// Low-level FFI bindings for the native ODBC engine.
class OdbcBindings extends _OdbcBindingsState
    with
        _OdbcBindingsConnection,
        _OdbcBindingsQuery,
        _OdbcBindingsStream,
        _OdbcBindingsTransaction,
        _OdbcBindingsXa,
        _OdbcBindingsPool {
  OdbcBindings(
    super._dylib, {
    bool enableCountEvidence = true,
    bool enableBulkDiagnostics = true,
  }) {
    _bindConnection();
    _bindQuery(
      enableCountEvidence: enableCountEvidence,
      enableBulkDiagnostics: enableBulkDiagnostics,
    );
    _bindStream();
    _bindTransaction();
    _bindXa();
    _bindPool();
  }
}

typedef _Post = ffi.Pointer<
    ffi.NativeFunction<
        ffi.Int8 Function(ffi.Int64, ffi.Pointer<ffi.Dart_CObject>)>>;

/// Optional entrypoints are resolved on the same handle as the query.
extension EngineFeatures on OdbcBindings {
  /// Single-shot bulk insert with a caller-owned diagnostic buffer.
  NativeParallelBulk? get parallelWithDiagnostics => _parallelDiagnostics;

  /// Optional buffered multi-result call with per-item count evidence.
  NativeCountQuery? get multiWithCounts => _countQuery;

  bool subscribe(int request, int port) {
    if (!_dylib.providesSymbol('odbc_async_subscribe')) return false;
    final register = _dylib
        .lookup<
            ffi.NativeFunction<
                ffi.Int32 Function(
                  ffi.Uint32,
                  ffi.Int64,
                  _Post,
                )>>('odbc_async_subscribe')
        .asFunction<int Function(int, int, _Post)>();
    return register(request, port, ffi.NativeApi.postCObject) == 1;
  }

  bool get supportsNativeTypes =>
      _dylib.providesSymbol('odbc_enable_native_types');

  bool enableNativeTypes(int id) =>
      _dylib
          .lookup<ffi.NativeFunction<ffi.Int32 Function(ffi.Uint32)>>(
            'odbc_enable_native_types',
          )
          .asFunction<int Function(int)>()(id) ==
      0;
}
