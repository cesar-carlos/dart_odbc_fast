import unittest

from check_error_contracts import violations


class ErrorContracts(unittest.TestCase):
    def test_rejects_silent_catches(self):
        for text in ("on Object catch (_) {\n // ignored\n return null; }",
                     "catch (e) {}", "on Exception { return false; }"):
            self.assertTrue(list(violations(text, ".dart")))

    def test_rejects_ignored_cleanup(self):
        for text in ("let _ = pooled.get_connection_mut()\n.set_autocommit(true);",
                     "connection.rollback().ok();"):
            self.assertTrue(list(violations(text, ".rs")))

    def test_rejects_text_classification(self):
        self.assertTrue(list(violations('msg.contains("Timeout")', ".rs")))
        self.assertTrue(list(violations("message.toLowerCase().contains('timed out')", ".dart")))

    def test_rejects_dropped_diagnostics(self):
        self.assertTrue(list(violations('msg.contains("cancelled")', ".rs")))
        self.assertTrue(list(violations("on FormatException { return null; }", ".dart")))

    def test_accepts_propagation_and_codes(self):
        self.assertFalse(list(violations("on Object { rethrow; }", ".dart")))
        self.assertFalse(list(violations("conn.rollback()?; // let _ = db.rollback();", ".rs")))
        self.assertFalse(list(violations("sqlState == 'HYT00'", ".dart")))


if __name__ == "__main__":
    unittest.main()
