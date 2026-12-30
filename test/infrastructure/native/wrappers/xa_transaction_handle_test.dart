/// Unit tests for [XaTransactionHandle.runWithStart] and
/// [XaTransactionHandle.runWithStartOnePhase] — the
/// exception-safety contract.
///
/// Injected backends exercise real state transitions and diagnostics without
/// FFI. A handle subclass isolates orchestration-only scenarios.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:odbc_fast/domain/entities/xid.dart';
import 'package:odbc_fast/domain/errors/odbc_error.dart';
import 'package:odbc_fast/infrastructure/native/async_native_odbc_connection.dart';
import 'package:odbc_fast/infrastructure/native/bindings/odbc_native.dart';
import 'package:odbc_fast/infrastructure/native/errors/native_call_context.dart';
import 'package:odbc_fast/infrastructure/native/errors/native_execution_stage.dart';
import 'package:odbc_fast/infrastructure/native/errors/structured_error.dart';
import 'package:odbc_fast/infrastructure/native/native_odbc_connection.dart';
import 'package:odbc_fast/infrastructure/native/wrappers/xa_transaction_handle.dart';
import 'package:test/test.dart';

import '../bindings/test_odbc_bindings.dart';

class _XaNative extends OdbcNative {
  _XaNative() : super.withBindings(TestOdbcBindings());
  bool failDiagnostic = false;

  @override
  int xaRollbackActive(int xaId) => -1;

  @override
  int xaEnd(int xaId) => throw StateError('missing symbol');

  @override
  StructuredError? getStructuredErrorForConnection(int connectionId) {
    if (failDiagnostic) throw StateError('diagnostic unavailable');
    return StructuredError(
      sqlState: '40001'.codeUnits,
      nativeCode: connectionId,
      message: 'branch conflict',
    );
  }

  @override
  StructuredError? getStructuredError() => null;
}

class _DelayedXa extends AsyncNativeOdbcConnection {
  final contexts = <NativeCallContext>[];
  bool dispatched = true;
  Future<int> _timeout(int id) async {
    final context = NativeCallContext.current!;
    contexts.add(context);
    context.executionStage = dispatched
        ? NativeExecutionStage.started
        : NativeExecutionStage.notStarted;
    throw TimeoutException('no response');
  }

  @override
  Future<int> xaEnd(int xaId) => _timeout(xaId);
  @override
  Future<int> xaPrepare(int xaId) => _timeout(xaId);
  @override
  Future<int> xaCommitPrepared(int xaId) => _timeout(xaId);
  @override
  Future<int> xaRollbackActive(int xaId) => _timeout(xaId);
  @override
  Future<int> xaRollbackPrepared(int xaId) async => -1;
}

