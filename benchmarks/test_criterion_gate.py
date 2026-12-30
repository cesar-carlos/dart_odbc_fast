"""Regression tests for the SQL Server Criterion workflow, without a database."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import criterion_gate as gate


def write(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data), encoding="utf-8")


class CriterionGateTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)
        self.case = "select/streaming_batched_drain"
        self.log = ""
        for case, samples in gate.CASES.items():
            for phase in ("main", "new"):
                folder = self.home / case / phase
                write(folder / "benchmark.json", {"full_id": case})
                write(folder / "sample.json", {"iters": [1] * samples, "times": [100] * samples})
                write(folder / "estimates.json", {"mean": {"point_estimate": 100}})
            write(self.home / case / "change/estimates.json", {
                "mean": {"point_estimate": 0, "confidence_interval": {
                    "lower_bound": -0.05, "upper_bound": 0.05,
                }},
            })
            self.log += f"Benchmarking {case}: Analyzing\nNo change in performance detected.\n"

    def test_should_require_all_eleven_comparisons(self):
        self.assertEqual(11, len(gate.compare(self.home, self.log)))
        for case in gate.CASES:
            with self.subTest(case=case):
                path = self.home / case / "change/estimates.json"
                data = path.read_bytes()
                path.unlink()
                with self.assertRaisesRegex(ValueError, case):
                    gate.compare(self.home, self.log)
                path.write_bytes(data)

    def test_should_reject_partial_baselines_even_when_main_directory_exists(self):
        for file in ("sample.json", "estimates.json", "benchmark.json"):
            with self.subTest(file=file):
                path = self.home / self.case / "main" / file
                data = path.read_bytes()
                path.unlink()
                with self.assertRaisesRegex(ValueError, self.case):
                    gate.validate(self.home, "main")
                path.write_bytes(data)

    def test_should_reject_malformed_and_incomplete_samples(self):
        path = self.home / self.case / "new/sample.json"
        for data in ("", "{}", "not JSON", '{"iters":[1],"times":[1]}',
                     json.dumps({"iters": [1] * 15, "times": [0] * 15}),
                     json.dumps({"iters": [1] * 15, "times": [float("nan")] * 15})):
            with self.subTest(data=data):
                path.write_text(data, encoding="utf-8")
                with self.assertRaisesRegex(ValueError, self.case):
                    gate.compare(self.home, self.log)

    def test_should_reject_wrong_benchmark_identity(self):
        write(self.home / self.case / "main/benchmark.json", {"full_id": "select/cold_single"})
        with self.assertRaisesRegex(ValueError, self.case):
            gate.validate(self.home, "main")

    def test_should_reject_stale_or_invalid_change_estimates(self):
        path = self.home / self.case / "change/estimates.json"
        for point in (float("inf"), 0.4):
            write(path, {"mean": {"point_estimate": point, "confidence_interval": {
                "lower_bound": 0.3, "upper_bound": 0.5,
            }}})
            with self.assertRaisesRegex(ValueError, self.case):
                gate.compare(self.home, self.log)

    def test_should_reject_missing_duplicate_or_unknown_verdicts(self):
        for text in ("", self.log + self.log, self.log.replace("No change", "Unknown")):
            with self.assertRaises(ValueError):
                gate.compare(self.home, text)

    def test_should_fail_when_an_unreviewed_scenario_appears(self):
        write(self.home / "select/extra/new/benchmark.json", {"full_id": "select/extra"})
        with self.assertRaisesRegex(ValueError, "select/extra"):
            gate.compare(self.home, self.log)

    def test_should_not_start_without_an_explicit_test_database(self):
        with patch.dict(os.environ, {"ODBC_TEST_DSN": ""}):
            with self.assertRaisesRegex(ValueError, "ODBC_TEST_DSN"):
                gate.run(self.home, self.home / "other", self.home / "run")

    def test_should_propagate_an_unsuccessful_benchmark_process(self):
        process = subprocess.CompletedProcess(["cargo"], 101)
        with patch.object(subprocess, "run", return_value=process):
            with self.assertRaises(subprocess.CalledProcessError):
                gate.measure(self.home, self.home / "output", "--baseline")

    def test_should_fail_after_saving_results_when_cargo_returns_zero_on_regression(self):
        base = self.home / "base"
        head = self.home / "head"
        output = self.home / "output"
        for workspace in (base, head):
            harness = workspace / "odbc_engine/benches/comparative_bench.rs"
            harness.parent.mkdir(parents=True)
            harness.touch()

        def cargo(command, *, cwd, **kwargs):
            if "--no-run" not in command:
                folder = Path(kwargs["env"]["CRITERION_HOME"])
                if cwd == base:
                    self.assertEqual(command[-2:], ["--save-baseline", "main"])
                    for name in gate.CASES:
                        shutil.copytree(self.home / name / "main", folder / name / "main")
                else:
                    self.assertEqual(cwd, head)
                    self.assertEqual(command[-2:], ["--baseline", "main"])
                    for name in gate.CASES:
                        self.assertTrue((folder / name / "main/sample.json").is_file())
                        for phase in ("new", "change"):
                            shutil.copytree(self.home / name / phase, folder / name / phase)
                    kwargs["stdout"].write(self.log.replace(
                        "No change in performance detected.", gate.REGRESSION, 1
                    ))
            return subprocess.CompletedProcess(command, 0)

        with patch.dict(os.environ, {"ODBC_TEST_DSN": "DSN=fixture"}), \
                patch.object(subprocess, "run", side_effect=cargo), patch("builtins.print"):
            with self.assertRaisesRegex(ValueError, "insert/single_row_insert"):
                gate.run(base, head, output)
            self.assertIn(gate.REGRESSION, (output / "summary.md").read_text(encoding="utf-8"))
            with self.assertRaises(FileExistsError):
                gate.run(base, head, output)

    def test_should_fail_when_criterion_logs_an_error_with_zero_exit_status(self):
        with self.assertRaisesRegex(ValueError, "sample.json"):
            gate.compare(self.home, self.log + "Criterion.rs ERROR: failed to access main/sample.json")

    def test_should_block_a_single_regression_and_keep_the_other_results(self):
        log = self.log.replace("No change in performance detected.", "Performance has regressed.", 1)
        rows = gate.compare(self.home, log)
        with self.assertRaisesRegex(ValueError, "insert/single_row_insert"):
            gate.check_regressions(rows)

    def test_should_accept_improvement_and_noise(self):
        for verdict in ("Performance has improved.", "Change within noise threshold."):
            rows = gate.compare(self.home, self.log.replace("No change in performance detected.", verdict))
            gate.check_regressions(rows)


if __name__ == "__main__":
    unittest.main()
