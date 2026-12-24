import 'package:test/test.dart';

import '../helpers/live_query_fixture.dart';

void main() {
  final db = LiveQueryFixture.sqlite();
  db.register('SQLite Unicode control', () {
    test('should_preserve_unicode_when_driver_is_sqlite', () async {
      const sql = "SELECT '\u00d1and\u00fa \u00e1\u00e9'";
      const value = '\u00d1and\u00fa \u00e1\u00e9';
      expect((await db.query(sql, [])).single, value);
      await db.prepared(sql, (execute) async {
        expect((await execute([])).single, value);
      });
    });
  });
}
