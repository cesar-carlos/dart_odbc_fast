"""Regression checks for empty filters and silently skipped live tests."""

import unittest

from run_multidb_ci import validate

CONNECTED = "[OK] Connection successful with SqlServer (detected from connection string)"
PASSED = "test result: ok. 3 passed; 0 failed; 0 ignored;"
LIVE = "\n".join([
    CONNECTED,
    "multi_db_connect_disconnect passed with SqlServer",
    "multi_db_select_one passed with SqlServer",
    "multi_db_create_drop_table passed with SqlServer",
    PASSED,
])


class MultiDbEvidence(unittest.TestCase):
    def test_rejects_empty_selection(self):
        with self.assertRaises(ValueError):
            validate("SqlServer", LIVE.replace("3 passed", "0 passed"), 0)

    def test_requires_connection_and_all_live_cases(self):
        validate("SqlServer", LIVE, 0)
        for output in (PASSED, LIVE.replace(CONNECTED, ""), LIVE.replace("select_one", "skipped")):
            with self.assertRaises(ValueError):
                validate("SqlServer", output, 0)

    def test_rejects_wrong_database(self):
        with self.assertRaises(ValueError):
            validate("PostgreSQL", LIVE, 0)

    def test_requires_verified_bcp_rows(self):
        result = f"{CONNECTED}\nBCP fallback: 1000 rows in 2s\n{PASSED.replace('3 passed', '1 passed')}"
        validate("BCP", result, 1000)
        with self.assertRaises(ValueError):
            validate("BCP", result, 2000)


if __name__ == "__main__":
    unittest.main()
