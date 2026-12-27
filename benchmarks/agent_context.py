"""Compare a Git revision with the working tree, counting input text once per file.

Run from the repository root with tiktoken installed. This measures selected
content, excluding chat, tool wrappers, caching, retries and generated output.
"""
import argparse
import io
import json
import re
import subprocess
import sys
import tarfile
from functools import cache
from pathlib import Path
from statistics import median

import tiktoken

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from check_indexes import LINK, RULES, glob_pattern, target


def baseline(revision):
    commit = subprocess.check_output(
        ["git", "rev-parse", "--verify", "--end-of-options", revision + "^{commit}"],
        text=True,
    ).strip()
    archive = subprocess.check_output([
        "git", "archive", commit, "AGENTS.md", ".cursor", ".agents/skills",
        ".claude/skills", "doc/Features", "lib", "native", "test", "hook", "tool",
    ])
    with tarfile.open(fileobj=io.BytesIO(archive)) as files:
        return {
            item.name: files.extractfile(item).read().decode("utf-8").replace("\r\n", "\n")
            for item in files if item.isfile()
            and item.name.endswith((".md", ".mdc", ".dart", ".rs"))
        }


def cases(snapshot):
    """First Dart/Rust source and focused check per implementation row."""
    for path, body in snapshot.items():
        if not re.fullmatch(r"doc/Features/[a-z]+\.md", path):
            continue
        for row in body.splitlines():
            if not row.startswith("| ") or "](" not in row:
                continue
            _, source, check = row.strip("|").split("|")
            pair = []
            for cell in (source, check):
                candidates = (target(path, url) for url in LINK.findall(cell))
                for name in candidates:
                    if name.endswith((".rs", ".dart")) and name in snapshot:
                        pair.append(name)
                        break
            if len(pair) == 2:
                yield row + "\n", pair


def compare(label, pairs):
    before, after = zip(*pairs)
    n = len(before)
    x, y = sum(before), sum(after)
    saved = [a - b for a, b in zip(before, after)]
    print(f"{label:27} {n:4} {x / n:8.1f} {y / n:8.1f} {100 * (x-y) / x:6.2f}%"
          f"   {min(saved)}/{median(saved):g}/{max(saved)}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("revision", help="Git revision before the rule changes")
    parser.add_argument("--common-with", help="Limit tasks to pairs present in this earlier revision")
    parser.add_argument("--encoding", default="o200k_base")
    args = parser.parse_args()
    encoding = tiktoken.get_encoding(args.encoding)

    @cache
    def count(text):
        return len(encoding.encode_ordinary(text))

    old = baseline(args.revision)
    rules = {p for p in old if p.startswith(RULES) and p.endswith(".mdc")}
    if rules != {p.as_posix() for p in Path(RULES).glob("*.mdc")}:
        raise SystemExit("Rule set changed. Compare equivalent scopes first.")
    skills = sorted(p for p in old if p.startswith(".agents/skills/") and p.endswith("/SKILL.md"))
    patterns = {}
    for path in rules:
        header = old[path].split("\n---\n", 1)[0]
        if header != Path(path).read_text(encoding="utf-8").split("\n---\n", 1)[0]:
            raise SystemExit(f"Rule metadata changed for {path}. Check scope before comparing.")
        globs = json.loads(re.search(r"^globs: (.+)$", header, re.MULTILINE)[1])
        patterns[path] = [glob_pattern(g) for g in globs]

    @cache
    def current(path):
        return count(Path(path).read_text(encoding="utf-8"))

    def tokens(paths):
        return (sum(count(old[p]) for p in paths),
                sum(current(p) for p in paths))

    def context(files=()):
        selected = {"AGENTS.md"}
        for path, globs in patterns.items():
            if "alwaysApply: true" in old[path] or any(
                g.fullmatch(f) for f in files for g in globs
            ):
                selected.add(path)
        return selected

    print(f"{args.revision} vs working tree / {encoding.name} / tiktoken {tiktoken.__version__}")
    print("Scenario                       n   before    after   saved    min/median/max saved")
    compare("Start", [tokens(context())])
    compare("All rule files", [tokens(rules)])
    compare("Shared skill directly", [tokens([p]) for p in skills])
    for tool in [".cursor", ".claude"]:
        wrappers = [p.replace(".agents/", tool + "/") for p in skills]
        compare(tool + " pointer", [tokens([p]) for p in wrappers])
        compare(tool + " including skill", [tokens(pair) for pair in zip(wrappers, skills)])

    for folder, suffix in [("lib/", ".dart"), ("native/", ".rs"), ("test/", ".dart")]:
        paths = [p for p in old if p.startswith(folder) and p.endswith(suffix)]
        compare("Rules for " + folder, [tokens(context([p])) for p in paths])

    # Freeze documents and code at the baseline to isolate rule changes.
    common = None
    if args.common_with:
        common = {tuple(pair) for _, pair in cases(baseline(args.common_with))}
    routes, complete = [], []
    for row, pair in cases(old):
        if common is not None and tuple(pair) not in common:
            continue
        files = context(pair) | {RULES + "testing.mdc"}
        index = count(old["doc/Features/README.md"]) + count(row)
        source = sum(count(old[p]) for p in pair)
        sample = [n + index for n in tokens(files)]
        routes.append(sample)
        complete.append([n + source for n in sample])
    if not routes:
        raise SystemExit("No comparable tasks")
    compare("Task with index and row", routes)
    compare("Task with code and check", complete)


if __name__ == "__main__":
    main()
