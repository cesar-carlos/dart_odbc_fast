"""Exercise the offline coverage runner with real, short-lived child processes."""

import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

import coverage_dart as runner


class OfflineCoverageTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.work = Path(directory.name)
        self.calls = []

    def command(self, code, jobs, paths, root, repeat):
        self.calls.append(jobs)
        script = f"""
from pathlib import Path
import json, time
root = Path({str(root)!r})
def event(kind, **fields):
    with (root / 'events.json').open('a') as out:
        print(json.dumps(dict(type=kind, **fields)), file=out)
event('suite', suite=dict(id=2, path='test/example_test.dart'))
event('testStart', test=dict(id=3, suiteID=2, name='loading test/example_test.dart'))
if {jobs} > 1 or {repeat}:
    (root / 'raw' / 'partial.json').touch()
    (root / 'profiles' / 'partial.profraw').touch()
    {code}
event('testDone', testID=3, result='success')
event('done', success=True)
(root / 'raw' / 'test').mkdir()
(root / 'raw' / 'test' / 'example_test.dart.vm.json').touch()
(root / 'profiles' / 'final.profraw').touch()
"""
        return [sys.executable, "-c", script]

    def run_group(self, code, repeat=False):
        with patch.object(runner, "command", lambda *args: self.command(code, *args, repeat=repeat)):
            return runner.run_group(self.work, "native", ["test/example_test.dart"],
                                    idle=1, poll=0.1)

    def test_idle_attempt_is_discarded_before_one_serial_retry(self):
        result = self.run_group("time.sleep(30)")
        self.assertEqual([4, 1], self.calls)
        self.assertEqual(1, sum(json.loads(line)["type"] == "testDone"
                                for line in result.splitlines()))
        self.assertFalse(list(self.work.rglob("partial.*")))
        self.assertEqual(1, len(list(self.work.rglob("*.profraw"))))
        self.assertEqual(1, len(list(self.work.rglob("*.vm.json"))))

    def test_failed_test_followed_by_a_hang_is_not_retried(self):
        with self.assertRaises(RuntimeError):
            self.run_group("event('error', testID=3); time.sleep(30)")
        self.assertEqual([4], self.calls)

    def test_local_vm_handshake_failure_retries_even_when_runner_never_exits(self):
        code = """event('error', testID=3, isFailure=False, error='Failed to load "test/example_test.dart": Connection closed before full header was received, uri = http://127.0.0.1:1234/key=/ws')
    event('testDone', testID=3, result='error')
    event('done', success=False)
    time.sleep(30)"""
        self.run_group(code)
        self.assertEqual([4, 1], self.calls)
        self.assertFalse(list(self.work.rglob("partial.*")))

    def test_a_vm_error_cannot_hide_an_assertion_or_an_unrelated_load_error(self):
        error = {"type": "error", "testID": 3, "isFailure": False,
                 "error": 'Failed to load "test/a.dart": Connection closed before full header '
                          'was received, uri = http://127.0.0.1:1234/token=/ws'}
        start = {"type": "testStart", "test": {"id": 3, "name": "loading test/a.dart"}}
        self.assertTrue(runner.vm_disconnect_only([start, error]))
        for extra in [dict(error, isFailure=True), dict(error, testID=4),
                      dict(error, error=error["error"].replace("127.0.0.1", "example.org")),
                      {"type": "testDone", "testID": 4, "result": "failure"}]:
            self.assertFalse(runner.vm_disconnect_only([start, error, extra]))
        self.assertFalse(runner.vm_disconnect_only([error]))

    def test_crash_or_missing_completion_cannot_pass(self):
        for code in ["raise SystemExit(1)", "raise SystemExit(0)",
                     "event('testDone', result='failure'); raise SystemExit(0)"]:
            self.calls.clear()
            with self.assertRaises(RuntimeError):
                self.run_group(code)
            self.assertEqual([4], self.calls)

    def test_a_second_stall_is_fatal(self):
        with self.assertRaisesRegex(RuntimeError, "stalled"):
            self.run_group("time.sleep(30)", repeat=True)
        self.assertEqual([4, 1], self.calls)
        self.assertFalse(list(self.work.rglob("*.profraw")))

    def test_success_without_coverage_for_a_suite_is_rejected(self):
        with self.assertRaisesRegex(RuntimeError, "incomplete"):
            self.run_group("event('suite', suite=dict(id=4, path='test/missing_test.dart'))")
        self.assertEqual([4], self.calls)

    def test_overlapping_or_missing_offline_sources_are_rejected(self):
        self.assertTrue(Path("test/infrastructure/native").is_dir())
        paths = [Path(p) for _, group in runner.groups() for p in group]
        files = [file for path in paths for file in
                 (path.rglob("*_test.dart") if path.is_dir() else [path])]
        expected = set()
        for name in ("application", "domain", "core", "hook", "infrastructure",
                     "contract", "validation"):
            expected.update(Path("test", name).rglob("*_test.dart"))
        expected.update(map(Path, ["test/helpers/database_detection_test.dart",
                                   "test/public_api_exports_test.dart", "test/native_assets_test.dart"]))
        self.assertEqual(expected, set(files))
        self.assertEqual(len(files), len(expected))


if __name__ == "__main__":
    unittest.main()
