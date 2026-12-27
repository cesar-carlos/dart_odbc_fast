# Examples

From the package root, search by task, API or filename. Run the returned
path with `dart run`. Try the first query to check your connection.

```sh
python scripts/check_indexes.py --example savepoint
dart run example/quick_start_balanced_demo.dart
```

Use `odbc_fast.dart` for Result services. Direct native examples import
`odbc_fast_native.dart` and check return codes. [Shared setup](common.dart)
loads `ODBC_TEST_DSN` or `ODBC_DSN` from the environment or `.env`,
reports failures and cleans up. Missing DSNs skip database work.
`ODBC_EXAMPLE_DISABLE_DSN=1` forces this even with a local `.env`.
Set other options in the shell. Use trusted, read-only query overrides and
adapt literal SELECTs to your driver.

## Queries and streams

| Task | API and options |
| --- | --- |
| [First query](quick_start_balanced_demo.dart) | `balanced`, `ParamValueInt32`, scalar result |
| [Repeated SQL](named_parameters_demo.dart) | `executeQueryNamed`, `streamQueryNamed`, prepare once, bind and close |
| [Read by name](query_result_access_demo.dart) | `result.reader()`, `nativeTypes`, nullable numeric scores |
| [Scan rows](streaming_demo.dart) | `streamQueryFor`, `ODBC_STREAM_QUERY`, `--profile` for preset encoding |
| [Small numeric result](typed_columnar_demo.dart) | `executeQueryColumnarParamValues`, sum typed arrays |
| [Large numeric scan](stream_query_columnar_demo.dart) | `streamQueryColumnarFor`, reuse the sum per batch |
| [Small multi-result](multi_result_demo.dart) | Buffered or `streamQueryMultiParamValues` coalescing each cursor |
| [Large multi-result](multi_result_batches_demo.dart) | `streamQueryMultiBatches`, continuations and affected rows |
| [IN, OUT and INOUT](output_param_directions_demo.dart) | DRT1 encoding offline, live directed input |
| [Oracle REF CURSOR](oracle_ref_cursor_demo.dart) | Oracle DSN and `ODBC_ORACLE_REFCURSOR_CALL` with one `?` |

Await consumers inside `await for`. Retaining views keeps their buffers alive.
Both columnar examples use `nativeTypes: true` for FLOAT and expect a FLOAT or
integer `score` in `ODBC_COLUMNAR_QUERY`. Use `--profile` with `ODBC_PERF_PROFILE` (balanced,
balancedServer or highThroughput) and `ODBC_PERF_QUERY` to select row or
columnar streaming explicitly. Multi-result samples need multi-statement support.

## Connections and workers

| Task | API and options |
| --- | --- |
| [Connection strings](connection_string_builder_demo.dart) | Seven builders, offline |
| [Dialect SQL](driver_features_demo.dart) | Native UPSERT, RETURNING and session SQL, no DSN |
| [Pool and statement settings](pool_with_options_demo.dart) | Native `PoolOptions` support and cache limits, no DSN |
| [DBMS and schema](catalog_reflection_demo.dart) | `--info` for driver capabilities only, `ODBC_EXAMPLE_TABLE` for keys and indexes |
| [Concurrent queries](high_concurrency_pool_demo.dart) | Bounded pool checkouts, one connection per active task |
| [Native async polling](execute_async_demo.dart) | `executeAsync` and `streamAsync` |
| [Backpressure](backpressure_modes_demo.dart) | Native `failFast`, `waitForSlot` and worker recovery |
| [DLL or .so discovery](native_assets_resolution_demo.dart) | Native assets, `dart run` and CLI bundles, no DSN |

## Writes and transactions

| Task | API and options |
| --- | --- |
| [SQL Server bulk insert](bulk_insert_demo.dart) | Requires `ODBC_BULK_DATABASE`. Use `bulkInsert` or `--parallel` for `bulkInsertParallel` |
| [Local transaction](run_in_transaction_demo.dart) | `runInTransactionFor` |
| [Savepoint](savepoint_demo.dart) | `createSavepoint` and `rollbackToSavepoint` |
| [XA two-phase commit](xa_2pc_demo.dart) | XA driver, `ODBC_XA_RECOVER_ONLY=1` to list prepared branches |

For bulk writes set `ODBC_BULK_DATABASE` to the exact disposable SQL Server
catalog. The demo creates and drops its own table. Match `ODBC_BULK_ROWS` and
`ODBC_BULK_BATCH_ROWS` when comparing modes. Parallel writes can partially
succeed. A timeout leaves the outcome uncertain. Never replay automatically.
Recover XA branches only with the original XID bytes and durable decision.

## Diagnostics and telemetry

| Task | API and options |
| --- | --- |
| [Errors and retry](structured_errors_demo.dart) | `OdbcError.userMessage` and synthetic `RetryHelper`, offline |
| [Lifecycle events](event_bus_demo.dart) | `IAdminService.events`, slow queries and pool resize |
| [Audit](audit_example.dart) | Async event types without SQL |
| [In-memory telemetry](telemetry_demo.dart) | `TelemetryBuffer`, traces and admin decorator, no DSN |
| [OpenTelemetry](otel_repository_demo.dart) | Native exporter, explicit `OTEL_EXPORTER_OTLP_ENDPOINT`, no DSN |

## Benchmarks

| Compare | Scope |
| --- | --- |
| [Concurrency](async_concurrency_benchmark.dart) | Native workers, pools, prepared reuse, encodings and streams |
| [Streaming](streaming_performance_benchmark.dart) | Native legacy vs batched fetch and chunk sizes |
| [Multiple results](multi_result_performance_benchmark.dart) | SQL Server buffered vs coalesced vs batched, `ODBC_BENCH_TABLE` defaults to `sys.objects` |

Use [representative workloads](../doc/PERFORMANCE.md) with warmup and repeated
samples. For offline validation run `python scripts/validate_all.py --docs-examples-only`.
