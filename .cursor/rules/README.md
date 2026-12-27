# Maintaining repository rules

[The index](rules_index.mdc) owns the global guardrails, selection table and
file boundaries. Edit the rule for the affected concern. Keep package deltas
in `project_specifics.mdc` and suppression policy in `error_handling.mdc`.
Keep examples short, in ASCII, and consistent with source, manifests and CI.

Only the index, general rules and error policy are always on. Use
`alwaysApply: false` and narrow `globs` for specialized rules. Record behavior
triggers in the index for files outside those globs and tools without automatic
attachment. Other agent entry points link here or to the corresponding owner.

## Index validation

Run from the root with Python 3.10+ before committing route or rule changes.

```sh
python scripts/check_indexes.py
python scripts/test_check_indexes.py
```

The checker follows local Markdown links and headings, including the agent
entry points and nested guides. Use inline links for routing. Each route
needs a source and a focused check. Keep rule globs on one line as a JSON
array. Use `*` within a path segment and `**/` for nested directories.
Only generated paths may match nothing on a clean checkout. The checker also
compares complete FFI argument counts with Rust declarations and checks that
the SQL Server suites in CI appear in the testing guide. It skips abbreviated
signatures. Use the ABI tests for types, layout and behavior.

Edit skill bodies under `.agents/skills/`. Cursor and Claude preserve their
discovery metadata and delegate to the matching shared skill. Keep the
relative references in that directory. Load only the selected skill.

When changing rules, check frontmatter, paths, ownership, references and
coverage for affected files. Review the diff and run `git diff --check`.
For documentation checks see [TESTING.md](../../doc/TESTING.md#dart).
Rule-only edits do not require a native or Dart rebuild.
