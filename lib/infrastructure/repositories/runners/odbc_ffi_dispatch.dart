import 'package:odbc_fast/domain/errors/odbc_error.dart';
import 'package:odbc_fast/infrastructure/native/async_native_odbc_connection.dart';
import 'package:odbc_fast/infrastructure/native/errors/native_call_context.dart';
import 'package:odbc_fast/infrastructure/native/errors/odbc_error_translator.dart';
import 'package:odbc_fast/infrastructure/native/errors/structured_error.dart';
import 'package:odbc_fast/infrastructure/native/native_odbc_connection.dart';
import 'package:odbc_fast/infrastructure/native/odbc_backend.dart';
import 'package:odbc_fast/infrastructure/repositories/runners/odbc_repository_types.dart';
import 'package:result_dart/result_dart.dart';

/// Centralises sync/async FFI dispatch and native error translation for
/// repository runners.
class OdbcFfiDispatch {
  OdbcFfiDispatch(this._backend);

  final OdbcBackend _backend;

  OdbcBackend get backend => _backend;

  bool get isAsync => _backend.isAsync;

  NativeOdbcConnection get sync => switch (_backend) {
        SyncBackend(:final connection) => connection,
        AsyncBackend() => throw StateError(
            'OdbcFfiDispatch: sync access on async backend',
          ),
      };

  AsyncNativeOdbcConnection get async => switch (_backend) {
        AsyncBackend(:final connection) => connection,
        SyncBackend() => throw StateError(
            'OdbcFfiDispatch: async access on sync backend',
          ),
      };

  OdbcError _exception(Object cause, StackTrace stack, String operation) {
    final captured = NativeCallContext.takeFailure();
    return captured?.withDetails(
          captured.details.copyWith(cause: cause, stackTrace: stack),
        ) ??
        translateOdbcError(cause, operation: operation, stackTrace: stack);
  }

  Future<Result<Unit>> runBoolFfi({
    required bool Function(NativeOdbcConnection) sync,
    required Future<bool> Function(AsyncNativeOdbcConnection) async,
    required OdbcErrorFactoryFn errorFactory,
    String? fallbackMessage,
    int? nativeConnectionId,
  }) async {
    try {
      final ok = switch (_backend) {
        SyncBackend(:final connection) => sync(connection),
        AsyncBackend(:final connection) => await async(connection),
      };
      if (ok) return const Success(unit);
      return await convertNativeErrorToFailure<Unit>(
        errorFactory: errorFactory,
        fallbackMessage: fallbackMessage,
        nativeConnectionId: nativeConnectionId,
      );
    } on Exception catch (e, st) {
      return Failure<Unit, OdbcError>(
        _exception(e, st, 'runBoolFfi'),
      );
    }
  }

  Future<Result<Unit>> runBoolFfiWithCleanup({
    required bool Function(NativeOdbcConnection) sync,
    required Future<bool> Function(AsyncNativeOdbcConnection) async,
    required void Function() onSuccess,
    required OdbcErrorFactoryFn errorFactory,
    String? fallbackMessage,
    int? nativeConnectionId,
  }) async {
    try {
      final ok = switch (_backend) {
        SyncBackend(:final connection) => sync(connection),
        AsyncBackend(:final connection) => await async(connection),
      };
      if (ok) {
        onSuccess();
        return const Success(unit);
      }
      return await convertNativeErrorToFailure<Unit>(
        errorFactory: errorFactory,
        fallbackMessage: fallbackMessage,
        nativeConnectionId: nativeConnectionId,
      );
    } on Exception catch (e, st) {
      return Failure<Unit, OdbcError>(
        _exception(e, st, 'runBoolFfiWithCleanup'),
      );
    }
  }

  Future<Result<int>> runIntFfi({
    required int Function(NativeOdbcConnection) sync,
    required Future<int> Function(AsyncNativeOdbcConnection) async,
    required bool Function(int code) isSuccess,
    required OdbcErrorFactoryFn errorFactory,
    String? fallbackMessage,
    int? nativeConnectionId,
  }) async {
    try {
      final code = switch (_backend) {
        SyncBackend(:final connection) => sync(connection),
        AsyncBackend(:final connection) => await async(connection),
      };
      if (isSuccess(code)) return Success(code);
      return await convertNativeErrorToFailure<int>(
        errorFactory: errorFactory,
        fallbackMessage: fallbackMessage,
        nativeConnectionId: nativeConnectionId,
      );
    } on Exception catch (e, st) {
      return Failure<int, OdbcError>(
        _exception(e, st, 'runIntFfi'),
      );
    }
  }

  Future<StructuredError?> getStructuredNativeError({
    int? nativeConnectionId,
  }) async {
    return switch (_backend) {
      SyncBackend(:final connection) => () {
          if (nativeConnectionId != null) {
            final scoped =
                connection.getStructuredErrorForConnection(nativeConnectionId);
            if (scoped != null) return scoped;
          }
          return connection.getStructuredError();
        }(),
      AsyncBackend(:final connection) => () async {
          if (nativeConnectionId != null) {
            final scoped = await connection
                .getStructuredErrorForConnection(nativeConnectionId);
            if (scoped != null) return scoped;
          }
          return connection.getStructuredError();
        }(),
    };
  }

  Future<Failure<T, OdbcError>> convertNativeErrorToFailure<T extends Object>({
    required OdbcErrorFactoryFn errorFactory,
    String? fallbackMessage,
    int? nativeConnectionId,
  }) async {
    final context = NativeCallContext.current;
    final captured = NativeCallContext.takeFailure();
    if (captured != null) {
      // A worker may already have assigned the default query code before
      // the operation-specific factory sees the driver fields.
      if (captured is QueryError && captured.code == OdbcErrorCode.query) {
        final classified = errorFactory(
          message: captured.message,
          sqlState: captured.sqlState,
          nativeCode: captured.nativeCode,
        );
        if (classified is! QueryError) {
          return Failure(
            classified.withDetails(
              captured.details.copyWith(code: classified.code),
            ),
          );
        }
      }
      return Failure(captured);
    }
    final fallback = fallbackMessage == null ||
            fallbackMessage.trim().isEmpty ||
            fallbackMessage == 'No error'
        ? 'The native operation failed'
        : fallbackMessage;
    // Real worker replies always capture at source, never ask another request
    // for a potentially unrelated global "last error".
    if (isAsync && (context?.receivedResponse ?? false)) {
      return Failure(
        errorFactory(message: fallback).withDetails(
          OdbcErrorDetails(
            connectionId: nativeConnectionId?.toString(),
            cause: StateError('Worker returned failure without a diagnostic'),
            stackTrace: StackTrace.current,
          ),
        ),
      );
    }
    try {
      final structuredError = await getStructuredNativeError(
        nativeConnectionId: nativeConnectionId,
      );
      if (structuredError != null) {
        final message = structuredError.message.trim();
        return Failure(
          errorFactory(
            message:
                message.isEmpty || message == 'No error' ? fallback : message,
            sqlState: structuredError.sqlStateString,
            nativeCode: structuredError.nativeCode,
          ),
        );
      }
      final message =
          (isAsync ? await async.getError() : sync.getError()).trim();
      return Failure(
        errorFactory(
          message:
              message.isEmpty || message == 'No error' ? fallback : message,
        ),
      );
    } on Object catch (error, stack) {
      return Failure(
        errorFactory(message: fallback).withSecondary(
          translateOdbcError(
            error,
            operation: 'collectDiagnostic',
            stackTrace: stack,
          ),
        ),
      );
    }
  }
}
