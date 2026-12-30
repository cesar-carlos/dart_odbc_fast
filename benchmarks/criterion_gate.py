"""Compare two native workspaces against the same disposable SQL Server."""

import argparse
import json
import math
import os
from pathlib import Path
import shutil
import subprocess
import sys


# IDs and sample counts from comparative_bench.rs. Changes need deliberate review.
CASES = {
    "insert/single_row_insert": 20,
    **{f"bulk_insert/{method}/{rows}": 10
       for method in ("array_binding", "parallel") for rows in (1000, 5000, 10000)},
    **{f"select/{query}": 15
       for query in ("cold_single", "warm_repeated", "streaming", "streaming_batched_drain")},
}
REGRESSION = "Performance has regressed."
VERDICTS = {
    REGRESSION, "Performance has improved.", "Change within noise threshold.",
    "No change in performance detected.",
}
CARGO = ["cargo", "bench", "--locked", "--features", "test-helpers", "--bench", "comparative_bench"]
# SQL Server timings on shared runners are noisy. Require Criterion's statistical
# verdict, with the whole 99% interval above the 5% noise threshold.
OPTIONS = ["--noplot", "--color", "never", "--noise-threshold", "0.05",
           "--confidence-level", "0.99", "--significance-level", "0.01"]


def read(path):
    return json.loads(path.read_text(encoding="utf-8"))


def finite(value):
    return type(value) in (int, float) and math.isfinite(value)


def validate(home, phase):
    """Require real samples for every case, even if Criterion exited successfully."""
    means = {}
    for case, count in CASES.items():
        folder = home / case / phase
        try:
            if read(folder / "benchmark.json")["full_id"] != case:
                raise ValueError("benchmark ID mismatch")
            sample = read(folder / "sample.json")
            for field in ("iters", "times"):
                values = sample[field]
                if not isinstance(values, list) or len(values) != count or not all(
                    finite(v) and v > 0 for v in values
                ):
                    raise ValueError(f"expected {count} positive {field} values")
            mean = read(folder / "estimates.json")["mean"]["point_estimate"]
            measured = sum(t / n for t, n in zip(sample["times"], sample["iters"])) / count
            if not finite(mean) or mean <= 0 or not math.isclose(mean, measured):
                raise ValueError("mean does not match samples")
            means[case] = mean
        except (OSError, KeyError, TypeError, ValueError, OverflowError) as error:
            raise ValueError(f"{case}/{phase}: {error}") from error
    found = {p.parent.parent.relative_to(home).as_posix()
             for p in home.glob(f"**/{phase}/benchmark.json")}
    if found != CASES.keys():
        raise ValueError(f"Unexpected {phase} benchmarks: {sorted(found - CASES.keys())}")
    return means


def check_log(log):
    for line in log.splitlines():
        if "Criterion.rs ERROR" in line or "Skipping " in line:
            raise ValueError(line.strip())


def compare(home, log):
    check_log(log)
    base = validate(home, "main")
    new = validate(home, "new")
    verdicts = {}
    current = None
    for line in log.splitlines():
        line = line.strip()
        if line.startswith("Benchmarking ") and line.endswith(": Analyzing"):
            current = line[len("Benchmarking "):-len(": Analyzing")]
        if line in VERDICTS:
            if current not in CASES or current in verdicts:
                raise ValueError(f"Unexpected or duplicate Criterion verdict for {current}")
            verdicts[current] = line
    rows = []
    for case in CASES:
        if case not in verdicts:
            raise ValueError(f"{case}: missing Criterion verdict")
        try:
            change = read(home / case / "change/estimates.json")["mean"]
            interval = change["confidence_interval"]
            low, high = interval["lower_bound"], interval["upper_bound"]
            delta = change["point_estimate"]
            if not all(map(finite, (low, delta, high))) or low > high:
                raise ValueError("invalid change interval")
            if not math.isclose(delta, new[case] / base[case] - 1, abs_tol=1e-9):
                raise ValueError("change does not match the two measured means")
        except (OSError, KeyError, TypeError, ValueError, OverflowError) as error:
            raise ValueError(f"{case}/change: {error}") from error
        rows.append((case, base[case], new[case], delta, low, high, verdicts[case]))
    return rows


def check_regressions(rows):
    failed = [case for case, *_, verdict in rows if verdict == REGRESSION]
    if failed:
        raise ValueError("Performance regression: " + ", ".join(failed))


def report(rows):
    lines = [
        "| Scenario | Samples per run | Base mean (ms) | Candidate mean (ms) | Change | 99% CI | Criterion |",
        "|---|---:|---:|---:|---:|---|---|",
    ]
    for case, base, new, delta, low, high, verdict in rows:
        lines.append(f"| {case} | {CASES[case]} | {base / 1e6:.4f} | {new / 1e6:.4f} "
                     f"| {delta:+.2%} | {low:+.2%} to {high:+.2%} | {verdict} |")
    return "\n".join(lines) + "\n"


def measure(workspace, home, option):
    log_path = home / "criterion.log"
    home.mkdir(exist_ok=True)
    with log_path.open("w", encoding="utf-8") as output:
        result = subprocess.run(
            [*CARGO, "--", *OPTIONS, option, "main"], cwd=workspace,
            env={**os.environ, "CRITERION_HOME": str(home)},
            stdout=output, stderr=subprocess.STDOUT, check=False,
        )
    log = log_path.read_text(encoding="utf-8")
    print(log, flush=True)
    result.check_returncode()
    check_log(log)
    return log


def run(base, candidate, output):
    if not os.environ.get("ODBC_TEST_DSN", "").strip():
        raise ValueError("ODBC_TEST_DSN must point to a disposable SQL Server database")
    if base.resolve() == candidate.resolve():
        raise ValueError("Expected separate base and candidate workspaces")
    harness = Path("odbc_engine/benches/comparative_bench.rs")
    if (base / harness).read_bytes() != (candidate / harness).read_bytes():
        raise ValueError("The two revisions must use the same benchmark harness")
    output.mkdir()
    # Compile both revisions before timing either. Keep the benchmark output
    # outside Cargo's cached target directory, with only main/ copied across.
    for workspace in (base, candidate):
        subprocess.run([*CARGO, "--no-run"], cwd=workspace, check=True)
    seed, home = output / "baseline", output / "comparison"
    measure(base, seed, "--save-baseline")
    validate(seed, "main")
    for case in CASES:
        shutil.copytree(seed / case / "main", home / case / "main")
    log = measure(candidate, home, "--baseline")
    rows = compare(home, log)
    summary = report(rows)
    (output / "summary.md").write_text(summary, encoding="utf-8")
    print(summary)
    check_regressions(rows)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("base_native", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    try:
        run(args.base_native, Path(__file__).resolve().parents[1] / "native", args.output.resolve())
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        sys.exit(f"Benchmark gate failed: {error}")
