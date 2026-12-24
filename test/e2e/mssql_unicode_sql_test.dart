import 'package:odbc_fast/infrastructure/native/protocol/param_value.dart';
import 'package:test/test.dart';

import '../helpers/live_query_fixture.dart';

const _value = '\u00d1and\u00fa \u00e1\u00e9';
const _literal =
    "SELECT N'$_value' AS s, LEN(N'$_value') AS len, UNICODE(N'\u00d1') AS u";
const _control = 'SELECT v, LEN(v), UNICODE(v) FROM '
    '(SELECT CAST(? AS NVARCHAR(MAX)) AS v) AS t';
const _expected = <Object>[_value, 8, 209];

void main() {
  final db = LiveQueryFixture.sqlServer();
  db.register('SQL Server Unicode SQL', () {
    test('should_preserve_unicode_when_sql_contains_a_literal', () async {
      expect(
        await db.query(_control, [const ParamValueString(_value)]),
        _expected,
      );
      expect(await db.query(_literal, []), _expected);
      expect(await db.query(_literal, []), _expected);
    });

    test('should_preserve_unicode_when_statement_is_prepared', () async {
      await db.prepared(_literal, (execute) async {
        expect(await execute([]), _expected);
        expect(await execute([]), _expected);
      });
      await db.prepared(_control, (execute) async {
        expect(await execute([const ParamValueString(_value)]), _expected);
      });
    });

    test('should_preserve_text_when_literals_contain_surrogate_pairs',
        () async {
      const sql = "SELECT N'ASCII', N'a\u00e7\u00e3o', N'\u{1f642}'";
      const expected = ['ASCII', 'a\u00e7\u00e3o', '\u{1f642}'];
      expect(await db.query(sql, []), expected);
      await db.prepared(sql, (execute) async {
        expect(await execute([]), expected);
      });
    });
  });
}
