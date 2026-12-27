"""Validate repository documentation and agent entry points with Python 3.10+."""

import argparse
import json
import os
import posixpath
import re
import sys
from functools import lru_cache
from pathlib import Path
from urllib.parse import unquote

ROOT = Path(__file__).resolve().parents[1]
FEATURES = "doc/Features/"
INDEX = FEATURES + "README.md"
EXAMPLES = "example/README.md"
RULES = ".cursor/rules/"
SELECTOR = RULES + "rules_index.mdc"
GLOBALS = {"rules_index.mdc", "general_rules.mdc", "error_handling.mdc"}
CI = ".github/workflows/ci.yml"
RELEASE = ".github/workflows/release.yml"
LINK = re.compile(r"\]\(([^)]+)\)")
# These files are generated and may be absent on a fresh checkout.
GENERATED = {"**/*.freezed.dart", "native/**/*.h"}


def collect():
    """Use repository-relative POSIX names, even on case-insensitive filesystems."""
    files, texts = set(), {}
    for base, dirs, names in os.walk(ROOT):
        here = Path(base).relative_to(ROOT)
        dirs[:] = [d for d in dirs if d not in {"build", "target", "node_modules"}
                   and (here / d).as_posix() != "doc/api"
                   and (not d.startswith(".") or d in {".cursor", ".claude", ".github", ".agents"})]
        for name in names:
            path = (here / name).as_posix()
            files.add(path)
            if path.endswith((".md", ".mdc")) or path in {CI, RELEASE, "skills-lock.json"} or (
                path.endswith(".rs") and path.startswith("native/odbc_engine/src/")
                and ("/ffi/" in path or "/telemetry/" in path) and "/tests/" not in path
            ):
                texts[path] = (ROOT / path).read_text(encoding="utf-8")
    return files, texts


def anchors(body):
    result = set()
    for title in re.findall(r"^#{1,6}\s+(.+)$", body, re.MULTILINE):
        slug = re.sub(r"[^\w -]", "", title.strip().lower()).replace(" ", "-")
        candidate, i = slug, 0
        while candidate in result:
            i += 1
            candidate = f"{slug}-{i}"
        result.add(candidate)
    return result


def target(source, link):
    return posixpath.normpath(posixpath.join(posixpath.dirname(source), unquote(link)))


def check_links(files, texts, errors):
    docs = {p: re.sub(r"^```.*?^```[ \t]*$", lambda m: "\n" * m[0].count("\n"),
                      body, flags=re.MULTILINE | re.DOTALL)
            for p, body in texts.items()
            if p.endswith((".md", ".mdc")) and "/skills/" not in p}
    headings = {p: anchors(body) for p, body in docs.items()}
    links = {}
    for path, body in docs.items():
        links[path] = set()
        for match in LINK.finditer(body):
            url = match[1].strip().strip("<>")
            if re.match(r"[a-zA-Z][\w+.-]*:|//", url):
                continue
            name, _, fragment = url.partition("#")
            dest = target(path, name) if name else path
            links[path].add(dest)
            line = body.count("\n", 0, match.start()) + 1
            if dest not in files and not any(f.startswith(dest + "/") for f in files):
                errors.append(f"{path}:{line}: missing target {url}")
            elif fragment and dest in headings and unquote(fragment) not in headings[dest]:
                errors.append(f"{path}:{line}: unknown heading {url}")

    for source, dest in [("AGENTS.md", INDEX), ("AGENTS.md", SELECTOR),
                         (".claude/CLAUDE.md", "AGENTS.md"), ("doc/README.md", INDEX)]:
        if dest not in links.get(source, set()):
            errors.append(f"{source}: missing entry point {dest}")

    for start, prefix in [(INDEX, FEATURES), ("doc/README.md", "doc/"),
                          ("native/doc/README.md", "native/doc/")]:
        pending, seen = [start], set()
        while pending:
            page = pending.pop()
            if page in seen:
                continue
            seen.add(page)
            pending.extend(p for p in links.get(page, ()) if p.startswith(prefix))
        for page in docs.keys() - seen:
            if page.startswith(prefix):
                errors.append(f"{page}: unreachable from {start}")
    return docs, links


def route_paths(index):
    return [target(INDEX, url) for row in index.splitlines() if row.startswith("| ")
            for url in LINK.findall(row)]


def lookup(topic):
    """Read only the route tables. Return checkout-relative paths for direct use."""
    index = (ROOT / INDEX).read_text(encoding="utf-8")
    for path in route_paths(index):
        guide = (ROOT / path).resolve()
        if not guide.is_relative_to(ROOT / FEATURES) or guide.suffix != ".md":
            sys.exit(f"Invalid guide in {INDEX}: {path}")
        rows = guide.read_text(encoding="utf-8").splitlines()
        for line, row in enumerate(rows, 1):
            if row.startswith("| ") and "](" in row and topic.casefold() in row.casefold():
                title, source, checks = (part.strip() for part in row.strip("|").split("|"))
                yield f"{path}:{line}  {title}"
                for label, cell in [("source", source), ("check", checks)]:
                    for url in LINK.findall(cell):
                        yield f"  {label}  {target(path, url)}"


