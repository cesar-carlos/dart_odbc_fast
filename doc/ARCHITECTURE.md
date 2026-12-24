# `dart_odbc_fast` — Dart Layer Architecture

For one adjustment, use the [implementation index](Features/README.md).
This page describes how the Dart objects fit together. The
[native architecture](../native/odbc_engine/ARCHITECTURE.md) covers Rust.

## High-level layering

```mermaid
flowchart TD
  Caller["Package consumer"] --> API["IOdbcService or a narrow interface"]
  API --> Service["OdbcService and its delegates"]
  Service --> Contract["IOdbcRepository"]
  Contract --> Repo["OdbcRepositoryImpl and runners"]
  Repo --> Backend["OdbcBackend"]
  Backend --> Sync["NativeOdbcConnection"]
  Backend --> Async["AsyncNativeOdbcConnection"]
```

Arrows show a call through the service stack. The interfaces live in
[application services](../lib/application/services/) and
[domain repositories](../lib/domain/repositories/).
[ServiceLocator](../lib/core/di/service_locator.dart) wires the concrete
implementations. Domain types and errors stay independent of the backend.
For import boundaries, see [the architecture rule](../.cursor/rules/clean_architecture.mdc).

## Public API barrels

Package consumers have two deliberate entry points:

1. **`package:odbc_fast/odbc_fast.dart`** (recommended) — curated domain
   entities, `IOdbcService` + sub-interfaces, `ServiceLocator`, telemetry
   decorators, and stable helpers (`TypedColumnarResult`, `OdbcEvent`,
   `For` extensions).
2. **`package:odbc_fast/odbc_fast_native.dart`** (opt-in) — FFI connection
   types (`NativeOdbcConnection`, `AsyncNativeOdbcConnection`),
   `OdbcRepositoryImpl`, pool factory, `AsyncError`, and OpenTelemetry
   FFI. Prefer this only for demos/benchmarks or repository-level seams.

`lib/odbc_fast.dart` re-exports:

- **Domain entities** — `Connection`, `ConnectionOptions`, `QueryResult`
  (with optional `columnsMetadata`), `OdbcMetrics`, `PoolState`,
  `OdbcEvent` (sealed lifecycle events), `TypedColumnarResult`,
  `DartSideMetrics`.
- **Errors** — `OdbcError` sealed hierarchy.
- **Service contracts** — `IOdbcService` aggregate plus the five
  narrower sub-interfaces (`IQueryService`, `ITransactionService`,
  `IPoolService`, `IAdminService` and `IDialectService`).
- **Concrete service + DI** — `OdbcService`, `ServiceLocator`, opt-in
  `TelemetryOdbcServiceDecorator` / `TelemetryOdbcDecorators`.
- **Opt-in helpers** — `LazyString`, `toTypedColumnar`, the `For`
  extensions for `Connection`-based call sites.

Application code should depend on `IOdbcService` (or a narrower
sub-interface) via `ServiceLocator`. Reach for `odbc_fast_native.dart`
only when you must talk to FFI types or assemble `OdbcRepositoryImpl`
yourself. See [`example/README.md`](../example/README.md) and
[`API_SURFACE.md`](API_SURFACE.md) §7.1.

## Service locator wiring (sync vs async stack)

Both modes construct `OdbcService` over an `OdbcRepositoryImpl`.
[ServiceLocator.initialize](../lib/core/di/service_locator.dart) selects the
backend from the [resolved profile](../lib/core/di/resolved_odbc_usage_profile.dart)
and passes its recommended result encoding to the repository.
[Row-shaped queries](../lib/domain/entities/result_encoding.dart) always use row-major wire.

| Access | Sync mode | Async mode |
| --- | --- | --- |
| `service`, `repository` | Eager sync stack | Primary async stack |
| `syncService`, `nativeConnection`, `auditLogger` | Existing sync stack | Create the separate sync stack on first access |
| `asyncService`, `asyncNativeConnection`, `asyncAuditLogger` | Unavailable | Existing async stack |

The `service` getter selects the telemetry decorator when configured.
The explicit `syncService` and `asyncService` getters expose concrete services.
See [profile and DI tests](Features/api.md) for changes to those defaults.

## Sealed `OdbcBackend`

[OdbcBackend](../lib/infrastructure/native/odbc_backend.dart) has two
variants, `SyncBackend` and `AsyncBackend`. Runners select the typed connection
using exhaustive pattern matching, directly or through
[OdbcFfiDispatch](../lib/infrastructure/repositories/runners/odbc_ffi_dispatch.dart).
A new backend must cover both dispatch points and lifecycle operations.

## Sub-interfaces of `IOdbcService`

[IOdbcService](../lib/application/services/i_odbc_service.dart) combines
five interfaces. [OdbcService](../lib/application/services/odbc_service.dart)
forwards operations to capability-specific delegates.

| Contract | Access through the locator | Examples |
| --- | --- | --- |
| [IQueryService](../lib/application/services/i_query_service.dart) | `queryService` | Parameterized queries, streaming, columnar reads |
| [ITransactionService](../lib/application/services/i_transaction_service.dart) | `transactionService` | Begin, commit, rollback, `runInTransaction` |
| [IPoolService](../lib/application/services/i_pool_service.dart) | `poolService` | Checkout, return, resize |
| [IAdminService](../lib/application/services/i_admin_service.dart) | `adminService` | Lifecycle, metrics, events |
| [IDialectService](../lib/application/services/i_dialect_service.dart) | `service` | UPSERT, RETURNING, session initialization |

