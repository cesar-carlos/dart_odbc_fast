"""Regression probes for the repository index checker, without editing the checkout."""

import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

from check_indexes import collect, lookup, lookup_example, validate


class IndexContracts(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.files, cls.texts = collect()

    def test_repository(self):
        self.assertEqual([], validate(self.files, self.texts))

    def test_topic_returns_source_and_regression_without_history(self):
        result = "\n".join(lookup("Dart RUN"))
        self.assertIn("lib/infrastructure/native/bindings/library_loader.dart", result)
        self.assertIn("test/integration/cli_bundle_test.dart", result)
        self.assertNotIn("PLANO_ISSUE", result)
        self.assertFalse(list(lookup("missing-topic-512")))

    def test_example_lookup_is_focused_and_case_insensitive(self):
        for term in ["SavePoint", "rollbackToSavepoint", "savepoint_demo.dart"]:
            with self.subTest(term=term):
                row, = lookup_example(term)
                self.assertTrue(row.startswith("example/savepoint_demo.dart "))
        self.assertFalse(list(lookup_example("unknown-example-512")))

    def test_example_index_rejects_duplicate_and_unlisted_programs(self):
        path = "example/README.md"
        body = self.texts[path]
        row = next(line for line in body.splitlines() if "](savepoint_demo.dart)" in line)
        for replacement, expected in [("", "missing example row"), (row + "\n" + row, "duplicate")]:
            with self.subTest(expected=expected):
                errors = validate(self.files, {**self.texts, path: body.replace(row, replacement)})
                self.assertIn(expected, "\n".join(errors))
        errors = validate(self.files | {"example/new/demo.dart"}, self.texts)
        self.assertIn("missing example row for example/new/demo.dart", "\n".join(errors))

    def test_rejects_empty_guidance_even_when_globs_still_match(self):
        for name in ("error_handling", "rust_ffi", "testing"):
            path = f".cursor/rules/{name}.mdc"
            header = self.texts[path].split("\n---\n", 1)[0]
            texts = {**self.texts, path: header + "\n---\n\n# Heading only\n"}
            with self.subTest(path=path):
                self.assertIn(f"{path}: missing rule instructions", validate(self.files, texts))

    def test_detects_invalid_references(self):
        guide = "doc/Features/maintenance.md"
        index = ".cursor/rules/rules_index.mdc"
        cases = [
            (guide, "#ffi-bindings", "#unknown-heading", "unknown-heading"),
            (".claude/CLAUDE.md", "../AGENTS.md", "../MISSING.md", "MISSING.md"),
            (index, "](README.md)", "](MISSING.md)", "MISSING.md"),
            (index, "`rust_style.mdc`", "`ghost.mdc`, `rust_style.mdc`", "ghost.mdc"),
            (".cursor/rules/clean_architecture.mdc", "lib/**/*.dart",
             "absent/**/*.dart", "absent/**/*.dart"),
            (guide, "../../test/infrastructure/native/bindings/library_loader_test.dart",
             "../../lib/odbc_fast.dart", "focused check"),
            (guide, "../../hook/build.dart", "../../hook/MISSING.dart", "MISSING.dart"),
            (".github/workflows/ci.yml", "run: dart test test/documentation test/example",
             "run: echo disabled # dart test test/documentation test/example", "dart test"),
            (".github/workflows/release.yml", "run: python3 scripts/check_indexes.py",
             "# run: python3 scripts/check_indexes.py", "check_indexes.py"),
            (".cursor/skills/dart-build-cli-app/SKILL.md", "dart-build-cli-app/SKILL.md",
             "dart-add-unit-test/SKILL.md", "expected a single link"),
            (".agents/skills/dart-build-cli-app/SKILL.md", "references/aot_sdk_discovery.md",
             "references/removed.md", "missing skill resource"),
            (".cursor/rules/clean_architecture.mdc", "alwaysApply: false",
             "alwaysApply: true", "invalid alwaysApply"),
            ("doc/TESTING.md", "test/e2e/mssql_native_types_test.dart", "", "missing SQL Server"),
            (".claude/skills/dart-build-cli-app/SKILL.md", "description: ", "title: ",
             "discovery metadata"),
            (".claude/skills/dart-add-unit-test/SKILL.md", "user-invocable: false",
             "user-invocable: true", "discovery metadata"),
            (".cursor/skills/dart-use-pattern-matching/SKILL.md", "sealed classes",
             "other classes", "discovery metadata"),
            (".cursor/skills/dart-add-unit-test/SKILL.md", "Resolve resources there.",
             "Resolve resources there.\nCopied instructions.", "keep instructions"),
            ("doc/API_SURFACE.md", "odbc_get_version(buffer, buffer_len, out_written)",
             "odbc_get_version(buffer, buffer_len)", "odbc_get_version"),
        ]
        for path, before, after, expected in cases:
            with self.subTest(path=path, change=after):
                self.assertIn(before, self.texts[path])
                texts = {**self.texts, path: self.texts[path].replace(before, after)}
                self.assertIn(expected, "\n".join(validate(self.files, texts)))

    def test_ignores_generated_docs_but_reads_agent_entry_points(self):
        with TemporaryDirectory() as tmp, patch("check_indexes.ROOT", Path(tmp)):
            for folder in ["doc/api", "native/target", ".tmp", ".dart_tool", "build", ".claude"]:
                directory = Path(tmp) / folder
                directory.mkdir(parents=True)
                (directory / "guide.md").write_text("[missing](missing.md)", encoding="utf-8")
            files, _ = collect()
            self.assertEqual({".claude/guide.md"}, files)

    def test_detects_orphans_and_disconnected_cycles(self):
        for path in ["doc/Features/orphan.md", "doc/Features/topic/orphan.md",
                     ".cursor/rules/orphan.mdc"]:
            with self.subTest(path=path):
                texts = {**self.texts, path: "[self](orphan.md)"}
                errors = validate(self.files | {path}, texts)
                self.assertIn(path, "\n".join(errors))


if __name__ == "__main__":
    unittest.main()