def example_rows(body):
    """Share the Markdown task rows between lookup and validation."""
    for match in re.finditer(r"^\| \[([^\]]+)\]\(([^)]+\.dart)\) \| ([^|\n]+) \|$",
                             body, re.MULTILINE):
        name, url, options = match.groups()
        yield target(EXAMPLES, url), name, options


def lookup_example(topic):
    """Read only the example catalogue and return matching task rows."""
    body = (ROOT / EXAMPLES).read_text(encoding="utf-8")
    for path, name, options in example_rows(body):
        row = f"{path}  {name}  {options}"
        if topic.casefold() in row.casefold():
            yield row


def check_examples(files, docs, errors):
    expected = {p for p in files if p.startswith("example/") and p.endswith(".dart")}
    expected.discard("example/common.dart")
    seen = set()
    for path, _, _ in example_rows(docs.get(EXAMPLES, "")):
        if path in seen or path not in expected:
            errors.append(f"{EXAMPLES}: duplicate or invalid example {path}")
        seen.add(path)
    for path in expected - seen:
        errors.append(f"{EXAMPLES}: missing example row for {path}")


def check_routes(docs, links, errors):
    routes = route_paths(docs.get(INDEX, ""))
    if not routes:
        errors.append(f"{INDEX}: missing implementation routes")
    if len(routes) != len(set(routes)):
        errors.append(f"{INDEX}: duplicate route")
    for route in routes:
        if route not in docs or not route.startswith(FEATURES):
            errors.append(f"{INDEX}: expected a feature guide at {route}")
    for path, body in docs.items():
        if not path.startswith(FEATURES) or path == INDEX:
            continue
        if "/" not in path[len(FEATURES):] and path not in links.get(INDEX, set()):
            errors.append(f"{path}: missing from {INDEX}")
        if path not in routes:
            continue
        if "| Change | Start here | Focused checks |" not in body:
            errors.append(f"{path}: missing route table")
        seen = set()
        for line, row in enumerate(body.splitlines(), 1):
            if not row.startswith("|") or row.startswith(("| Change |", "| ---")):
                continue
            cells = [cell.strip() for cell in row.strip("|").split("|")]
            where = f"{path}:{line}"
            if len(cells) != 3 or not cells[0] or cells[0] in seen:
                errors.append(f"{where}: malformed or duplicate route")
                continue
            seen.add(cells[0])
            sources, checks = [LINK.findall(cell) for cell in cells[1:]]
            if not sources or not checks:
                errors.append(f"{where}: expected source and focused checks")
            for source in sources:
                if target(path, source).startswith("test/"):
                    errors.append(f"{where}: test used as production source: {source}")
            for check in checks:
                dest = target(path, check.split("#")[0])
                if dest.startswith(("lib/", "hook/")) or (
                    dest.endswith(".rs") and "/tests/" not in dest and not dest.endswith("/tests.rs")
                ):
                    errors.append(f"{where}: production file used as focused check: {dest}")
        if not seen:
            errors.append(f"{path}: empty route table")


@lru_cache(maxsize=256)
def glob_pattern(glob):
    # The repository uses *, **/ and literal segments. * never crosses a slash.
    return re.compile(re.escape(glob).replace(r"\*\*/", "(?:.*/)?").replace(r"\*", "[^/]*"))


def check_rules(files, texts, errors):
    rules = {p[len(RULES):] for p in files if p.startswith(RULES) and p.endswith(".mdc")}
    selected = set(re.findall(r"`([\w.-]+\.mdc)`", texts.get(SELECTOR, "")))
    for name in GLOBALS - rules:
        errors.append(f"{RULES}{name}: required global rule missing")
    for name in selected ^ (rules - {"rules_index.mdc"}):
        errors.append(f"{RULES}{name}: rule and selection table disagree")
    for name in rules:
        path = RULES + name
        front = re.match(r"---\n(.*?)\n---\n", texts[path], re.DOTALL)
        metadata = front[1] if front else ""
        if front and not re.search(r"^[^#\s]", texts[path][front.end():], re.MULTILINE):
            errors.append(f"{path}: missing rule instructions")
        scope = re.findall(r"^alwaysApply: (true|false)$", metadata, re.MULTILINE)
        if scope != [str(name in GLOBALS).lower()]:
            errors.append(f"{path}: invalid alwaysApply")
        try:
            values = re.findall(r"^globs: (.+)$", metadata, re.MULTILINE)
            if len(values) != 1:
                raise ValueError
            globs = json.loads(values[0])
            if not isinstance(globs, list) or not globs or not all(isinstance(g, str) for g in globs):
                raise ValueError
        except ValueError:
            errors.append(f"{path}: expected a nonempty inline JSON array of globs")
            continue
        for glob in globs:
            if glob == "**/*" and name not in GLOBALS:
                errors.append(f"{path}: global glob on scoped rule")
            if glob not in GENERATED and not any(map(glob_pattern(glob).fullmatch, files)):
                errors.append(f"{path}: unmatched glob {glob}")


