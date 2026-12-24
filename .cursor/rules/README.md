# Maintaining repository rules

[The index](rules_index.mdc) owns the global guardrails, selection table and
file boundaries. Edit the rule for the affected concern. Keep package deltas
in `project_specifics.mdc` and suppression policy in `error_handling.mdc`.
Keep examples short, in ASCII, and consistent with source, manifests and CI.

Only the index, general rules and error policy are always on. Use
`alwaysApply: false` and narrow `globs` for specialized rules. Record behavior
triggers in the index for files outside those globs and tools without automatic
attachment. Other agent entry points link here or to the corresponding owner.

When changing rules, check frontmatter, paths, ownership, references and
coverage for affected files. Review the diff and run `git diff --check`.
For documentation checks see [TESTING.md](../../doc/TESTING.md#dart).
Rule-only edits do not require a native or Dart rebuild.