Use the aggregate `service` for `prepare`, `executePreparedParamValues` and
`runInXaTransaction`. The four narrow
getters preserve instrumentation through capability decorators. The
[connection overloads](../lib/application/services/i_query_service.dart)
accept a `Connection` for `executeQueryFor`. The [typed parameter extensions](../lib/application/services/i_query_service_extensions.dart)
convert Dart objects to bound values.

## Repository runners

[OdbcRepositoryImpl](../lib/infrastructure/repositories/odbc_repository_impl.dart)
composes the runners and supplies shared
[repository state](../lib/infrastructure/repositories/repository_state.dart),
dispatch and parsing helpers. Start at the runner for the affected operation.

- [`OdbcConnectionRunner`](../lib/infrastructure/repositories/runners/odbc_connection_runner.dart)
  — connect, disconnect, validate, driver capabilities.
- [`OdbcQueryRunner`](../lib/infrastructure/repositories/runners/odbc_query_runner.dart)
  / [`OdbcQuerySyncRunner`](../lib/infrastructure/repositories/runners/odbc_query_sync_runner.dart)
  — execute, columnar execute, named params.
- [`OdbcQueryPreparedRunner`](../lib/infrastructure/repositories/runners/odbc_query_prepared_runner.dart)
  — prepare, execute prepared, statement cache.
- [`OdbcQueryMultiRunner`](../lib/infrastructure/repositories/runners/odbc_query_multi_runner.dart)
  — multi-result execute paths.
- [`OdbcStreamRunner`](../lib/infrastructure/repositories/runners/odbc_stream_runner.dart)
  — `streamQuery*`, coalesced `streamQueryMulti`, and bounded-batch
  `streamQueryMultiBatches`; uses
  [`StreamCapabilityPolicy`](../lib/infrastructure/repositories/runners/stream_capability_policy.dart)
  and [`StreamChunkDecoder`](../lib/infrastructure/repositories/runners/stream_chunk_decoder.dart).
- [`OdbcTransactionRunner`](../lib/infrastructure/repositories/runners/odbc_transaction_runner.dart)
  — transactions, savepoints, XA.
- [`OdbcPoolRunner`](../lib/infrastructure/repositories/runners/odbc_pool_runner.dart)
  — pool create/resize/health/checkout.
- [`OdbcAdminRunner`](../lib/infrastructure/repositories/runners/odbc_admin_runner.dart)
  — initialize, version, metrics, event bus.
- [`OdbcCatalogRunner`](../lib/infrastructure/repositories/runners/odbc_catalog_runner.dart)
  — `catalogTables`, `catalogColumns`, `catalogTypeInfo`,
  `catalogPrimaryKeys`, `catalogForeignKeys`, `catalogIndexes`.
- [`OdbcBulkRunner`](../lib/infrastructure/repositories/runners/odbc_bulk_runner.dart)
  — `bulkInsert`, `bulkInsertParallel` (with single-connection fallback when
  `parallelism <= 1`).

Shared helpers: [`OdbcFfiDispatch`](../lib/infrastructure/repositories/runners/odbc_ffi_dispatch.dart),
[`OdbcResultParser`](../lib/infrastructure/repositories/runners/odbc_result_parser.dart).

### Transaction completion and pool return

During begin, savepoint or completion, the connection is reserved. Native
completion status `2` keeps the handle for a later retry. Status `0` or `1`
consumes it. A consumed handle alone cannot confirm the database outcome.
Missing status is unknown. See the [transaction tests](Features/transactions.md)
for operation blocking, recovery and callback failures.

Pool checkout and resize use separate reservations. A checkout from an older
pool cannot be published under its replacement. Failed checkin cleanup
discards the physical connection. See [pool lifecycle tests](Features/runtime.md).

## Event bus pipeline

The repository broadcasts events through `_emit`.
[OdbcAdminService](../lib/application/services/odbc_admin_service.dart)
subscribes to the repository stream and republishes it through `OdbcService`.

`IAdminService.events` is a broadcast `Stream<OdbcEvent>`. The
repository emits events at five points (today):

- `ConnectionLost` — `_withReconnect` detected a dropped connection.
- `AutoReconnectAttempted` — `_withReconnect` retried.
- `WorkerRecovered` — async worker pool recovered from a crash.
- `PoolResize` — `poolSetSize` changed pool capacity.
- `SlowQueryDetected` — query crossed `ConnectionOptions.slowQueryThreshold`
  (emitted from the repository when the threshold is configured).

Listeners do not back-pressure emission — they're observability
signals. The surface is sealed so adding a new event variant is a
deliberate, additive change.

## Related documents

- [Service and event tests](Features/api.md)
- [`doc/README.md`](README.md) — documentation index.
- [`native/odbc_engine/ARCHITECTURE.md`](../native/odbc_engine/ARCHITECTURE.md)
  — Rust engine (workers, FFI, protocol, drivers).
- [`native/doc/ffi_api.md`](../native/doc/ffi_api.md) — exported FFI
  surface.
- [`native/doc/async_api_guide.md`](../native/doc/async_api_guide.md) —
  worker pool + recovery flow.
- [`native/doc/profile_selection_guide.md`](../native/doc/profile_selection_guide.md)
  — `OdbcUsageProfile` decision tree.
- [`CHANGELOG.md`](../CHANGELOG.md) — release notes per PR.
