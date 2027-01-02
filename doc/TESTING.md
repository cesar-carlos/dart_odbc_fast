# Test Policy and Coverage Guide

Build prerequisites live in [BUILD.md](BUILD.md); executable CI commands live
in [ci.yml](../.github/workflows/ci.yml).

This document describes the test strategy, how to run each scope, CI boundaries, and the regression contract for a confirmed bug. Coverage snapshots are marked with their measurement date and are not authoritative for the current release — re-run `cargo tarpaulin` to get current numbers.

## Bug fixes

Follow the [regression policy](../.cursor/rules/testing.mdc) for confirmed bugs.

Dart tests live under `test/` and mirror the production path. Native tests follow [`.cursor/rules/rust_testing.mdc`](../.cursor/rules/rust_testing.mdc).

---

## Documentation indexes

Run `python scripts/check_indexes.py` from the checkout before editing a route
or publishing a tag. The [rule maintenance guide](../.cursor/rules/README.md)
describes the checks and fixtures. CI runs them before compiling Rust.

## Issue 22 regressions

The CLI suite also checks `dart run` in a separate app using the dependency
cache. SQL Server coverage includes the `nativeTypes` opt-in and runs the
row reader and both columnar examples against the same nullable FLOAT input.
The [CI matrix](../.github/workflows/ci.yml) owns the expected case counts.

Build the engine from the checkout with
`cargo build --release --locked --manifest-path native/Cargo.toml`.
Run `dart pub get` before the offline CLI consumer test. Unset
`ODBC_FAST_NATIVE_LIBRARY` and set `ODBC_TEST_CLI_BUNDLE=1` for the
following checks on Windows and Linux.

```sh
dart test test/hook test/infrastructure/native/bindings/library_loader_test.dart
dart test test/integration/cli_bundle_test.dart -r expanded
dart test test/infrastructure/native/protocol/param_value_test.dart
```

For the SQL Server Dart suites and the native batch test set `ENABLE_E2E_TESTS=1`,
`ODBC_REQUIRED_TEST_DB=sqlServer`, a private `ODBC_TEST_DSN` identifying
the disposable test database and `ODBC_FAST_NATIVE_LIBRARY` pointing to the
fresh release file. Run on Linux once per driver (17 and 18) and repeat
with `--no-default-features --features observability,block-cursor-fetch`
on both the Cargo build and the Cargo test command before `--test`.
A skipped case is a validation gap.

```sh
dart test -j 1 -r expanded test/e2e/mssql_large_parameters_test.dart test/e2e/mssql_unicode_sql_test.dart test/e2e/mssql_native_types_test.dart test/e2e/mssql_examples_test.dart
cargo test --manifest-path native/Cargo.toml --locked -p odbc_engine --features test-helpers --test e2e_statement_reuse_test should_preserve_large_sql_server_text_when_executing_parameter_batches -- --exact
```

For the Linux control run both builds with `ODBC_REQUIRED_TEST_DB=sqlite` and an in-memory
SQLite3 ODBC DSN and run `dart test test/e2e/sqlite_unicode_sql_test.dart`.
See [the evidence table](Features/PLANO_ISSUE_22.md) for tested versions and results.

## Test scopes

### Dart

| Scope                 | Path                                        | Notes                                                                                                           |
| --------------------- | ------------------------------------------- | --------------------------------------------------------------------------------------------------------------- |
| Unit — domain         | `test/domain/`                              | Pure business rules; no native library required.                                                                |
| Unit — application    | `test/application/`                         | Use-case orchestration; mocked boundaries.                                                                      |
| Unit — infrastructure | `test/infrastructure/`                      | Protocol codecs, parsers and native wrappers; some cases need a built library.                                                               |
| Documentation         | `test/documentation/`                       | DSN-free drift checks for docs, feature flags and stale wording.                                                |
| Examples              | `test/example/`                             | DSN-free smoke tests for opt-in examples.                                                                       |
| Helpers               | `test/helpers/database_detection_test.dart` | Driver detection heuristics.                                                                                    |
| Integration           | `test/integration/`                         | Mixed local/native and live-DSN tests. T-SQL pool tests expect SQL Server.                                      |
| E2E — directed OUT    | `test/e2e/`                                 | Host with real ODBC driver required; use the canonical opt-in flags below.                                     |
| Slow / stress         | `test/stress/`                              | Run with `RUN_SKIPPED_TESTS=1`.                                                                                 |

