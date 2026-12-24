# Implementation index

Choose the symptom or API below. Each page links to source and focused tests.
Read the matching row first. Open a second page only if the call or data crosses
that boundary. For a known symbol, search these tables directly from the root.

```powershell
Select-String -Path doc/Features/*.md -SimpleMatch 'savepoint'
```

| Change | Entry points |
| --- | --- |
| [API and services](api.md) | Exports, DI, profiles, Result, events, telemetry |
| [Queries and parameters](queries.md) | Named SQL, NULL binding, prepared, DRT1, OUT, REF CURSOR |
| [Result decoding and streaming](results.md) | Rows, columnar, compression, MULT, batches, frame ownership |
| [Connections and workers](runtime.md) | DSN, pool, isolate, backpressure, timeout, diagnostics, replay |
| [Transactions](transactions.md) | Begin, savepoint, commit, rollback, XA, MSDTC, recovery |
| [Drivers and writes](drivers.md) | Plugins, dialect, catalog, capabilities, bulk insert, BCP |
| [FFI, build and validation](maintenance.md) | ABI, native assets, CI, examples, performance, release |

Run `dart test <test-file>` from the root for Dart. For Rust unit tests run
`cargo test -p odbc_engine --lib <filter>` from `native/` and check that
the expected tests ran. Integration targets and live prerequisites are in
[TESTING.md](../TESTING.md#test-scopes). A linked test is a starting point.

## Continuing work

[Issue #22 plan](PLANO_ISSUE_22.md) covers [large parameters](issue-22/parameters.md),
[SQL Unicode](issue-22/unicode.md) and [CLI bundles](issue-22/bundle.md).

Use the [backlog](PENDING_IMPLEMENTATIONS.md) only for open decisions or
external validation. Follow the relevant issue for an active task. On handoff
record the affected symbol, what changed, the last check and the next
unverified step there. Keep these maps current when files move.

## Release docs checklist

- Compare [README](../../README.md) with [pubspec.yaml](../../pubspec.yaml)
  and record user-visible changes in the [changelog](../../CHANGELOG.md).
- Update the affected contract, examples and tests in the route above.
  Run the [documentation and example checks](../TESTING.md#dart).
