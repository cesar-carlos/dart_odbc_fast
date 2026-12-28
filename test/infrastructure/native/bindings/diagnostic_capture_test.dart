import 'dart:ffi';
import 'dart:typed_data';

import 'package:odbc_fast/domain/errors/odbc_error.dart';
import 'package:odbc_fast/infrastructure/native/bindings/odbc_native.dart';
import 'package:odbc_fast/infrastructure/native/errors/bulk_diagnostic.dart';
import 'package:odbc_fast/infrastructure/native/errors/native_call_context.dart';
import 'package:odbc_fast/infrastructure/native/native_odbc_connection.dart';
import 'package:test/test.dart';

import 'test_odbc_bindings.dart';

class _RecoveryNative extends OdbcNative {
  _RecoveryNative() : super.withBindings(TestOdbcBindings());
  @override
  int xaRecoverCount(int connectionId) => 2;
  @override
  ({int formatId, Uint8List gtrid, Uint8List bqual})? xaRecoverGet(int index) =>
      index == 0
          ? (formatId: 1, gtrid: Uint8List.fromList([1]), bqual: Uint8List(0))
          : null;
}

void main() {
  test('should_fail_recovery_when_a_counted_xid_cannot_be_read', () {
    final native = _RecoveryNative();
    addTearDown(native.dispose);
    final connection = NativeOdbcConnection.testing(native);
    NativeCallContext.capture(() {
      expect(connection.xaRecover(7), isNull);
      final error = NativeCallContext.takeFailure()!;
      expect(error.details.operation, 'xaRecover');
      expect(error.details.connectionId, '7');
      expect(error.message, contains('1'));
    });
  });

  test('should_reject_truncated_bulk_reports_without_claiming_a_rollback', () {
    final bytes = Uint8List(21)
      ..[0] = 1
      ..[17] = 9;
    final error = decodeBulkDiagnostic(bytes, bytes.length, 1, 2);
    expect(error, isA<MalformedPayloadError>());
    expect(error.details.outcomeUnknown, isTrue);
    expect(error.details.cause, isA<FormatException>());
  });
  test('should_preserve_codes_for_concurrent_failed_chunks', () {
    final data = ByteData(38)
      ..setUint32(0, 2, Endian.little)
      ..setUint32(21, 1, Endian.little);
    final bytes = data.buffer.asUint8List()
      ..setAll(8, '23505'.codeUnits)
      ..setAll(25, '23000'.codeUnits);
    data
      ..setInt32(13, -10, Endian.little)
      ..setInt32(30, 2627, Endian.little);
    final error = decodeBulkDiagnostic(bytes, bytes.length, 0, 2)
        as BulkPartialFailureError;
    expect(error.sqlState, '23505');
    expect(error.nativeCode, -10);
    expect(error.details.secondaryErrors.single.sqlState, '23000');
    expect(error.details.secondaryErrors.single.nativeCode, 2627);
  });

  test('should_keep_protocol_cause_when_version_is_not_utf8', () {
    final native = OdbcNative.withBindings(InvalidVersionBindings());
    addTearDown(native.dispose);
    NativeCallContext.capture(() {
      expect(native.getVersion(), isNull);
      final error = NativeCallContext.takeFailure();
      expect(error, isA<MalformedPayloadError>());
      expect(error!.details.cause, isA<FormatException>());
      expect(error.details.stackTrace, isNotNull);
    });
  });
  test('should_keep_protocol_cause_when_pool_returns_a_json_array', () {
    final native = OdbcNative.withBindings(
      TestOdbcBindings(
        overrides: TestOdbcBindingsOverrides(
          poolGetStateJson: (id, buffer, len, written) {
            buffer.asTypedList(2).setAll(0, '[]'.codeUnits);
            written.value = 2;
            return 0;
          },
        ),
      ),
    );
    addTearDown(native.dispose);
    NativeCallContext.capture(() {
      expect(native.poolGetStateJson(1), isNull);
      final error = NativeCallContext.takeFailure();
      expect(error, isA<MalformedPayloadError>());
      expect(error!.details.cause, isA<FormatException>());
      expect(error.details.operation, 'poolGetStateDetailed');
    });
  });
}
