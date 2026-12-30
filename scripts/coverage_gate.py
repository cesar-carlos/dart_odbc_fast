"""Validate required suites and merge line hits for the two coverage gates."""

import json
import os
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
RUST = "native/odbc_engine/src/"
MIN_NATIVE = {"offline": 1900, "ffi": 14, "sqlserver": 292, "streams": 4,
              "contracts": 17, "postgres": 7, "pg_basic": 3, "sqlite": 2,
              "liblive": 179, "wire": 2, "mysql": 3, "oracle": 4, "cursor": 1,
              "mysql_basic": 3, "oracle_basic": 3, "sqlite_basic": 3}
MIN_DART = {"offline": 1899, "legacy": 3, "postgres": 41, "sqlserver": 57, "integration": 42,
            "mysql_smoke": 5, "oracle_smoke": 5, "sqlite_smoke": 5,
            "configured": 41, "sqlite": 1}


def check_native(name, text):
    results = re.findall(r"test result: ok\. (\d+) passed; 0 failed;", text)
    if sum(map(int, results)) < MIN_NATIVE[name]:
        raise ValueError(f"{name}: fewer tests than required")
    if name != "offline" and "0" in results:
        raise ValueError(f"{name}: an integration target ran zero tests")
    if name != "offline" and re.search(r"(?i)\bskipping\b|\[skip\]", text):
        raise ValueError(f"{name}: required live test skipped")
    engine = {"sqlserver": "SqlServer", "pg_basic": "PostgreSQL",
              "mysql_basic": "MySQL", "oracle_basic": "Oracle", "sqlite_basic": "SQLite"}.get(name)
    if engine:
        for case in ("connect_disconnect", "select_one", "create_drop_table"):
            if f"multi_db_{case} passed with {engine}" not in text:
                raise ValueError(f"{name}: missing evidence for {case}")
    evidence = {
        "postgres": "OK PostgreSQL full 2PC commit",
        "mysql": "OK MySQL full 2PC commit",
        "oracle": "OK Oracle full 2PC commit",
        "cursor": "OK Oracle REF CURSOR pair",
    }
    if name in evidence and evidence[name] not in text:
        raise ValueError(f"{name}: missing {evidence[name]} evidence")


def check_dart(name, text):
    events = [json.loads(line) for line in text.splitlines()]
    done = [e for e in events if e["type"] == "testDone" and not e.get("hidden")]
    passed = [e for e in done if not e.get("skipped") and e["result"] == "success"]
    if len(passed) < MIN_DART[name] or (name != "offline" and len(passed) != len(done)):
        raise ValueError(f"{name}: only {len(passed)} successful, {len(done)} reported")
    if not any(e["type"] == "done" and e["success"] for e in events):
        raise ValueError(f"{name}: incomplete Dart test run")
    return len(passed)


def read_lines(path, prefix):
    """Keep production lines once, regardless of test count or platform path."""
    result = {}
    source = None
    with path.open(encoding="utf-8") as stream:
        for line in stream:
            if line.startswith("SF:"):
                raw = Path(line[3:].strip())
                source = None
                if not raw.is_absolute():
                    raw = ROOT / raw
                if raw.is_relative_to(ROOT):
                    name = raw.relative_to(ROOT).as_posix()
                    if name.startswith(prefix) and not name.endswith((".g.dart", ".freezed.dart")):
                        if not raw.is_file() or not raw.resolve().is_relative_to(ROOT):
                            raise ValueError(f"Unexpected coverage path {raw}")
                        source = name
            elif source and line.startswith("DA:"):
                number, hits, *_ = line[3:].split(",")
                key = source, int(number)
                if key[1] <= 0 or int(hits) < 0:
                    raise ValueError(f"Invalid line data for {source}")
                result[key] = result.get(key, False) or int(hits) > 0
    if not result or not any(result.values()):
        raise ValueError(f"No production hits in {path}")
    return result


