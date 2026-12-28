import 'package:odbc_fast/domain/errors/odbc_error.dart';
import 'package:odbc_fast/infrastructure/native/native_odbc_connection.dart';
import 'package:odbc_fast/infrastructure/native/odbc_backend.dart';
import 'package:odbc_fast/infrastructure/repositories/repository_state.dart';
import 'package:odbc_fast/infrastructure/repositories/runners/odbc_ffi_dispatch.dart';
import 'package:odbc_fast/infrastructure/repositories/runners/odbc_query_prepared_runner.dart';
import 'package:odbc_fast/infrastructure/repositories/runners/odbc_result_parser.dart';
import 'package:test/test.dart';

class _Disconnected extends NativeOdbcConnection {
  _Disconnected(this.state, this.throwsOnClose);
  final OdbcRepositoryState state;
  final bool throwsOnClose;

  @override
  int prepare(int connectionId, String sql, {int timeoutMs = 0}) {
    state.connectionIds.clear();
    return 9;
  }

  @override
  bool closeStatement(int stmtId) {
    if (throwsOnClose) {
      throw const QueryError(message: 'release', sqlState: 'HY000');
    }
    return false;
  }
}

void main() {
  for (final throwsOnClose in [true, false]) {
    test(
        'should_keep_prepare_race_and_close_failure_when_throws_$throwsOnClose',
        () async {
      final state = OdbcRepositoryState()..connectionIds['a'] = 1;
      final runner = OdbcQueryPreparedRunner(
        ffi: OdbcFfiDispatch(SyncBackend(_Disconnected(state, throwsOnClose))),
        state: state,
        parser: const OdbcResultParser(),
      );
      final failure = (await runner.prepare('a', 'SELECT 1')).exceptionOrNull()!
          as ValidationError;
      final cleanup = failure.details.secondaryErrors.single;
      expect(cleanup.code, OdbcErrorCode.cleanup);
      expect(cleanup.details.operation, 'closeStatement');
      if (throwsOnClose) {
        expect(cleanup.sqlState, 'HY000');
      }
    });
  }
}