void main() {
  Xid mkXid(String label) => Xid(
        formatId: 0,
        gtrid: Uint8List.fromList(label.codeUnits),
        bqual: Uint8List.fromList('b'.codeUnits),
      );

  group('native XA diagnostics', () {
    late _XaNative native;
    setUp(() {
      native = _XaNative();
      addTearDown(native.dispose);
    });
    XaTransactionHandle branch([int? id]) => createNativeXaTransactionHandle(
          xaId: 3,
          xid: mkXid('native'),
          conn: NativeOdbcConnection.testing(native),
          connectionId: id,
        );

    test('should_use_connection_diagnostic_when_rollback_fails', () async {
      final xa = branch(71);
      expect(xa.lastError, isNull);
      expect(await xa.rollback(), isFalse);
      final error = xa.lastError!;
      expect(error.sqlState, '40001');
      expect(error.nativeCode, 71);
      expect(error.details.operation, 'xaRollbackActive');
      expect(error.details.transactionId, xa.xid.toString());
    });

    test('should_keep_phase_failure_when_diagnostic_lookup_throws', () async {
      native.failDiagnostic = true;
      final xa = branch(71);
      expect(await xa.rollback(), isFalse);
      final error = xa.lastError!;
      expect(error.details.operation, 'xaRollbackActive');
      expect(
        error.details.secondaryErrors.single.details.operation,
        'collectDiagnostic',
      );
      expect(
        error.details.secondaryErrors.single.details.cause,
        isA<StateError>(),
      );
    });

    test('should_keep_transaction_code_when_global_diagnostic_is_absent',
        () async {
      final xa = branch();
      expect(await xa.rollback(), isFalse);
      expect(xa.lastError?.details.code, OdbcErrorCode.transaction);
      expect(xa.lastError?.sqlState, isNull);
    });

    test('should_record_cause_when_native_phase_throws', () async {
      final xa = branch();
      await expectLater(xa.end(), throwsStateError);
      expect(xa.lastError?.details.cause, isA<StateError>());
      expect(xa.lastError?.details.stackTrace, isNotNull);
      expect(xa.outcomeUnknown, isTrue);
    });
  });

  group('late XA completion', () {
    late _DelayedXa conn;
    setUp(() => conn = _DelayedXa());
    XaTransactionHandle branch([XaState state = XaState.active]) =>
        createAsyncXaTransactionHandle(
          xaId: 7,
          xid: mkXid('delayed'),
          conn: conn,
          initialState: state,
        );

    test('should_keep_commit_uncertain_when_old_phase_replies_again', () async {
      final xa = branch();
      await expectLater(xa.end(), throwsA(isA<TimeoutException>()));
      final end = conn.contexts.single.onReconciled!;
      end(0);
      expect(xa.state, XaState.idle);
      await expectLater(xa.prepare(), throwsA(isA<TimeoutException>()));
      conn.contexts.last.onReconciled!(0);
      expect(xa.state, XaState.prepared);
      await expectLater(xa.commitPrepared(), throwsA(isA<TimeoutException>()));
      final commit = conn.contexts.last.onReconciled!;
      commit(null);
      commit(1);
      end(0);
      expect(xa.outcomeUnknown, isTrue);
      expect(xa.state, XaState.failedAfterPrepare);
      expect(xa.lastError?.details.outcomeUnknown, isTrue);
      await expectLater(xa.rollbackPrepared(), throwsA(isA<ValidationError>()));
      commit(0);
      expect(xa.state, XaState.committed);
      expect(xa.lastError?.details.outcomeUnknown, isFalse);
      end(0);
      expect(xa.state, XaState.committed);
    });

    test('should_keep_branch_active_when_timeout_precedes_dispatch', () async {
      conn.dispatched = false;
      final xa = branch();
      await expectLater(xa.rollback(), throwsA(isA<TimeoutException>()));
      expect(xa.state, XaState.active);
      expect(xa.outcomeUnknown, isFalse);
      conn.dispatched = true;
      await expectLater(xa.rollback(), throwsA(isA<TimeoutException>()));
      expect(xa.outcomeUnknown, isTrue);
      conn.contexts.last.onReconciled!(0);
      expect(xa.state, XaState.rolledBack);
      expect(xa.outcomeUnknown, isFalse);
    });

    test('should_identify_failed_phase_when_worker_returns_only_status',
        () async {
      final xa = branch(XaState.prepared);
      expect(await xa.rollbackPrepared(), isFalse);
      expect(xa.lastError?.details.operation, 'xaRollbackPrepared');
      expect(xa.lastError?.details.code, OdbcErrorCode.transaction);
    });
  });

  for (final onePhase in [false, true]) {
    for (final operation in [
      'xaEnd',
      'xaRollbackActive',
      'xaRollbackPrepared',
    ]) {
      test('preserves $operation cleanup diagnostics (onePhase=$onePhase)',
          () async {
        final backend = _DiagnosticXaBackend(operation);
        final xa = XaTransactionHandle.withBackend(
          xaId: 9,
          xid: mkXid('cleanup-diagnostic'),
          backend: backend,
          initialState: operation == 'xaRollbackPrepared'
              ? XaState.prepared
              : XaState.active,
        );
        final cause = StateError('action failed');
        final stack = StackTrace.fromString('original action stack');
        Future<void> action(XaTransactionHandle _) async =>
            Error.throwWithStackTrace(cause, stack);

        final result = onePhase
            ? XaTransactionHandle.runWithStartOnePhase(() => xa, action)
            : XaTransactionHandle.runWithStart(() => xa, action);
        await expectLater(
          result,
          throwsA(
            isA<OdbcError>()
                .having((e) => e.details.cause, 'original cause', same(cause))
                .having(
                  (e) => e.details.stackTrace.toString(),
                  'original stack',
                  stack.toString(),
                )
                .having(
                  (e) => e.details.secondaryErrors.single,
                  'cleanup diagnostic',
                  isA<QueryError>()
                      .having((e) => e.sqlState, 'SQLSTATE', 'HY000')
                      .having((e) => e.nativeCode, 'native code', 42)
                      .having(
                        (e) => e.details.operation,
                        'operation',
                        operation,
                      )
                      .having(
                        (e) => e.details.transactionId,
                        'transaction',
                        xa.xid.toString(),
                      ),
                ),
          ),
        );
      });
    }
  }

  group('XaTransactionHandle.runWithStart', () {
    test('commit failure does not roll back an uncertain branch', () async {
      final fake = _FakeXa(mkXid('uncertain'))..failOn = _FailOn.commitPrepared;
      await expectLater(
        XaTransactionHandle.runWithStart(() => fake, (xa) async => 1),
        throwsStateError,
      );
      expect(fake.rollbackCalls, 0);
      expect(fake.rollbackPreparedCalls, 0);
    });
    test('cleanup failure preserves the action cause', () async {
      final fake = _FakeXa(mkXid('secondary'))..failOn = _FailOn.rollback;
      final cause = StateError('action failed');
      await expectLater(
        XaTransactionHandle.runWithStart(
          () => fake,
          (xa) async => throw cause,
        ),
        throwsA(
          isA<OdbcError>()
              .having((e) => e.details.cause, 'cause', same(cause))
              .having(
                (e) => e.details.secondaryErrors.single,
                'secondary',
                isA<RollbackFailedError>(),
              ),
        ),
      );
    });
    test('happy path: end → prepare → commitPrepared, returns value', () async {
      final fake = _FakeXa(mkXid('happy'));

      final result = await XaTransactionHandle.runWithStart<int>(
        () => fake,
        (xa) async => 42,
      );

      expect(result, 42);
      expect(fake.endCalls, 1);
      expect(fake.prepareCalls, 1);
      expect(fake.commitPreparedCalls, 1);
      expect(fake.commitOnePhaseCalls, 0);
      expect(fake.rollbackCalls, 0);
      expect(fake.rollbackPreparedCalls, 0);
    });

    test('action throws while Active → end + rollback, rethrows', () async {
      final fake = _FakeXa(mkXid('throw-active'));
      final error = StateError('action failed');

      await expectLater(
        XaTransactionHandle.runWithStart<void>(
          () => fake,
          (xa) async => throw error,
        ),
        throwsA(same(error)),
      );

      expect(fake.endCalls, 1, reason: 'end emitted before rollback');
      expect(fake.rollbackCalls, 1, reason: 'Active branch -> xa_rollback');
      expect(fake.rollbackPreparedCalls, 0);
      expect(fake.commitPreparedCalls, 0);
    });

    test('action throws while Prepared → rollbackPrepared, rethrows', () async {
      // Simulate the user driving the branch all the way to Prepared
      // *inside* the action, then throwing. Cleanup should pick the
      // Phase-2 rollback path because state == Prepared.
      final fake = _FakeXa(mkXid('throw-prepared'));
      final error = StateError('after prepare');

      await expectLater(
        XaTransactionHandle.runWithStart<void>(() => fake, (xa) async {
          await xa.end();
          await xa.prepare();
          throw error;
        }),
        throwsA(same(error)),
      );

      // end was called twice (manually + cleanup is no-op once idle).
      expect(fake.endCalls, greaterThanOrEqualTo(1));
      expect(fake.prepareCalls, 1);
      expect(fake.rollbackPreparedCalls, 1);
      expect(fake.rollbackCalls, 0);
      expect(fake.commitPreparedCalls, 0);
    });

    test('startFn returns null → throws StateError with hint', () async {
      await expectLater(
        XaTransactionHandle.runWithStart<int>(
          () => null,
          (xa) async => 1,
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('xa_start returned null'),
          ),
        ),
      );
    });

    test(
      'end failure on happy path → throws StateError, no commit',
      () async {
        final fake = _FakeXa(mkXid('end-fail'))..failOn = _FailOn.end;

        await expectLater(
          XaTransactionHandle.runWithStart<int>(
            () => fake,
            (xa) async => 99,
          ),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('xa_end failed'),
            ),
          ),
        );

        expect(fake.commitPreparedCalls, 0);
      },
    );

    test('prepare failure on happy path → throws, no commit', () async {
      final fake = _FakeXa(mkXid('prep-fail'))..failOn = _FailOn.prepare;

      await expectLater(
        XaTransactionHandle.runWithStart<int>(
          () => fake,
          (xa) async => 99,
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('xa_prepare failed'),
          ),
        ),
      );

      expect(fake.commitPreparedCalls, 0);
    });

    test('commitPrepared failure → throws StateError with hint', () async {
      final fake = _FakeXa(mkXid('cp-fail'))..failOn = _FailOn.commitPrepared;

      await expectLater(
        XaTransactionHandle.runWithStart<int>(
          () => fake,
          (xa) async => 99,
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('xa_commit_prepared failed'),
          ),
        ),
      );
    });
  });

  group('XaTransactionHandle.runWithStartOnePhase', () {
    test('happy path: only commitOnePhase is called, returns value', () async {
      final fake = _FakeXa(mkXid('1rm-happy'));

      final result = await XaTransactionHandle.runWithStartOnePhase<int>(
        () => fake,
        (xa) async => 7,
      );

      expect(result, 7);
      expect(fake.commitOnePhaseCalls, 1);
      expect(fake.endCalls, 0, reason: '1RM skips end');
      expect(fake.prepareCalls, 0, reason: '1RM skips prepare');
      expect(fake.commitPreparedCalls, 0);
    });

    test('action throws → end + rollback, rethrows', () async {
      final fake = _FakeXa(mkXid('1rm-throw'));
      final error = ArgumentError('oops');

      await expectLater(
        XaTransactionHandle.runWithStartOnePhase<void>(
          () => fake,
          (xa) async => throw error,
        ),
        throwsA(same(error)),
      );

      expect(fake.endCalls, 1);
      expect(fake.rollbackCalls, 1);
      expect(fake.commitOnePhaseCalls, 0);
    });

    test('commitOnePhase failure → throws StateError with hint', () async {
      final fake = _FakeXa(mkXid('1rm-fail'))..failOn = _FailOn.commitOnePhase;

      await expectLater(
        XaTransactionHandle.runWithStartOnePhase<int>(
          () => fake,
          (xa) async => 1,
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('xa_commit_one_phase'),
          ),
        ),
      );
    });

    test('startFn returns null → throws StateError', () async {
      await expectLater(
        XaTransactionHandle.runWithStartOnePhase<int>(
          () => null,
          (xa) async => 1,
        ),
        throwsA(isA<StateError>()),
      );
    });
  });

  group('XaTransactionHandle state transitions', () {
    late _RecordingXaBackend backend;
    late XaTransactionHandle handle;

    setUp(() {
      backend = _RecordingXaBackend();
      handle = XaTransactionHandle.withBackend(
        xaId: 9,
        xid: mkXid('direct'),
        backend: backend,
      );
    });

    test('stores native id, xid and initial state', () {
      expect(handle.xaId, 9);
      expect(handle.xid.formatId, 0);
      expect(handle.state, XaState.active);
    });

    test('successful operations update state and delegate branch id', () async {
      expect(await handle.end(), isTrue);
      expect(handle.state, XaState.idle);

      expect(await handle.prepare(), isTrue);
      expect(handle.state, XaState.prepared);

      expect(await handle.commitPrepared(), isTrue);
      expect(handle.state, XaState.committed);

      handle = XaTransactionHandle.withBackend(
        xaId: 10,
        xid: mkXid('rollback-prepared'),
        backend: backend,
      );
      expect(await handle.rollbackPrepared(), isTrue);
      expect(handle.state, XaState.rolledBack);

      handle = XaTransactionHandle.withBackend(
        xaId: 11,
        xid: mkXid('one-phase'),
        backend: backend,
      );
      expect(await handle.commitOnePhase(), isTrue);
      expect(handle.state, XaState.committed);

      handle = XaTransactionHandle.withBackend(
        xaId: 12,
        xid: mkXid('rollback'),
        backend: backend,
      );
      expect(await handle.rollback(), isTrue);
      expect(handle.state, XaState.rolledBack);

      expect(backend.calls, [
        'end:9',
        'prepare:9',
        'commitPrepared:9',
        'rollbackPrepared:10',
        'commitOnePhase:11',
        'rollbackActive:12',
      ]);
    });

    test('failed operations mark branch as failed', () async {
      backend.result = 1;

      expect(await handle.end(), isFalse);
      expect(handle.state, XaState.failed);

      handle = XaTransactionHandle.withBackend(
        xaId: 10,
        xid: mkXid('prepare-fail'),
        backend: backend,
      );
      expect(await handle.prepare(), isFalse);
      expect(handle.state, XaState.failed);

      handle = XaTransactionHandle.withBackend(
        xaId: 11,
        xid: mkXid('commit-fail'),
        backend: backend,
      );
      expect(await handle.commitPrepared(), isFalse);
      // commitPrepared failure → failedAfterPrepare (branch still Prepared
      // at the RM; cleanup must use rollbackPrepared, not rollback).
      expect(handle.state, XaState.failedAfterPrepare);

      handle = XaTransactionHandle.withBackend(
        xaId: 12,
        xid: mkXid('rollback-prepared-fail'),
        backend: backend,
      );
      expect(await handle.rollbackPrepared(), isFalse);
      expect(handle.state, XaState.failedAfterPrepare);

      handle = XaTransactionHandle.withBackend(
        xaId: 13,
        xid: mkXid('one-phase-fail'),
        backend: backend,
      );
      expect(await handle.commitOnePhase(), isFalse);
      expect(handle.state, XaState.failed);

      handle = XaTransactionHandle.withBackend(
        xaId: 14,
        xid: mkXid('rollback-fail'),
        backend: backend,
      );
      expect(await handle.rollback(), isFalse);
      expect(handle.state, XaState.failed);
    });
  });
}

