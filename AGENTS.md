# dart_odbc_fast

1. Start with [.cursor/rules/rules_index.mdc](.cursor/rules/rules_index.mdc).
   Apply the global rules once and select the rules for the change.
2. For implementation work, pick one route in [doc/Features/README.md](doc/Features/README.md).
   For a known topic, `Select-String -Path doc/Features/*.md -SimpleMatch "savepoint"`
   finds the row directly. Start with its source and test. Expand only when
   the change crosses a boundary or the evidence points there.
3. For an existing task, resume from its issue or the matching
   [backlog section](doc/Features/PENDING_IMPLEMENTATIONS.md).

This file is an index. Maintain engineering rules in [.cursor/rules/](.cursor/rules/README.md).
