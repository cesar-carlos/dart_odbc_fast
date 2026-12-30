"""Collect offline Dart coverage in bounded, independently monitored groups."""

import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time

import coverage_gate as gate


def groups():
    yield "core", ["test/application", "test/domain", "test/core", "test/hook",
                   "test/helpers/database_detection_test.dart", "test/public_api_exports_test.dart",
                   "test/native_assets_test.dart", "test/contract", "test/validation"]
    for path in sorted(Path("test/infrastructure").iterdir()):
        if path.name.endswith("_test.dart") or (path.is_dir() and any(path.rglob("*_test.dart"))):
            yield path.name, [path.as_posix()]


def command(jobs, paths, root):
    return [shutil.which("dart") or "dart", "test", f"--coverage={root / 'raw'}",
            f"--file-reporter=json:{root / 'events.json'}", "-r", "expanded",
            "-j", str(jobs), *paths]


def stop(process):
    if os.name == "nt":
        subprocess.run(["taskkill.exe", "/pid", str(process.pid), "/t", "/f"], check=True)
    else:
        # Kill the isolated runner group including its VM service and workers.
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    process.wait(timeout=10)


def vm_disconnect_only(events):
    """Recognize test_core losing its loopback VM service during suite load."""
    loading = {e["test"]["id"]: e["test"]["name"][8:] for e in events
               if e["type"] == "testStart" and e["test"]["name"].startswith("loading ")}
    affected = set()
    for event in events:
        if event["type"] != "error":
            continue
        test_id = event.get("testID")
        if event.get("isFailure") is not False or test_id not in loading:
            return False
        prefix = (f'Failed to load "{loading[test_id]}": Connection closed before '
                  'full header was received, uri = ')
        if not re.fullmatch(re.escape(prefix) + r"http://127\.0\.0\.1:\d+/[^/\s]+/ws",
                            event.get("error", "")):
            return False
        affected.add(test_id)
    return bool(affected) and all(
        e["result"] == "error" and e["testID"] in affected
        for e in events if e["type"] == "testDone" and e["result"] != "success")


def progress(events, root):
    count = 0
    failed = False
    suites = set()
    for event in events:
        kind = event["type"]
        if kind == "suite":
            suites.add(event["suite"]["path"])
        elif kind == "testDone":
            count += not event.get("hidden", False)
            failed |= event["result"] != "success"
        elif kind == "error" or (kind == "done" and not event["success"]):
            failed = True
    files = {p.relative_to(root / "raw").as_posix().rsplit(".", 2)[0]
             for p in (root / "raw").rglob("*.vm.json")}
    # Completed tests can still hang while the VM collects coverage for a file.
    waiting = sorted(Path(p).name for p in suites if Path(p).as_posix() not in files)
    return (count, len(files)), failed, ", ".join(waiting[:6])


def monitor(process, root, label, idle, poll):
    report = root / "events.json"
    started = changed = printed = time.monotonic()
    previous = None
    while True:
        try:
            status = process.wait(timeout=poll)
        except subprocess.TimeoutExpired:
            status = None
        now = time.monotonic()
        data = report.read_bytes() if report.exists() else b""
        if status is None:
            # The file reporter may be in the middle of a UTF-8 record.
            data = data[:data.rfind(b"\n") + 1]
        events = [json.loads(line) for line in data.splitlines()]
        current, failed, waiting = progress(events, root)
        if current != previous:
            changed, previous = now, current
        stalled = now - changed >= idle
        expired = now - started >= 600
        # A failed loader can leave a VM running even after the final event.
        finished = any(e["type"] == "done" and not e["success"] for e in events)
        if status is not None or finished or stalled or expired or now - printed >= 30:
            print(f"{label}: {current[0]} tests, {current[1]} files, {now-started:.0f}s; "
                  f"awaiting coverage: {waiting or '-'}", flush=True)
            printed = now
        if finished:
            if vm_disconnect_only(events):
                print(f"{label}: VM service disconnected while loading {waiting}", flush=True)
                return None
            raise RuntimeError(f"{label}: Dart reported a failure")
        if status is not None:
            if (status or failed or waiting or not current[0] or not current[1] or
                    not any(e["type"] == "done" and e["success"] for e in events)):
                raise RuntimeError(f"{label}: failed or incomplete (exit {status})")
            return data.decode("utf-8")
        if stalled or expired:
            stop(process)
            log = (root / "tests.log").read_text(encoding="utf-8", errors="replace")
            if failed or expired or "[E]" in log:
                raise RuntimeError(f"{label}: test failure or total timeout")
            return None


def run_group(work, name, paths, idle=120, poll=2):
    for jobs in (4, 1):
        label = f"Dart offline/{name} -j {jobs}"
        print(label, flush=True)
        # Keep both Dart and instrumented FFI hits private until this attempt passes.
        with tempfile.TemporaryDirectory(dir=work) as tmp:
            root = Path(tmp)
            (root / "raw").mkdir()
            (root / "profiles").mkdir()
            env = dict(os.environ, LLVM_PROFILE_FILE=str(root / "profiles/%p-%m.profraw"))
            log = root / "tests.log"
            with log.open("wb") as output:
                process = subprocess.Popen(command(jobs, paths, root), env=env, stdout=output,
                                           stderr=subprocess.STDOUT, start_new_session=os.name != "nt")
                try:
                    data = monitor(process, root, label, idle, poll)
                except Exception:
                    lines = log.read_text(encoding="utf-8", errors="replace").splitlines()
                    for i, line in enumerate(lines):
                        if "[E]" in line:
                            print("\n".join(lines[i:i+10]), file=sys.stderr)
                    print("\n".join(lines[-10:]), file=sys.stderr)
                    raise
                finally:
                    if process.poll() is None:
                        stop(process)
            if data is None:
                if jobs == 1:
                    raise RuntimeError(f"{label}: stalled or disconnected during retry")
                print(f"::warning::{label} stalled or disconnected; discarding partial results "
                      "and retrying this group once with -j 1", flush=True)
                continue
            (work / "raw").mkdir(exist_ok=True)
            (work / "profiles").mkdir(exist_ok=True)
            (root / "raw").rename(work / "raw" / f"offline-{name}")
            for profile in (root / "profiles").glob("*.profraw"):
                profile.rename(work / "profiles" / f"{name}-{profile.name}")
            return data


def collect(work):
    start = time.monotonic()
    reports = [run_group(work, name, paths) for name, paths in groups()]
    report = "\n".join(item.strip() for item in reports)
    passed = gate.check_dart("offline", report)
    print(f"Dart offline: {passed} passed in {time.monotonic()-start:.0f}s", flush=True)


if __name__ == "__main__":
    os.chdir(gate.ROOT)
    if sys.argv[1:] == ["--preflight"]:
        os.environ.update(CI="true", RUN_LIVE_TESTS="0", ENABLE_E2E_TESTS="0", RUN_SKIPPED_TESTS="0",
                          RUN_PERF_TESTS="0", RUN_STRESS_TESTS="0", ODBC_TEST_DSN="", ODBC_DSN="",
                          ODBC_EXAMPLE_DISABLE_DSN="1", ODBC_FAST_SKIP_DOWNLOAD="true")
        with tempfile.TemporaryDirectory() as tmp:
            collect(Path(tmp))
    elif len(sys.argv) == 2:
        collect(Path(sys.argv[1]).resolve())
    else:
        raise SystemExit("Usage: coverage_dart.py --preflight | WORK_DIRECTORY")