Run unit scopes:

```powershell
dart test test/application test/domain test/infrastructure test/helpers/database_detection_test.dart
```

Run the DSN-free documentation/example contract checks:

```powershell
python scripts/validate_all.py --docs-examples-only
```

Discover all Dart tests (includes integration and E2E files; individual tests
use their own prerequisites and opt-in gates). Use the explicit unit scopes
above for a predictable non-live run:

```bash
dart test
```

Run with slow / stress tests included:

```powershell
$env:RUN_SKIPPED_TESTS = '1'; dart test
```

Accepted values: `1`, `true`, `yes`.

### Rust

| Scope                                               | Command                                         | Notes                                                         |
| --------------------------------------------------- | ----------------------------------------------- | ------------------------------------------------------------- |
| Lib unit tests                                      | `cargo test --lib`                              | No live DB required.                                          |
| All tests (lib + integration, skipping `#[ignore]`) | `cargo test --workspace`                        | Uses `.cargo/config.toml` `RUST_TEST_THREADS=1`.              |
| Integration (requires `ODBC_TEST_DSN`)              | `cargo test -p odbc_engine --features test-helpers,ffi-tests -- --include-ignored --test-threads=1`                  | Gates on `ENABLE_E2E_TESTS=1`.                                |
| Slow E2E stress                                     | Same as above + `ENABLE_SLOW_E2E_TESTS=1`       | Pool stress, 50 k-row streaming, BCP 100 k.                   |
| XA / MSDTC smoke                                    | `cargo test ... --features xa-dtc -- --ignored` | Requires Windows + `ENABLE_MSDTC_XA_TESTS=1` + MSDTC running. |

From `native/`:

```bash
cargo test --workspace -- --test-threads=1
```

### Docker E2E (no host drivers required)

See [`doc/development/docker-test-stack.md`](development/docker-test-stack.md) for the full Docker-based workflow.

Quick start (PostgreSQL):

```powershell
pwsh scripts/docker_e2e.ps1
```

### SQL Anywhere read checks

External Windows x64 integration evidence, SQL Anywhere 16.0.0.2043.
Keep the Dart package and native library versions together. The rows
below describe separate runs on disposable databases.

| Version | Observed scope |
| --- | --- |
| 5.3.1 | A restricted reader returned 2,501 ordered keys in pages of 1,000 or 250. Each read transaction ended in rollback. |
| 5.3.2 | A Release consumer matched 3,472 unique reads to rollbacks across eight rounds. Application permission checks and host contention affected timing. |
| 5.3.3 | Four consumer checks covered `TOP … START AT`, ordered paging of 2,501 synthetic records at both sizes, live streaming and cancellation. |

For a new driver build, record the DBMS, driver and native library
versions. Compare every key and exact decimal total on a stable source.
Check empty and exact-page boundaries, cancellation and resource cleanup.
A caller must pin the connection for a local transaction and serialize
access until completion. Separate reads can observe different snapshots.
Keep cross-request authorization and session recovery in the application.

