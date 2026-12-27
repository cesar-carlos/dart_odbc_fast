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

Edit skills under `.agents/skills/`. Cursor and Claude keep the same name and
description, including multiline conditions. Keep model and date only in
the original. Retain Claude's `user-invocable: false`. Use one line to
delegate to the shared skill and resolve resources there.

## Measuring context

For rule edits run [the token benchmark](../../benchmarks/agent_context.py)
from the root with Python and optional `tiktoken==0.14.0`. Compare against
the commit before editing. To repeat the original 47-task comparison run

```sh
python benchmarks/agent_context.py 561e3e7 --common-with f382442
```

This holds rule selection, sources, focused checks and guide rows fixed.
It counts each selected file once. Agents may read fewer sections or
add behavior-specific rules. These counts exclude conversation overhead.

## Review

When changing rules, check frontmatter, paths, ownership, references and
coverage for affected files. Review the diff and run `git diff --check`.
For documentation checks see [TESTING.md](../../doc/TESTING.md#dart).
Rule-only edits do not require a native or Dart rebuild.
