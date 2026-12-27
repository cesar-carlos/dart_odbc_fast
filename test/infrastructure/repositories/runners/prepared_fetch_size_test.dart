import 'package:odbc_fast/infrastructure/repositories/runners/odbc_admin_runner.dart';
import 'package:odbc_fast/infrastructure/repositories/runners/odbc_query_prepared_runner.dart';
import 'package:test/test.dart';

void main() {
  const column = '{"name":"id","sqlType":-9,"size":40,'
      '"precision":null,"scale":null,"nullable":false}';
  test('should_preserve_signed_types_positions_and_unknown_attributes', () {
    final rows =
        OdbcAdminRunner.decodeDescription('[$column,$column]').getOrThrow();
    expect(rows.map((c) => c.ordinal), [1, 2]);
    expect(rows.last.name, 'id');
    expect(rows.last.sqlType, -9);
    expect(rows.last.nativeType, isNull);
    expect(rows.last.size, 40);
    expect(rows.last.nullable, isFalse);
    expect(rows.last.precision, isNull);
    expect(rows.clear, throwsUnsupportedError);
    for (final bad in [
      '[]',
      '[$column,{}]',
      '[["id",4]]',
      '[',
      'null',
      '[$column]'.replaceFirst('-9', '32768'),
      '[$column]'.replaceFirst('false', '1'),
      '[$column]'.replaceFirst('id', ''),
    ]) {
      expect(OdbcAdminRunner.decodeDescription(bad).isError(), isTrue);
    }
  });
  test('should_accept_wide_metadata_and_reject_invalid_odbc_lengths', () {
    final label = 'x' * 257;
    final wide = List.filled(1025, column.replaceFirst('id', label)).join(',');
    final rows = OdbcAdminRunner.decodeDescription('[$wide]').getOrThrow();
    expect(rows.last.name, label);
    expect(rows.last.ordinal, 1025);
    final invalid = column.replaceFirst('id', 'x' * 32767);
    expect(OdbcAdminRunner.decodeDescription('[$invalid]').isError(), isTrue);
  });
  group('resolvePreparedFetchSize', () {
    test('should_keep_explicit_statement_fetch_size', () {
      expect(
        resolvePreparedFetchSize(
          statementFetchSize: 1000,
          blockFetchBatchSize: 64,
        ),
        1000,
      );
    });

    test('should_inherit_connection_batch_when_statement_fetch_is_null', () {
      expect(
        resolvePreparedFetchSize(
          statementFetchSize: null,
          blockFetchBatchSize: 64,
        ),
        64,
      );
    });

    test('should_default_to_1000_when_both_are_unset', () {
      expect(
        resolvePreparedFetchSize(
          statementFetchSize: null,
          blockFetchBatchSize: null,
        ),
        1000,
      );
    });
  });
}
