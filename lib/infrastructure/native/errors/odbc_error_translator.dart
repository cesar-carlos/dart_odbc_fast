import 'package:odbc_fast/domain/errors/odbc_error.dart';
import 'package:odbc_fast/domain/errors/odbc_error_boundary.dart';
import 'package:odbc_fast/infrastructure/native/errors/async_error.dart';
import 'package:odbc_fast/infrastructure/native/errors/native_call_context.dart';

/// Single conversion point for thrown errors crossing the native boundary.
OdbcError translateOdbcError(
  Object error, {
  required String operation,
  StackTrace? stackTrace,
}) =>
    normalizeOdbcError(
      NativeCallContext.takeFailure() ??
          (error is AsyncError ? error.toOdbcError() : error),
      operation: operation,
      stackTrace: stackTrace,
    );

/// Keep the existing QueryError contract for metadata consumers while
/// distinguishing malformed payloads from driver failures.
QueryError metadataProtocolError(
  String operation,
  String message, {
  FormatException? cause,
  StackTrace? stackTrace,
}) =>
    QueryError(
      message: message,
      details: OdbcErrorDetails(
        operation: operation,
        code: OdbcErrorCode.protocol,
        cause: cause ?? FormatException(message),
        stackTrace: stackTrace ?? StackTrace.current,
      ),
    );
