import 'dart:typed_data';

import 'package:odbc_fast/domain/errors/odbc_error.dart';
import 'package:odbc_fast/infrastructure/native/errors/structured_error.dart';

/// Decode the caller-owned v2 diagnostic before freeing its buffer.
/// Successful chunks may have committed even when another chunk failed.
OdbcError decodeBulkDiagnostic(
  Uint8List buffer,
  int length,
  int rows,
  int parallelism,
) {
  const operation = 'bulkInsertParallel';
  try {
    if (length < 21 || length > buffer.length) {
      throw const FormatException('Invalid diagnostic length');
    }
    final data = ByteData.sublistView(buffer, 0, length);
    final count = data.getUint32(0, Endian.little);
    if (count == 0 || count > parallelism) {
      throw const FormatException('Invalid failed chunk count');
    }
    final errors = <QueryError>[];
    var offset = 4;
    var previous = -1;
    while (offset < length) {
      if (length - offset < 17 || errors.length >= count) {
        throw const FormatException('Invalid chunk header');
      }
      final index = data.getUint32(offset, Endian.little);
      if (index <= previous || index >= parallelism) {
        throw const FormatException('Invalid chunk index');
      }
      previous = index;
      offset += 4;
      final end = offset + 13 + data.getUint32(offset + 9, Endian.little);
      if (end > length) {
        throw const FormatException('Incomplete chunk diagnostic');
      }
      final record = StructuredError.deserialize(
        Uint8List.sublistView(buffer, offset, end),
      )!;
      final hasState = record.sqlState.any((byte) => byte != 0);
      errors.add(
        QueryError(
          message: 'chunk[$index]: ${record.message}',
          sqlState: hasState ? record.sqlStateString : null,
          nativeCode:
              hasState || record.nativeCode != 0 ? record.nativeCode : null,
          details: const OdbcErrorDetails(operation: operation),
        ),
      );
      offset = end;
    }
    final first = errors.first;
    return BulkPartialFailureError(
      rowsInsertedBeforeFailure: rows,
      failedChunks: count,
      detail: [
        for (final error in errors) error.message,
        if (count > errors.length)
          '${count - errors.length} additional chunk diagnostics omitted',
      ].join('; '),
      sqlState: first.sqlState,
      nativeCode: first.nativeCode,
      details: OdbcErrorDetails(
        operation: operation,
        outcomeUnknown: true,
        secondaryErrors: List.unmodifiable(errors.skip(1)),
      ),
    );
  } on FormatException catch (error, stack) {
    return MalformedPayloadError(
      message: 'Invalid parallel insert diagnostic',
      details: OdbcErrorDetails(
        operation: operation,
        outcomeUnknown: true,
        cause: error,
        stackTrace: stack,
      ),
    );
  }
}
