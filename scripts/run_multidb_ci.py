"""Run named Cargo integration targets and verify live database evidence."""

import argparse
import os
from pathlib import Path
import re
import subprocess
import sys

NATIVE = Path(__file__).resolve().parents[1] / "native"
ENGINES = ("SQLite", "PostgreSQL", "MySQL", "Oracle", "SqlServer", "BCP")
CASES = ("connect_disconnect", "select_one", "create_drop_table")


def command(engine):
    base = ["cargo", "test", "--locked", "-p", "odbc_engine", "--features"]
    if engine == "BCP":
        return base + [
            "test-helpers,sqlserver-bcp", "--test", "e2e_bcp_fallback_test",
            "test_e2e_bcp_fallback_inserts_rows", "--", "--exact", "--nocapture",
        ]
    return base + [
        "test-helpers", "--test", "e2e_multi_db_basic_test",
        "test_multi_db_", "--", "--test-threads=1", "--nocapture",
    ]


def validate(engine, output, rows):
    # With no DSN the fixtures may return early and libtest still says "ok".
    bcp = engine == "BCP"
    db = "SqlServer" if bcp else engine
    count = 1 if bcp else len(CASES)
    if not re.search(rf"test result: ok\. {count} passed; 0 failed; 0 ignored;", output):
        raise ValueError(f"Expected {count} successful tests for {engine}")
    if f"[OK] Connection successful with {db} (" not in output:
        raise ValueError(f"Missing live connection for {db}")
    if bcp:
        if rows <= 0 or f"BCP fallback: {rows} rows in " not in output:
            raise ValueError("Missing verified BCP row count")
    else:
        for case in CASES:
            if f"multi_db_{case} passed with {db}" not in output:
                raise ValueError(f"Missing {case} evidence for {db}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("engine", choices=ENGINES)
    engine = parser.parse_args().engine
    if os.environ.get("ENABLE_E2E_TESTS") != "1":
        parser.error("Explicit ENABLE_E2E_TESTS=1 required")
    if not os.environ.get("ODBC_TEST_DSN") and not os.environ.get("ODBC_TEST_DB"):
        parser.error("Missing test database configuration")
    rows = int(os.environ["BCP_E2E_ROWS"]) if engine == "BCP" else 0
    result = subprocess.run(command(engine), cwd=NATIVE, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, encoding="utf-8", errors="replace")
    print(result.stdout, end="")
    if result.returncode:
        return result.returncode
    try:
        validate(engine, result.stdout, rows)
    except ValueError as error:
        print(f"::error::{error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