def merge_native(work):
    # Tarpaulin defines executable lines (excluding #[cfg(test)] bodies).
    # Use the same compiler's cdylib profiles to add hits, never to remove misses.
    lines = {}
    for suite in MIN_NATIVE:
        part = read_lines(work / "rust" / suite / "lcov.info", RUST)
        for key, hit in part.items():
            lines[key] = lines.get(key, False) or hit
    ffi = read_lines(work / "ffi.info", RUST)
    if not any(ffi.get(key) for key in lines):
        raise ValueError("Native driver profiles do not match the Rust tree")
    return {key: hit or ffi.get(key, False) for key, hit in lines.items()}


def added_ranges(diff):
    current = None
    for line in diff.splitlines():
        if line.startswith("+++ b/"):
            current = line[6:]
        elif line.startswith("+") and re.search(
            r"coverage:ignore|tarpaulin::skip|coverage\(off\)|cfg\(not\(tarpaulin\)\)", line
        ):
            raise ValueError(f"New coverage exclusion in {current}")
        match = re.match(r"^@@ -[0-9,]+ \+(\d+)(?:,(\d+))? @@", line)
        if match and current:
            start = int(match[1])
            for number in range(start, start + int(match[2] or 1)):
                yield current, number


def changed_lines():
    base = os.environ.get("COVERAGE_BASE")
    if not base or not base.strip("0"):
        return set()
    if not re.fullmatch(r"[0-9a-f]{40}", base):
        raise ValueError("Invalid coverage base commit")
    diff = subprocess.check_output(
        ["git", "diff", "--no-color", "--no-ext-diff", "--unified=0",
         base, "HEAD", "--", "lib", RUST], cwd=ROOT, text=True
    )
    return set(added_ranges(diff))


def write_lcov(path, lines):
    path.parent.mkdir(parents=True, exist_ok=True)
    files = {}
    for (name, number), covered in sorted(lines.items()):
        files.setdefault(name, []).append((number, covered))
    with path.open("w", encoding="utf-8") as out:
        for name, rows in files.items():
            print(f"SF:{name}", file=out)
            for number, hit in rows:
                print(f"DA:{number},{int(hit)}", file=out)
            print(f"LF:{len(rows)}", file=out)
            print(f"LH:{sum(hit for _, hit in rows)}", file=out)
            print("end_of_record", file=out)


def meets_target(name, lines, changed):
    total = len(lines)
    hits = sum(lines.values())
    if not total:
        raise ValueError(f"Empty report for {name}")
    print(f"{name}: {hits}/{total} ({hits / total:.3%})")
    patch = lines.keys() & changed
    patch_hits = sum(lines[k] for k in patch)
    if patch:
        print(f"{name} patch: {patch_hits}/{len(patch)} ({patch_hits / len(patch):.3%})")
    return hits * 100 > 90 * total and patch_hits * 100 >= 95 * len(patch)


def report(work):
    changed = changed_lines()
    rust = merge_native(work)
    dart = read_lines(work / "dart.info", "lib/")
    # Detect truncated reports even when the remaining subset has high coverage.
    for name, lines, minimum in (("Rust", rust, 13000), ("Dart", dart, 14000)):
        if len(lines) < minimum:
            raise ValueError(f"{name}: review incomplete line inventory ({len(lines)})")
    write_lcov(ROOT / "native/coverage/lcov.info", rust)
    write_lcov(ROOT / "coverage/lcov.info", dart)
    results = [meets_target("Rust", rust, changed), meets_target("Dart", dart, changed)]
    if not all(results):
        raise SystemExit("Each surface must exceed 90% and cover at least 95% of new lines.")


if __name__ == "__main__":
    action, *args = sys.argv[1:]
    if action == "report":
        report(Path(args[0]))
    else:
        {"check-native": check_native, "check-dart": check_dart}[action](
            args[0], Path(args[1]).read_text(encoding="utf-8")
        )
