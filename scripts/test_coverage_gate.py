"""Regression checks for coverage aggregation and evidence requirements."""

import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import coverage_gate as gate


class CoverageTests(unittest.TestCase):
    def test_rejects_zero_and_early_returning_suites(self):
        with self.assertRaises(ValueError):
            gate.check_native("streams", "test result: ok. 0 passed; 0 failed;")
        with self.assertRaises(ValueError):
            gate.check_native("streams", "test result: ok. 5 passed; 0 failed;\n"
                              "test result: ok. 0 passed; 0 failed;")
        for skip in ("Skipping: no DSN", "[SKIP] connection"):
            with self.assertRaises(ValueError):
                gate.check_native("streams", f"{skip}\ntest result: ok. 4 passed; 0 failed;")
        for name in ("postgres", "mysql", "oracle", "cursor", "mysql_basic",
                     "pg_basic", "oracle_basic", "sqlite_basic"):
            with self.subTest(suite=name), self.assertRaises(ValueError):
                count = gate.MIN_NATIVE[name]
                gate.check_native(name, f"test result: ok. {count} passed; 0 failed;")

    def test_dart_requires_visible_completed_live_tests(self):
        done = json.dumps({"type": "done", "success": True})
        for flags in ({"hidden": True}, {"skipped": True}, {"result": "failure"}):
            event = {"type": "testDone", "result": "success", **flags}
            with self.assertRaises(ValueError):
                gate.check_dart("sqlite", json.dumps(event) + "\n" + done)
        event = json.dumps({"type": "testDone", "result": "success"})
        with self.assertRaises(ValueError):
            gate.check_dart("sqlite", event)
        gate.check_dart("sqlite", event + "\n" + done)

    def test_rejects_new_inline_exclusions(self):
        for exclusion in ("// coverage:ignore-line", "#[tarpaulin::skip]"):
            with self.assertRaises(ValueError):
                list(gate.added_ranges(f"+++ b/lib/a.dart\n@@ -1 +1 @@\n+{exclusion}"))

    def test_native_merge_preserves_misses_and_never_counts_test_sources(self):
        with tempfile.TemporaryDirectory() as root, patch.object(gate, "ROOT", Path(root)):
            work = Path(root)
            name = gate.RUST + "engine.rs"
            (work / name).parent.mkdir(parents=True)
            (work / name).write_text("a\nb\nc\n")
            for suite in gate.MIN_NATIVE:
                report = work / "rust" / suite / "lcov.info"
                report.parent.mkdir(parents=True)
                report.write_text(
                    f"SF:{name}\nDA:1,1\nDA:2,0\nDA:3,0\nend_of_record\n"
                    "SF:native/odbc_engine/tests/t.rs\nDA:1,1\nend_of_record\n"
                )
            ffi = work / "ffi.info"
            ffi.write_text(f"SF:{name}\nDA:2,2\nDA:2,0\nend_of_record\n")
            self.assertEqual(gate.merge_native(work), {
                (name, 1): True, (name, 2): True, (name, 3): False
            })
            ffi.write_text("")
            with self.assertRaises(ValueError):
                gate.merge_native(work)

    def test_strict_project_target_and_independent_patch_floor(self):
        lines = {("lib/a.dart", n): n <= 90 for n in range(1, 101)}
        self.assertFalse(gate.meets_target("Dart", lines, set()))
        lines["lib/a.dart", 91] = True
        self.assertTrue(gate.meets_target("Dart", lines, set()))
        patch_lines = set(gate.added_ranges("+++ b/lib/a.dart\n@@ -1 +73,20 @@"))
        self.assertTrue(gate.meets_target("Dart", lines, patch_lines))
        patch_lines.update(gate.added_ranges("+++ b/lib/a.dart\n@@ -1,0 +93 @@"))
        self.assertFalse(gate.meets_target("Dart", lines, patch_lines))
        self.assertFalse(list(gate.added_ranges("+++ b/lib/a.dart\n@@ -1 +8,0 @@")))


if __name__ == "__main__":
    unittest.main()
