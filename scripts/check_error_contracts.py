"""Reject common diagnostic-loss patterns in hand-written runtime code."""

from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
RULES = {
    ".dart": {
        "empty or sentinel-only broad catch": re.compile(
            r"\b(?:on\s+(?:Object|Exception|FormatException)\s*(?:catch\s*\([^)]*\))?|catch\s*\([^)]*\))"
            r"\s*\{\s*(?:return\s+(?:null|false|true|0|-1)\s*;\s*)?\}"
        ),
    },
    ".rs": {
        "cancellation classification by message": re.compile(
            r'\b(?:msg|message|error|err|text)\s*(?:\.\s*(?:to_lowercase|to_string)\(\))?'
            r'\s*\.\s*contains\(\s*"[^"\n]*cancel', re.I
        ),
        "ignored transaction cleanup": re.compile(
            r"\blet\s+_\s*=\s*[^;{}]*?\.\s*(?:commit|rollback|set_autocommit|disconnect)"
            r"\s*\([^;{}]*?\)\s*;"
        ),
        "discarded cleanup error": re.compile(
            r"\.\s*(?:commit|rollback|set_autocommit|disconnect)\s*\([^;{}]*?\)"
            r"\s*\.\s*ok\s*\(\s*\)\s*;"
        ),
    },
}
TIMEOUT = re.compile(
    r"""\b(?:msg|message|error|err|text)\s*(?:\.\s*(?:to_lowercase|toLowerCase)\(\))?"""
    r"""\s*\.\s*contains\(\s*['"][^'"\n]*time(?:d?\s*out)""", re.I
)


def violations(source, suffix):
    # Keep physical line numbers. Comments inside a catch must not bypass it.
    code = re.sub(r"(?m)//[^\n]*|/\*[\s\S]*?\*/",
                  lambda m: " " + "\n" * m.group().count("\n"), source)
    for reason, pattern in RULES[suffix].items():
        for match in pattern.finditer(code):
            yield code.count("\n", 0, match.start()) + 1, reason
    for match in TIMEOUT.finditer(code):
        line = code.count("\n", 0, match.start()) + 1
        # Test assertions about diagnostic text are not runtime decisions.
        if not re.search(r"assert!\(\s*$", code[:match.start()]):
            yield line, "timeout classification by message"


def main():
    errors = []
    for folder, suffix in (("lib", ".dart"), ("native/odbc_engine/src", ".rs")):
        for path in sorted((ROOT / folder).rglob("*" + suffix)):
            if "tests" in path.parts or path.name.endswith((".g.dart", "tests.rs")):
                continue
            for line, reason in violations(path.read_text(encoding="utf-8"), suffix):
                errors.append(f"{path.relative_to(ROOT)}:{line}: {reason}")
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    print("Error propagation checks passed.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