def check_skills(files, texts, errors):
    # The lock lists installed plugins. Local skills can exist outside the lock.
    installed = set(json.loads(texts["skills-lock.json"])["skills"])
    entries = {p for p in files if p.endswith("/SKILL.md") and "/skills/" in p}
    names = installed | {p.split("/")[-2] for p in entries}
    for name in sorted(names):
        shared = f".agents/skills/{name}/SKILL.md"
        canonical = texts.get(shared, "").partition("\n---\n")[0]
        # Only the original records model and modification date. Preserve
        # multiline descriptions and all other fields verbatim in both tools.
        discovery = re.sub(r"\nmetadata:\n  model: [^\n]+\n  last_modified: [^\n]+(?=\n|$)",
                           "", canonical)
        for tool in [".agents", ".cursor", ".claude"]:
            path = f"{tool}/skills/{name}/SKILL.md"
            header, _, body = texts.get(path, "").partition("\n---\n")
            if f"name: {name}" not in header.splitlines() or not body.strip():
                errors.append(f"{path}: missing skill or invalid entry point")
                continue
            expected = canonical if path == shared else discovery
            if tool == ".claude":
                expected += "\nuser-invocable: false"
            if header != expected or not re.search(r"^description: \S", header, re.MULTILINE):
                errors.append(f"{path}: discovery metadata differs from {shared}")
            targets = [target(path, url.split("#")[0]) for url in LINK.findall(body)
                       if ":" not in url and not url.startswith("#")]
            if path != shared and targets != [shared]:
                errors.append(f"{path}: expected a single link to {shared}")
            if path != shared and len(body.strip().splitlines()) != 1:
                errors.append(f"{path}: keep instructions in {shared}, use one line here")
            for dest in targets:
                if dest not in files:
                    errors.append(f"{path}: missing skill resource {dest}")


def check_workflows(texts, errors):
    # These steps use explicit one-line commands. A comment is not an invocation.
    for path, command in [(CI, "dart test test/documentation test/example"),
                          (CI, "python3 scripts/check_indexes.py"),
                          (CI, "python3 scripts/test_check_indexes.py"),
                          (RELEASE, "python3 scripts/check_indexes.py")]:
        if not re.search(r"^[ \t]+run: +" + re.escape(command) + r"[ \t]*$", texts.get(path, ""), re.MULTILINE):
            errors.append(f"{path}: missing active step: {command}")

    # SQL Server suites are executable examples in the testing guide.
    pattern = r"test/e2e/mssql_[\w]+_test\.dart"
    expected = set(re.findall(pattern, texts[CI]))
    described = set(re.findall(pattern, texts["doc/TESTING.md"]))
    for path in expected - described:
        errors.append(f"doc/TESTING.md: missing SQL Server suite {path}")


def check_ffi(texts, errors):
    # Collapse callback arguments before counting top-level C ABI parameters.
    rust = "\n".join(body for path, body in texts.items() if path.endswith(".rs"))
    rust = re.sub(r'extern "C" fn\([^()]*\)', "callback", rust)
    signatures = dict(re.findall(r'pub (?:unsafe )?extern "C" fn (\w+)\(([^()]*)\)', rust))
    for path, prefix in [("doc/API_SURFACE.md", r"^\| "), ("native/doc/ffi_api.md", r"^### ")]:
        for name, args in re.findall(prefix + r"`((?:odbc|otel)_\w+)\(([^()]*)\)", texts[path], re.MULTILINE):
            if name not in signatures:
                errors.append(f"{path}: no Rust declaration for {name}")
                continue
            if "..." in args or "…" in args:
                continue
            actual = len([a for a in signatures[name].split(",") if a.strip()])
            count = len([a for a in args.split(",") if a.strip()])
            if count != actual:
                errors.append(f"{path}: {name} documents {count} arguments, Rust declares {actual}")


def validate(files, texts):
    errors = []
    docs, links = check_links(files, texts, errors)
    check_routes(docs, links, errors)
    check_examples(files, docs, errors)
    check_rules(files, texts, errors)
    check_skills(files, texts, errors)
    check_workflows(texts, errors)
    check_ffi(texts, errors)
    return sorted(errors)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    search = parser.add_mutually_exclusive_group()
    search.add_argument("--example", help="Find runnable examples by task, filename or API")
    search.add_argument("--topic", help="Show matching implementation rows instead of auditing")
    args = parser.parse_args()
    if args.topic is not None or args.example is not None:
        query = (args.example or args.topic or "").strip()
        find, index = (lookup_example, EXAMPLES) if args.example is not None else (lookup, INDEX)
        matches = list(find(query)) if query else []
        if not matches:
            sys.exit(f"No matching route. See {index}")
        print(*matches, sep="\n")
        sys.exit(0)
    problems = validate(*collect())
    if problems:
        print(*problems, sep="\n", file=sys.stderr)
        sys.exit(1)
    print("Documentation indexes, rules, workflows and FFI summaries verified.")