/// Identifies which step the fake should fail at, for the
/// "step X reports false" tests.
enum _FailOn { none, end, prepare, commitPrepared, commitOnePhase, rollback }

/// Test double for [XaTransactionHandle] that doesn't touch FFI.
///
/// The injected backend is never reached because every state-mutating
/// method below is overridden.
class _FakeXa extends XaTransactionHandle {
  _FakeXa(Xid xid)
      : super.withBackend(
          xaId: 1,
          xid: xid,
          backend: _RecordingXaBackend(),
        );

  _FailOn failOn = _FailOn.none;

  int endCalls = 0;
  int prepareCalls = 0;
  int commitPreparedCalls = 0;
  int rollbackPreparedCalls = 0;
  int commitOnePhaseCalls = 0;
  int rollbackCalls = 0;

  XaState _fakeState = XaState.active;

  @override
  XaState get state => _fakeState;

  @override
  Future<bool> end() async {
    endCalls++;
    if (failOn == _FailOn.end) {
      _fakeState = XaState.failed;
      return false;
    }
    _fakeState = XaState.idle;
    return true;
  }

  @override
  Future<bool> prepare() async {
    prepareCalls++;
    if (failOn == _FailOn.prepare) {
      _fakeState = XaState.failed;
      return false;
    }
    _fakeState = XaState.prepared;
    return true;
  }