The 5.3.3 consumer checks leave the full paginated application comparison
and other driver versions open. They do not certify SQL Anywhere writes,
savepoints or XA. See the [capability matrix](CAPABILITIES_v3.md#sql-anywhere-read-evidence)
and [driver validation backlog](Features/PENDING_IMPLEMENTATIONS.md#11-certificação-com-drivers-reais).

### Prepared description

Use a new disposable PostgreSQL database with Unicode psqlODBC. Set
`ENABLE_E2E_TESTS=1`, `ODBC_DESCRIBE_TEST_DSN` and `ODBC_FAST_NATIVE_LIBRARY`
in the process environment. Run `dart test test/e2e/postgres_description_test.dart`
with `ODBC_DESCRIBE_EXPECT=current` for the new engine and repeat with
`legacy` and the 5.1.2 library. Set `unsupported` to check an ANSI driver
against the new engine. Both transports must leave the session marker
unset. With statement logging enabled, the marker SELECT may appear in
a parse event only. The separate verification SELECT runs normally.

---

## CI scope

The [CI workflow](../.github/workflows/ci.yml) owns commands and flags. Its
`test` job runs documentation checks, Rust feature builds, Dart tests and
CLI regressions without a DSN. The `sql-server-inputs` jobs provision a
disposable SQL Server and a SQLite control. The `windows-native` job
verifies the Windows build and consumer tests. Loom models run separately.

The `coverage` job runs on pull requests and pushes to the tracked branches.
Each surface must cover **more than 90%** of executable lines and at least
**95%** of changed executable lines. The local check compares unrounded
counts. The `coverage-reports` artifact contains both LCOV files. Pushes
also upload the `dart` and `rust` flags to Codecov using `CODECOV_TOKEN`.

The [collector](../scripts/collect_coverage.sh) runs offline suites and
isolated PostgreSQL, SQL Server, MySQL, Oracle and SQLite scenarios.
Each driver must pass Rust connection, query and table lifecycle checks
and Dart checks for sync and async queries, auditing and capabilities.
The XA suites require actual two-phase commits on PostgreSQL, MySQL and Oracle.
The Oracle suite also checks both REF CURSOR results in procedure order. The
[gate](../scripts/coverage_gate.py) checks execution evidence before merging
hits by file and line. Dart measures `lib/` except generated bindings. Rust
uses Tarpaulin's LLVM executable lines under `native/odbc_engine/src/` and
adds hits from the instrumented shared library loaded by Dart. A line
exercised by multiple tests counts once. These results describe the Linux
build and selected features. Platform-specific drivers need separate checks.

Additional workflows:

- [Release](../.github/workflows/release.yml) validates the tag and indexes
  before building both binaries. [Publication](../.github/workflows/publish.yml)
  waits for the release assets.
- [Docker stack](../.github/workflows/e2e_docker_stack.yml) and
  [multi-DB](../.github/workflows/e2e_multidb.yml) use path filters or
  manual dispatch. Check the workflow for the paths that trigger a run.
- [Windows XA](../.github/workflows/windows_xa_dtc_build.yml) is a manual
  compile and test check without a live MSDTC coordinator.

## Reproducing coverage locally

For the CI measurement use a clean Linux checkout without a local `.env`.
Use the pinned Rust toolchain with `llvm-tools-preview`, Tarpaulin 0.39.0,
the stable Dart SDK and the ODBC drivers in [CI](../.github/workflows/ci.yml).
Use **disposable** databases. Tests create and drop objects. Configure
`ODBC_COVERAGE_POSTGRES` (Unicode psqlODBC with prepared transactions enabled),
`ODBC_COVERAGE_MSSQL` (Microsoft ODBC Driver), `ODBC_COVERAGE_MYSQL` (MySQL
Connector/ODBC Unicode with XA recovery privileges) and `ODBC_COVERAGE_ORACLE`
(Instant Client ODBC with DBMS_XA, pending transaction views and package creation).
Include the driver names shown in CI in the connection strings so the engine
selects the matching dialect. SQLite uses an in-memory database. A C compiler
builds the lookup-only legacy library fixture.
Run `bash scripts/collect_coverage.sh`. Set `COVERAGE_BASE` to the full
comparison commit SHA to check a patch. Reports are written to
`coverage/lcov.info` and `native/coverage/lcov.info`.

To check the offline Dart coverage phase on a development machine, build
the native library, run `dart pub get` and then run
`python scripts/coverage_dart.py --preflight` from the repository root.
Use a clean checkout without a local `.env`. This optional check requires
no databases. It discards its temporary data and never uploads coverage.

The [offline runner](../scripts/coverage_dart.py) reports progress every
30 seconds by group. If neither completed tests nor coverage files advance
for 120 seconds, or the local Dart VM closes its WebSocket handshake
while loading a suite, the runner discards that group's Dart and FFI data
and tries it once with a single worker. A test failure, crash, incomplete
report, second stall or ten-minute deadline fails the run. Live database
suites run once. CI caches Rust build dependencies and generates both
coverage reports from the checked-out commit.

For a Rust-only diagnostic report with a different scope:

```powershell
# from repo root
cd native\odbc_engine
cargo test --lib --tests --no-fail-fast --all-features -- --test-threads=1
cargo clippy --all-targets --all-features -- -D warnings
cargo tarpaulin --tests --lib `
  --out Stdout --out Html `
  --output-dir ..\..\coverage `
  --skip-clean --timeout 600 -- --test-threads=1
```

Open `coverage/tarpaulin-report.html` for the file-level drill-down.

Equivalent wrapper (from repo root, writes under `native/coverage/`): `python native/odbc_engine/scripts/run_coverage.py` (use `--lib-only` for a faster run that omits integration tests and matches the historical lib-only metric).

---

## Coverage snapshot (v2.0.0 baseline — historical)

> **Note:** This snapshot was measured at v2.0.0 with no live ODBC database. Numbers have changed since then as new modules were added (XA, multi-stream, directed params, Oracle ref cursor, etc.). Re-run `cargo tarpaulin` to get current figures.

| Metric (v2.0.0)          | Value                                            |
| ------------------------ | ------------------------------------------------ |
| Overall line coverage    | 41.64% (2 201 / 5 286 lines)                     |
| Unit tests passed        | 766 / 766                                        |
| Integration tests passed | 314 / 314 (16 ignored — require `ODBC_TEST_DSN`) |
| Regression tests passed  | 23 / 23                                          |
| Clippy strict            | 0 warnings                                       |

**Why coverage was low:** Several FFI, catalog, streaming and BCP paths need a
live ODBC driver. Measure coverage with the intended driver matrix rather than
inferring a current percentage from this historical run.

---

## Canonical opt-in environment variables

| Variable                       | Scope       | Purpose                                                      |
| ------------------------------ | ----------- | ------------------------------------------------------------ |
| `ENABLE_E2E_TESTS`             | Rust        | Enables integration tests that hit a real ODBC DSN.          |
| `ODBC_TEST_DSN`                | Rust + Dart | Full DSN string for the primary test database.               |
| `ODBC_DSN`                     | Dart        | Alternative env var for pool integration tests.              |
| `RUN_SKIPPED_TESTS`            | Dart        | `1`/`true`/`yes` — include slow/stress tests.                |
| `RUN_PERF_TESTS`               | Dart        | `1`/`true`/`yes` — benchmark-style tests with runtime-sensitive expectations (`test/performance/`). |
| `ENABLE_SLOW_E2E_TESTS`        | Rust        | `1` — include stress/benchmark E2E tests.                    |
| `ENABLE_MSDTC_XA_TESTS`        | Rust        | `1` — include MSDTC XA smoke tests (Windows, MSDTC running). |
| `E2E_PG_DIRECTED_OUT`          | Dart        | `1` — PostgreSQL directed `OUT` E2E test.                    |
| `E2E_MSSQL_DIRECTED_OUT`       | Dart        | `1` — SQL Server scalar directed `OUT` E2E test.              |
| `E2E_MSSQL_DIRECTED_OUT_MULTI` | Dart        | `1` — SQL Server DRT1 + multi-result E2E test.               |
| `E2E_ORACLE_REFCURSOR`         | Rust        | `1` — Oracle ref cursor E2E test.                            |
| `ODBC_EXAMPLE_DISABLE_DSN`     | Examples    | `1` — force examples to skip DB work for DSN-free smoke runs. |
| `ODBC_BULK_DATABASE`           | Examples    | Exact SQL Server test catalog required for [scratch writes](../example/README.md#writes-and-transactions). |

Other docs and runbooks may link to this table, but this section owns the
canonical spelling and opt-in meaning for live-driver flags.

---

## Related documentation

- Build instructions: [`BUILD.md`](BUILD.md)
- Docker test stack: [`development/docker-test-stack.md`](development/docker-test-stack.md)
- MSDTC runbook: [`development/msdtc-recovery.md`](development/msdtc-recovery.md)
- Pending test work: [`Features/PENDING_IMPLEMENTATIONS.md`](Features/PENDING_IMPLEMENTATIONS.md)

## Dart hot-path comparison

Historical benchmark methodology and results are maintained in
[Performance: Dart hot-path comparison](PERFORMANCE.md#dart-hot-path-comparison).
These snapshots do not establish the current test count or live-driver coverage.