  @override
  Future<bool> commitPrepared() async {
    commitPreparedCalls++;
    if (failOn == _FailOn.commitPrepared) {
      _fakeState = XaState.failed;
      return false;
    }
    _fakeState = XaState.committed;
    return true;
  }

  @override
  Future<bool> rollbackPrepared() async {
    rollbackPreparedCalls++;
    _fakeState = XaState.rolledBack;
    return true;
  }

  @override
  Future<bool> commitOnePhase() async {
    commitOnePhaseCalls++;
    if (failOn == _FailOn.commitOnePhase) {
      _fakeState = XaState.failed;
      return false;
    }
    _fakeState = XaState.committed;
    return true;
  }

  @override
  Future<bool> rollback() async {
    rollbackCalls++;
    if (failOn == _FailOn.rollback) {
      _fakeState = XaState.failed;
      return false;
    }
    _fakeState = XaState.rolledBack;
    return true;
  }
}

class _RecordingXaBackend implements XaTransactionBackend {
  int result = 0;
  final List<String> calls = [];

  @override
  Future<int> xaEnd(int xaId) async {
    calls.add('end:$xaId');
    return result;
  }

  @override
  Future<int> xaPrepare(int xaId) async {
    calls.add('prepare:$xaId');
    return result;
  }

  @override
  Future<int> xaCommitPrepared(int xaId) async {
    calls.add('commitPrepared:$xaId');
    return result;
  }

  @override
  Future<int> xaRollbackPrepared(int xaId) async {
    calls.add('rollbackPrepared:$xaId');
    return result;
  }

  @override
  Future<int> xaCommitOnePhase(int xaId) async {
    calls.add('commitOnePhase:$xaId');
    return result;
  }

  @override
  Future<int> xaRollbackActive(int xaId) async {
    calls.add('rollbackActive:$xaId');
    return result;
  }
}

class _DiagnosticXaBackend extends _RecordingXaBackend
    implements XaDiagnosticBackend {
  _DiagnosticXaBackend(this.failureOperation);

  final String failureOperation;

  @override
  OdbcError? lastError;

  @override
  void clearDiagnostic() => lastError = null;

  int _result(String operation) {
    clearDiagnostic();
    if (operation != failureOperation) return 0;
    lastError = const QueryError(
      message: 'Driver cleanup failed',
      sqlState: 'HY000',
      nativeCode: 42,
    );
    return 1;
  }

  @override
  Future<int> xaEnd(int xaId) async => _result('xaEnd');

  @override
  Future<int> xaRollbackActive(int xaId) async => _result('xaRollbackActive');

  @override
  Future<int> xaRollbackPrepared(int xaId) async =>
      _result('xaRollbackPrepared');
}
