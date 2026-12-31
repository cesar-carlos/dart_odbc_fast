# Changelog

Format: [Keep a Changelog](https://keepachangelog.com/en/1.0.0/).
Versions: [SemVer](https://semver.org/spec/v2.0.0.html).

Earlier releases: [history through 3.10.1](CHANGELOG_ARCHIVE.md).

## [5.3.3] - 2026-12-31

### Fixed

- SQL Server queries insert `OUTPUT` in the outer statement, ignoring quoted
  text, comments and nested queries. Empty output projections are rejected.
- Text `OUT` and `INOUT` bindings exclude the terminating NUL from the
  declared column size, avoiding SQL Server error 8018 on Windows.
- Nested FFI calls preserve the outer byte count and stream status.
  Invalid buffer sizes and inconsistent result lengths are rejected.
- Telemetry now delivers buffered items to the configured exporter, waits for
  pending exports on shutdown and reports failures without replaying
  successful items. SQL logs retain UTF-8 identifiers.
- Worker diagnostics retain connection, transaction and attempt information.
  Stream cleanup errors no longer surface twice after a timeout or query error.
- Queries and streams preserve SQLSTATE and native driver codes across worker
  boundaries. Unexpected async poll results now fail explicitly. Failed
  fetches no longer report the previous frame's byte count or stream status.
- Bulk inserts validate bindings and integer ranges before writing rows.
  Decoders reject malformed parameter and multi-result payloads.
- Late XA replies can no longer reopen a completed branch or resolve a
  different transaction phase.

### Testing

- Added Dart and Rust regression tests for these fixes. CI checks all 11
  Criterion comparisons and fails on performance regressions. Offline Dart
  coverage detects stalled test runs and retries the affected group once.

The public Dart API and native ABI are unchanged. Use the matching 5.3.3
native library for the SQL Server, bulk insert and streaming fixes.

## [5.3.2] - 2026-12-29

### Performance

- Row-major queries now fill each row as it is allocated. Queries that
  return rows now reuse short text labels within each column and read ASCII
  directly from the result buffer, including after columnar decompression.
  Lazy strings keep their existing behavior.
- Bulk inserts reuse UTF-8 bytes for repeated strings within a column and
  avoid writing redundant padding in legacy buffers.
- Stored procedures with output parameters now assemble multiple results
  in one pass, preserving the order of result sets, row counts and outputs.

The public Dart API, native ABI and wire formats are unchanged. Use the
matching 5.3.2 engine for the stored procedure optimization.

## [5.3.1] - 2026-12-28

### Fixed

- Streaming distinguishes explicit cancellation from driver messages containing
  the word 'cancelled'. Unexpected worker disconnections now report a failure
  even when polling before the first fetch.
- Connection, pool health and streaming failures retain driver SQLSTATE and
  native codes. Invalid pool lookups report their own diagnostics, including
  when other workers fail concurrently.
- Synchronous and worker-backed operations agree on unsupported cancellation,
  unsupported bulk operations and pool error classification.
- Malformed catalog, metadata and multi-result responses preserve diagnostic
  context. XA recovery fails if a reported entry cannot be read, so a partial
  list cannot be mistaken for a complete recovery.

The public Dart signatures and native ABI are unchanged. Use the matching
5.3.1 native library for the driver and streaming fixes.

## [5.3.0] - 2026-12-28

### Added

- Parallel inserts now report confirmed rows, failed chunk counts and driver
  diagnostics through `BulkPartialFailureError` with the optional native
  `odbc_bulk_insert_parallel_v2` entrypoint. Older engines retain their
  original behavior. No write is repeated to collect diagnostics.
- Buffered multi-result items expose `rowCountStatus` and `knownRowCount`.
  SQL Server NOCOUNT suppression is distinct from a confirmed zero. Existing
  `rowCounts` values are preserved. The new native entrypoint is optional.
  Ambiguous zeros from older engines are reported as unavailable.

### Fixed

- Invalid version and pool responses retain the decoding cause and stack.
  Workers preserve diagnostics for version, metrics and cache requests.
- If a connection closes during preparation, failed statement cleanup is
  retained as a secondary error alongside the original validation error.
- Per-chunk Rust transactions discard connections after uncertain completion
  or failed cleanup and retain confirmed counts after a successful commit.
- Rust classifies ODBC timeouts by SQLSTATE HYT00/HYT01 instead of free text.
- PostgreSQL now applies isolation and read-only access in one transaction
  statement and verifies the effective mode before returning the transaction.
  This prevents psqlODBC statement savepoints from undoing read-only access.
- Asynchronous prepared statement cancellation now preserves the unsupported
  feature diagnostic (SQLSTATE `0A000`, native code `5001`) like the sync API.
  This does not add native statement interruption.

## [5.2.0] - 2026-12-27

### Added

- Optional `OdbcService.supportsDescribeQuery` and `describeQuery` for
  direct PostgreSQL connections using Unicode psqlODBC. Describe a single
  SELECT without executing it. Ordered `PreparedColumnMetadata` includes
  one-based ordinals, signed ODBC type codes and available driver attributes.
- Optional native exports `odbc_supports_describe_query_v1` and
  `odbc_describe_query_v1`. Older engines report no support. Existing
  service and repository interfaces and query execution remain unchanged.

## [5.1.2] - 2026-12-26

### Fixed

- On Windows and Linux, `dart run` now finds the native engine cached by
  the build hook using the installed `odbc_fast` version. Applications with
  a different version or no version can load the DLL or shared library
  without setting `ODBC_FAST_NATIVE_LIBRARY`.

## [5.1.1] - 2026-12-26

### Performance

- Reuse local time conversions for dense sequences of SQL timestamps in
  row-major and typed columnar results. Sparse values and irregular local
  hours continue to use the standard date parser.
- Write fixed-width DATE, TIME and TIMESTAMP fields directly in the Rust
  engine, preserving wire precision and variable-width fallback formatting.
- Reuse consecutive short VARCHAR and NVARCHAR values in eager typed columns
  and decode common BIT values directly. Lazy strings remain independent.

## [5.1.0] - 2026-12-25

### Added

- Opt into binary numeric results on regular connections with
  `ConnectionOptions(nativeTypes: true)`. FLOAT, DOUBLE and REAL return
  `double` and BIT returns `bool`. Legacy defaults and DECIMAL stay unchanged.
  An older engine rejects the opt-in before running a query.

### Changed

- Allow native builds with `code_assets` 2.x while keeping support for
  `code_assets` 1.2.1.

### Fixed

- Keep a cancelled or consumed request terminal when its database worker
  finishes late.

### Performance

- Wake asynchronous queries through a Dart port when the engine supports
  notifications. Polling remains available for older engines and lost notices.
- Reuse repeated dates and timestamps within each result column. When
  only the microseconds change, reuse the decoded second in both row and
  typed columnar results.
- Decode tagged doubles, BIT cells and short decimal float text directly
  from column buffers. Preserve the legacy numeric formats and precision.
- Use the column type directly for VARCHAR and NVARCHAR decoding. Reduce
  UTF-16 conversion overhead for mixed Unicode text in columnar fetches,
  including compressed and streaming results.
- Encode owned row results directly into vectors and pack columnar batches
  into contiguous buffers, including compressed and streaming results.
- See [measurements and workload limits](doc/PERFORMANCE.md) for timings,
  memory use and controls.

## [5.0.8] - 2026-12-24

### Fixed

- **Windows CLI** bundles now find `lib/odbc_engine.dll` when the launch path differs in capitalization from the executable's path on disk. An explicit `ODBC_FAST_NATIVE_LIBRARY` still takes precedence.

## [5.0.7] - 2026-12-24

### Fixed

- **Dart CLI** bundles now find the packaged engine after relocation on Linux and Windows. Explicit library overrides retain priority.
- **SQL Server on Linux** preserves Unicode SQL literals and accepts large text and binary inputs without `HY104`. This also covers streaming, parameter batches and calls with output parameters.
- **Multi-result queries** can read large values after a result fetched in blocks without triggering `HY109`.

Verified with Microsoft ODBC Drivers 17 and 18 and a SQLite Unicode control ([#22](https://github.com/cesar-carlos/dart_odbc_fast/issues/22)).

## [5.0.6] - 2026-11-20

### Fixed

- Preserve native SQLSTATE and error code when polling a failed asynchronous query.
- Bind nullable SQL parameters using their described types in prepared queries.

## [5.0.5] - 2026-11-20

### Fixed

- Decode columnar results with more rows than compressed bytes.

### Changed

- Skip empty transaction checks and unused MERGE allocations.
- Optimize ASCII scans and timestamp decoding; simplify usage documentation.

## [5.0.4] - 2026-11-08

### Fixed

- Align README versions with the package manifest.

## [5.0.3] - 2026-11-08

### Fixed

- Zero native pool capacity or connection/idle/lifetime timeouts now return `PoolError`. Regression tests cover all four panics.
- Pool return rejects non-pooled connections before backend calls or lifetime/metadata invalidation. Includes a regression test.
- Five regressions cover throwing commit/rollback: block handle reuse and automatic rollback after uncertain commit, preserve exception/stack, and allow retry on native busy.
- XA cleanup preserves SQLSTATE, native code, transaction context and the primary error on end/rollback failure. Tests cover active and prepared cleanup in both helpers.
- Preserve the original exception and stack in `TransactionHandle.withSavepoint` and `runWithBegin` when rollback throws or returns false. Keep cleanup diagnostics separate from the primary operation and report secondary failures through the native call context and logging.
- Pool disposal clears worker P95 caches so reused sample counts cannot return stale latency, queue-wait, or execution percentiles.

### Performance

- Remove temporary statement-ID lists during connection metadata cleanup. Paired AOT benchmarks show 50–78% lower median cleanup time; see `benchmarks/results/pool_review_2026_11_08.json`. Pool/DB throughput is unmeasured.
- Build qualified SQL identifiers directly into one output string after validating every segment, avoiding intermediate vectors and per-segment strings in the native bulk-insert and SQL-generation paths.
- Build the indexed Dart reader's case-insensitive map only on first use and avoid per-column closures when constructing indexes. Keep the exact index eager, first-duplicate semantics, immutable column snapshots, and live rows.
- Convert non-ASCII Rust text cells of up to two UTF-16 code units directly into inline storage, avoiding an intermediate `String` allocation while preserving Unicode and replacement-character semantics.
- Remove the temporary `Vec` when constructing the Rust bulk-insert parser's shared input buffer; legacy and V2 payload ownership remains unchanged.
- Select worker metric percentiles without fully sorting each sample window, with a bounded partition budget and sorting fallback. Preserve exact P95 rounding, sample order, and version-based caching.
- Aggregate worker snapshot counters, totals, and maxima in one traversal, preserving weighted averages and fixed-length snapshot lists.
- Dispatch typed-column materialization once per column instead of per cell, preserving null bitmaps, lazy strings, numeric values, and row ownership.

### Tests

- Benchmark native pool busy-count updates. Mixed results rejected the candidate; production is unchanged. Evidence: `benchmarks/results/native_pool_review_2026_11_08.json`.
- Replace the pool-routing test's wall-clock threshold with a worker barrier: both requests must reach different workers before either response is released.
- Test transaction/savepoint cleanup errors, original stacks and secondary diagnostics; verify and benchmark qualified-identifier compatibility.
- Cover worker-generation percentile invalidation and delayed case-insensitive lookup after source-column mutation. Check all single UTF-16 code units and surrogate boundary pairs against Rust's lossy conversion, with valid-data benchmarks for short Unicode cells and indexed Dart readers.
- Add bulk-payload lifetime tests, percentile equivalence and rollover checks, worker aggregate tests, and typed-column materialization coverage. Add reproducible bulk parsing, worker metrics, and paired columnar benchmarks.

## [5.0.2] - 2026-11-06

### Fixed

- Decode Dart parameter values from the correct offset when the input is a `Uint8List` view into a larger buffer.
- Preserve escaped closing brackets in named-parameter SQL identifiers, so text such as `[x]]:hidden]` is not treated as a parameter.
- Validate Rust row-major payload lengths before allocating metadata or rows. Invalid 16-byte headers no longer trigger a 24 MB row allocation before rejection; payload-size errors take precedence when a buffer has multiple defects.

### Performance

- **Columnar encoding** — count non-NULL numeric cells before calculating checked payload sizes and write column payloads directly into their destination vector. Local uncompressed encoding benchmarks showed 5-27% lower time for numeric columns and 8-14% for mixed types, confirmed in reverse order. The small-batch compression regression is addressed by a bounded, reusable 8 KiB scratch reserve: the allocation regression test drops from eight allocation/reallocation calls to at most two, and paired local measurements show about 3% higher encoding throughput. Empty frames do not allocate scratch; uncompressed sizing and serialization are unchanged. These are component measurements, not database throughput claims. Public contracts, ABI and wire bytes are unchanged; methodology and results are in [Performance & Reliability Notes](doc/PERFORMANCE.md).

- **FFI result copies** — small results (`< 32 KiB`) reuse a per-isolate transient buffer pool instead of malloc on every query with a 64 KiB/256 KiB seed. Successful encode writes into the Dart-owned FFI buffer; `-2` still stashes the complete payload so SQL is not re-executed. Pending SQL/parameter hashing runs only while a stash exists. Native-backed parameter views pass their pointer without `setAll`. Worker payloads at or above 32 KiB adopt the malloc between isolates instead of `TransferableTypedData.fromList`. Public exports, ABI 1.1, wire format, and the 32 KiB / 64 KiB / 256 KiB seeds are unchanged. Copy/malloc budgets are locked by `test/performance/ffi_copy_budget_test.dart`.

- Reserve destination-column capacity before Rust row-to-column conversion. Local valid-data benchmarks showed 20-30% lower conversion time for 1,000 mixed rows and 15-20% for 10,000 numeric rows, confirmed in reverse execution order. Larger mixed batches showed no repeatable gain. Public contracts, ABI and wire bytes are unchanged.
- Reuse a single byte reader when decoding Dart parameter batches and avoid unused scalar payload views.
- Copy unchanged SQL spans in the named-parameter parser and streamline cache hits while preserving placeholder order, immutable parameter names and insertion-order eviction. Benchmark methodology and limitations are recorded in [Performance & Reliability Notes](doc/PERFORMANCE.md).

### Changed

- Consolidate project engineering rules and build, testing, Docker and release documentation; remove redundant guidance and correct stale references.
- Exclude tooling caches and generated build directories from documentation-link checks while continuing to validate project documentation.
- Record Rust review coverage by source file, with explicit review scopes, evidence and reproducible inventory checks.

## [5.0.1] - 2026-10-05

### Fixed

- Compressed columnar buffers now attach `NativeFinalizer` to the native `void(void*)` release entry point. The allocation registry supplies the correct layout on GC threads; legacy engines use a Dart copy followed by immediate native release. Partial view registration detaches the finalizer and releases the buffer. Allocation diagnostics and isolated lifecycle regressions cover explicit release, GC and isolate shutdown.
- Each pool checkout receives a unique opaque Dart ID, so a delayed release cannot erase a newer checkout when Rust reuses its numeric handle. Detailed pool metrics use one native state snapshot and distinguish checked-out handles from pending checkout/release operations; unavailable lifecycle state is an error, not a zero snapshot.
- Native asset hooks accept `native_library_directory` through package user defines and register the binary as a build dependency. An explicit runtime artifact that is missing fails instead of selecting a cached binary. The native Cargo lockfile is tracked to make source builds reproducible.
- Synchronous connection failures retain the `ConnectionError` type and native diagnostics at the repository boundary.

## [5.0.0] - 2026-10-03

### Breaking changes and migration

- Reconnection no longer implies query replay. Applications that enabled `autoReconnectOnConnectionLost` must explicitly set `replayQueriesAfterReconnect: true` when their operation can safely be repeated. Both reconnection and replay are prohibited inside local and XA transactions.
- `Xid.fromStrings` now produces UTF-8 bytes for non-ASCII identifiers. To recover branches created by older versions, construct `Xid` with their exact original bytes. Do not reconstruct those branches with the corrected string factory. The existing 64-byte limits apply to the encoded bytes; invalid UTF-16 surrogates now throw `ArgumentError`. ASCII and explicit binary XIDs are unchanged.
- Transaction completion with an unknown outcome blocks conflicting operations and pool return. A failed or uncertain commit is never automatically repeated or rolled back. Applications must inspect the structured error and reconcile or recover explicitly; timeout alone does not confirm cancellation or rollback.

### Changed

- Consolidated application examples around typed parameters, prepared reuse, batched row/columnar reads, indexed result readers, bounded bulk payloads and bounded pool concurrency. Removed eleven redundant or legacy walkthroughs; the current entrypoints and migration guidance are indexed in `example/README.md`. Transaction/XA examples use Result services and explicit recovery policies. Shared example lifecycle helpers report clear failures and cleanup diagnostics; numeric aggregation preserves integer precision and summaries are visible in the CLI. Demo timing and parallel-bulk guidance no longer imply universal performance gains or row-count thresholds.
- Automatic reconnection now restores the connection for future operations without replaying the failed query. Set `ConnectionOptions.replayQueriesAfterReconnect` to opt in to one replay; the option defaults to false in every profile and has no effect unless `autoReconnectOnConnectionLost` is enabled. Local and XA transactions prohibit reconnect and replay, and report an uncertain outcome where applicable.
- Service and repository `Result` boundaries normalize unexpected exceptions, including failures from injected implementations, while retaining the cause and stack trace. `Stream<Result<T>>` contracts emit one terminal `Failure` after cleanup and do not also expose the same failure as a stream error.
- Worker diagnostics are captured for the request that failed, before resource cleanup, and carry SQLSTATE, native code, operation and connection, request/worker identifiers. Known request errors are no longer replaced by a later process-global diagnostic.
- Reconnection resolves the current native handle for every attempt, shares one recovery among concurrent operations, observes configured attempts/backoff, and cannot publish a recovered handle after disconnect, pool close or dispose. Pool recovery reacquires from the original pool instead of treating its logical identifier as a connection string.
- Transactions track handle ownership and lifecycle. Busy completion retains the handle and affinity; terminal completion consumes it even when the native operation reports failure. Operation errors remain primary while rollback, cancellation, close and release failures are retained as secondary errors.
- Query stream subscriptions forward pause, resume and cancellation to their source. Timeout remains a total deadline from subscription, including consumer pauses, and late events are discarded after terminal completion.
- Telemetry export, trace finalization and diagnostic callback failures no longer change successful SQL results or replace SQL failures. Service reinitialization and shutdown now cancel telemetry event subscriptions.
- `ProtocolByteAccumulator` now advances read/write cursors instead of copying the unread remainder after every frame. Shared backing is detached only when required, preserving retained frames and lazy strings.
- Exposed protocol backing is never automatically recycled, including after the original frame is collected. Derived byte views, `ByteData` and lazy strings remain stable. Explicit backing offers transfer exclusive ownership and require that no consumer or live view still uses the memory; internal unexposed abandoned buffers can still be pooled.
- Worker timeouts complete the caller once while sent, unreconciled requests continue to occupy configured capacity. Cleanup is serialized on the original worker outside ordinary capacity. `maxPendingRequests: null` remains unlimited; `requestTimeout: null` retains the 30-second default and `Duration.zero` disables the deadline, including worker handshakes.
- Local completion distinguishes confirmed success, consumed handles, busy handles and unknown outcomes. Missing status or `false` alone no longer implies terminal status `1`. Queries, savepoints, further completion, reconnect, replay and pool return are blocked while completion is in progress or uncertain; diagnostics, reconciliation and explicit shutdown remain available.
- `Xid.fromStrings` now encodes identifiers as UTF-8, validates the existing 64-byte limits after encoding and rejects unpaired UTF-16 surrogates with `ArgumentError`. No Unicode normalization is performed.

### Added

- `OdbcErrorCode`, `OdbcErrorDetails`, `code`, `userMessage` and `details`.
- Request-scoped worker failure snapshots with operation and diagnostic context, uncertain-outcome state and recursive secondary failures.
- Optional `SimpleTelemetryService.onDiagnostic` callback for instrumentation failures; callback failures fall back to logging without changing SQL results.
- `QueryResultReader`, created by `result.reader()`, snapshots column names and precomputes exact/case-insensitive first-occurrence indices.
- Dart-only hot-path benchmark covering frames, fragmentation, retained lazy strings and repeated column lookup.
- Optional `AsyncNativeOdbcConnection.onDiagnostic(OdbcError)` callback for late completion and cleanup diagnostics, with protected logging fallback. Returned failures remain unchanged; later diagnostics identify the original request.
- Read-only `XaTransactionHandle.outcomeUnknown` and `commitAttempted` flags. Optional adapter evidence and reconciliation capabilities preserve compatibility with backends implementing the existing interfaces.
- Internal per-invocation execution evidence in worker replies and failure snapshots: not started, started or completed; absent evidence remains unknown.
- Complete fragmented framing benchmarks with pending-copy and backing-allocation counters, plus a separate forced-GC ownership regression in CI, outside the fast unit-test budget.

### Fixed

- Native `null` responses from full and parameterized multi-result execution no longer become successful empty results. Confirmed empty result sets and DML results remain valid, and malformed payloads now report protocol errors.
- Polling exceptions return an error status instead of `pending`, and failed XA operations return a failure status instead of the native success code.
- Query replay uses the newly recovered handle and preserves the original typed error without casting `Failure<Unit>` to an unrelated result type.
- Reconnection retries stop on definitive failures, continue on transient ones, and cannot republish stale handles after concurrent lifecycle changes.
- Commit, rollback, savepoint and XA operations validate transaction ownership. Failed prepared commits retain the XID and uncertain phase and are not reported as a completed rollback.
- Cleanup now checks thrown exceptions, `false` returns and typed failures. Cleanup failures after successful reads are returned explicitly, while cleanup failures after an operation error are attached as secondary diagnostics.
- Pool creation and acquisition validate connection options before native calls. Successful release, recovery, close and dispose remove connection metadata and associated worker resource records.
- Timeout and driver-confirmed cancellation are distinguished. Operations that may still be running in the backend set `details.outcomeUnknown`.
- Boolean and integer worker replies contribute their captured failure snapshots to failure metrics, including resource, polling and XA failures.
- Concurrent initialization now shares one attempt, publishes workers only after all are ready and cleans up partial failures. Dispose invalidates provisional and published workers immediately; a later explicit initialization uses a new generation. Isolate error/exit monitoring terminates pending handshakes, and recovery callbacks run only after successful initialization. Concurrent callers retain the same loader failure's cause and stack trace.
- Late replies no longer silently orphan allocations. Connections, pools, checkouts, statements, streams, async executions and newly started local/XA transactions receive checked compensation on their owning worker. Prepared XA resumptions are retained by immutable generation/connection/XID key for explicit adoption, without duplicate resumption or automatic prepared rollback.
- Duplicate and obsolete-generation replies cannot repeat cleanup or republish resources. Failed compensation retains identified resources in quarantine and reports the timeout with secondary cleanup failures. Dispose or worker death reports unconfirmed release instead of assuming blocked native work was freed.
- Local commit/rollback preserves ownership and affinity for busy, pre-call failures and unknown completion, while explicit terminal statuses consume the handle. Late evidence reconciles the original connection lifetime; an invalid native completion status reports a protocol failure. Timeout errors retain their category, operation, request identifiers, cause and stack trace.
- XA phase attempts are recorded before awaiting the backend, prohibit concurrent phases and preserve thrown failures on `lastError`. Helpers and services respect commits, prepare and rollbacks performed inside callbacks, never repeat commit or automatically reverse uncertain decisions. Proven non-execution still permits explicit rollback without falsely marking the outcome uncertain.
- Successful late pool release/close and async free now clear repository metadata as well as worker affinity, without changing the previously returned failure.
- Fragmented framing uses bounded owned header copies and cached validated frame lengths instead of repeatedly exposing and detaching backing. Pending-byte assembly copies grow linearly; simple and multi-result paths validate framing tags, fixed sizes and existing bounds consistently.

### Compatibility

- Existing `OdbcError` subclasses, constructor call shapes, SQLSTATE/native-code fields and low-level native sentinel conventions remain supported.
- No native ABI, database wire format, generated binding or exported native symbol changed; failure snapshots are internal to the Dart worker protocol.
- Existing error subclasses, XA state variants and backend method signatures remain unchanged. Low-level exception and sentinel conventions are preserved.
- ASCII XIDs and explicit binary identifiers remain compatible. Recover old non-ASCII branches with the original bytes through `Xid`; reconstructing them with the corrected `fromStrings` may identify a different branch.
- Removing unsafe recycling can increase backing allocations for retained views; the measured correctness/allocation tradeoff and comparison with `522dc45` are documented in `doc/TESTING.md`. Dart cannot guarantee cancellation or native cleanup of a blocked FFI call after worker death or dispose.

## [4.6.0] - 2026-09-24

### Added

- **Live DBMS version fields** — `odbc_get_connection_dbms_info` now includes `dbms_version` (`SQL_DBMS_VER`). Live `DriverCapabilities` fill `driver_name` / `driver_version` from `SQL_DRIVER_NAME` / `SQL_DRIVER_VER` when the driver reports them. Dart `DbmsInfo.dbmsVersion` mirrors the new JSON field. Boolean flags and `max_row_array_size` remain a canonical table per engine.
- **Connection engine-id cache on DBMS info** — `getConnectionDbmsInfo` warms `CachedConnection.engine_id` so XA, transactions, and plugin lookup reuse the same `SQL_DBMS_NAME` result.
- **Bounded-memory multi-result streaming** — `streamQueryMultiBatches` emits `QueryResultMultiBatchItem` values for each native fetch batch. Result-set batches carry `isContinuationBatch`, allowing callers to process a large cursor without retaining all of its previous rows. Connection overloads and telemetry forwards are included. The existing `streamQueryMulti` API remains coalesced and fully compatible.
- **Parameterized multi-result streaming** — `streamQueryMultiParamValues` and `streamQueryMultiBatchesParamValues` bind the same legacy/DRT1 input buffer as single-result streams. New additive exports: `odbc_stream_multi_start_batched_params_options` and `odbc_stream_multi_start_async_params_options`. Calls without parameters keep the previous symbols.
- **Prepared wire encoding** — `executePreparedParamValues` accepts an optional `ResultEncoding` (default row-major). Columnar requests use the additive `odbc_execute_options` export and fail with a typed error when that symbol is absent. `odbc_execute` stays row-major.

### Changed

- **`ConnectionOptions.blockFetchBatchSize`** — a positive value is now sent on buffered `executeQuery*` / `executeQueryMulti*` through the additive exports `odbc_exec_query_params_fetch`, `odbc_execute_async_params_fetch`, `odbc_exec_query_multi_fetch`, and `odbc_exec_query_multi_params_fetch`. `0` or a missing symbol keeps the process default (`ODBC_FAST_BLOCK_FETCH_BATCH` or 256). Prepared execution still prefers `StatementOptions.fetchSize`; when that option is null it inherits `blockFetchBatchSize`, otherwise 1000.
- **Live `capabilities.driver_name`** — on an open connection this is now `SQL_DRIVER_NAME` (for example the ODBC driver DLL/so name). The server product name stays in `DbmsInfo.dbms_name` / `dbmsName`.
- **Native debug artifacts** — `profile.dev` / `profile.test` emit line-tables-only debuginfo and skip debuginfo on crates.io dependencies so `native/target/debug` does not accumulate multi-GB PDBs on Windows. `cargo test` builds without incremental caches; `cargo build` and rust-analyzer stay incremental. `cargo clean` in `native/` is still the prune if extra `CARGO_TARGET_DIR` copies appear.
- **Native bench artifacts** — `profile.bench` is stripped and non-incremental (same as release) so Criterion does not rebuild the debug PDB pile. Local `scripts/run_dart_benchmarks.py --rust-micro` passes `--noplot`. History stays in `native/target/criterion`; Dart JSON stays in `bench_baselines/` (gitignores machine outputs, keeps `*.baseline.json`).

### Performance

- **Pool and short transactions** — checkin uses the driver's connection-dead attribute instead of running a health query on every return when supported. Transaction begin no longer clears the prepared cache; commit and rollback retain reusable statements only when the driver's cursor behavior reports that their prepared plans survive.
- **Streaming follow-up** — batched and async FFI parameter buffers are parsed directly from the borrowed caller bytes; input-only DRT1 values move into execution without cloning. Pending payloads and stream resources are destroyed after their shared registry locks are released. Columnar fallback reuses metadata, typed vectors, row vectors and compression scratch across batches. Fully copied batch buffers can be recycled in a bounded per-stream pool (two idle buffers, up to 8 MiB capacity each).
- **Rust execution and streaming paths** — synchronous FFI result delivery and pending `-2` retries copy outside the global/pending mutexes while pooled reservations remain held through publication. Row-major block streams recycle bounded row vectors between batches, and streaming metadata is described/planned in one pass per column.
- **Prepared parameters and MULT** — legacy parameter buffers are decoded once, inferable NULL binds are built once for cached execution/streaming, and repeated MULT streams can use the per-connection prepared cache. MULT entries are invalidated on execution, fetch, encoding, cancellation, or consumer-delivery failure.
- **Columnar compression workspace** — raw/compressed buffers and the zstd context are reused across columns and streaming batches, with independent frames and the existing raw fallback preserved.
- **MULT streaming and columnar batches** — encoders now write directly after the reserved five-byte MULT prefix, then patch the tag and little-endian payload length in place. Columnar streaming sessions retain their metadata and typed vectors across block-cursor batches; compressed columns serialize raw cells once before selecting zstd or the raw fallback.
- **MULT decoder primitive readers** — framing lengths and row counts are now decoded with private little-endian byte readers, avoiding transient `ByteData.sublistView` objects for every streamed frame.
- **Columnar encoder planning** — `ColumnarEncoder` now validates and plans column payload sizes once, then reuses that plan while encoding. Normal columnar output avoids a redundant full-cell traversal. Compressed output reserves only headers plus a small bounded seed instead of retaining raw payload-sized capacity when zstd is effective.
- **Multi-result frame decoding** — complete frames now decode directly from each stream chunk, and buffered frames extract their payload after the framing header without moving the payload bytes.
- **Columnar compression fallback** — incompressible column payloads are serialized once and reused as the raw fallback after zstd declines to reduce their size.
- **Native columnar decompression input** — columnar payloads still backed by a native FFI buffer pass their pointer directly to the decompressor; Dart, isolate, and fragmented buffers retain the safe copying fallback.

### Fixed

- **Pool and transaction lifecycle** — begin, savepoints and finalization keep connection reservations until their driver calls finish. Concurrent cleanup, checkout and resize cannot orphan or mix pooled connections. Failed commit/rollback or session reset discards an indeterminate connection instead of returning it to use; failed lock-timeout or session-isolation resets remain pending until the connection is discarded. Session-scoped isolation overrides on SQL Server, SQLite and DB2 return to documented engine defaults before a pooled connection is reused. PostgreSQL transaction settings now run after entering manual commit mode. Explicit pool health checks reserve acquisition against close/resize and validate even when checkout validation is disabled. Dart transaction handles remain retryable when the native result is busy.
- **Parameterized MULT without statement cache** — the direct-prepare streaming path now forwards input parameters to the prepared statement when `statement-handle-reuse` is disabled.
- **Dart fetch-size binding regressions** — restored the legacy MULT method declaration after adding optional fetch exports, and updated test doubles to match the new optional fetch-size argument and missing-symbol behavior.
- **Native `test-helpers` build** — the FFI prelude now imports three execution helpers from their defining module, restoring the default-feature SQL Server integration-test build without changing exported APIs.
- **Dart FFI zero-copy compatibility** — Dart-owned transient result buffers now use `malloc.nativeFree` directly through `NativeFinalizer`; zero-copy no longer depends on the optional `odbc_release_buffer` export from the native library.
- **Connection-string engine heuristic** — `detect_from_connection_string` inspects only the brace-aware `Driver=` token. Values such as `UID=postgres` or `Database=mysql` no longer mis-identify the engine. DSN-only strings (no `Driver=`) resolve to `unknown`; use live `getConnectionDbmsInfo` after connect.
- **Dart JSON maps from `jsonDecode`** — nested `capabilities` objects and `OdbcDriverCapabilities` payloads are normalized from `Map<String, dynamic>` instead of being dropped by an `is Map<String, Object?>` check.
- **Unknown engine mapping** — Dart no longer re-runs `fromDriverName` when the native `engine` field is `unknown`, so `databaseType` stays aligned with the Rust id.
- **Minimal native feature builds** — `odbc_engine` again compiles with `--no-default-features`, including the documented `observability` combination. Block-fetch-only references now remain behind their feature gate.

### Tests

- Added pending-result concurrent/repeated-retry, reusable row-vector, parameter-plan, and independent zstd-frame regressions. The zstd golden fixture now checks wire metadata and decompressed cells instead of exact compressor bytes.
- Added a SQL Server live regression for three compressed columnar stream batches, including the final partial batch and per-frame decompression.
- Added an opt-in, read-only SQL Server Criterion harness for production FFI concurrency, batched row/columnar streams, typed NULL parameters, and repeated buffered/streaming MULT (post-change measurements only).
- Added direct-prefix MULT framing, compressed/raw columnar fallback, reusable-column-buffer parity, little-endian decoder, and zero-copy compatibility regressions. Criterion benchmarks now include repeated columnar MULT-prefix encoding.
- Expanded identification coverage: brace-aware `Driver=` tokens (empty, unclosed, first-wins), Sybase ASA/ASE heuristic edges, `asJsonMap` list and non-map inputs, admin-runner DBMS-info JSON success/failure paths, and `SQLGetInfo` string decoding without a live driver.
- Stubbed FFI coverage for `OdbcDriverCapabilities.getDbmsInfoForConnection` and admin-runner audit / metadata-cache / detect-driver JSON paths.
- Added regressions for uncoalesced multi-result continuation batches and for compressed columnar output retaining less capacity than its raw payload.
- Added block-fetch batch resolution coverage: an explicit fetch size overrides the process default, wire `0` falls back to it, and Dart uses the new fetch export only when the symbol is loaded. Prepared fetch size keeps an explicit `StatementOptions.fetchSize` and otherwise inherits `blockFetchBatchSize`.

## [4.5.1] - 2026-08-15

### Performance

- **FFI binding dispatch** — all six `odbc_bindings_*.dart` part files cache `asFunction` results as `late final` function fields. Every FFI entry point (query, stream, transaction, pool, XA, and connection) now calls the stored Dart trampoline directly instead of reconstructing it on each invocation, removing per-call closure-allocation overhead from every hot dispatch path.
- **Protocol parser ByteData views** — `binary_protocol.dart` and `binary_protocol_columnar.dart` now create a single `ByteData.sublistView` per parse call and reuse it for every header and per-column field read. The previous code allocated a new view object for each individual read (up to 8 per query result, 2 per column in columnar results); both functions and `_readColumnarColumnPayload` now share the single view throughout.
- **Worker dispatch Stopwatch** — `_sendRequestOnWorker` in `async_worker_dispatch.dart` previously created two `Stopwatch` objects per request (`stopwatch` and `executionStopwatch`) starting at the same instant. Both are now replaced by a single stopwatch whose elapsed value is captured once in the `finally` block, halving Stopwatch allocation on every dispatched request.
- **Param serializer lazy allocation** — `serializeParams` and `serializeDirectedParamList` in `param_value_wire.dart` no longer allocate the `encodedText` list when all parameters are integers, nulls, or binary blobs. The list is created on-demand only when the first non-ASCII string or decimal value is encountered.
- **DateTime parse allocation** — `tryParseAsciiDateTime` in `protocol_ascii_parse.dart` replaced a `List<int>.generate` + copy approach (one list + one string per non-date cell) with direct `String.fromCharCodes` slice calls. The space→T separator normalisation now splits into two substring calls instead of materialising a full `List<int>` buffer.

### Fixed

- **`unawaited_return_in_try_block`** — async FFI runner methods in `AsyncQuery`, `AsyncQueryAsync`, `OdbcConnectionRunner`, `OdbcFfiDispatch`, `OdbcPoolRunner`, `OdbcQueryPreparedRunner`, `OdbcQuerySyncRunner`, and `OdbcTransactionRunner` now `await` the returned futures inside `try` blocks, ensuring exceptions are captured by the enclosing handler rather than escaping as unhandled.
- **`cascade_invocations`** — consecutive `ByteData` setter calls in `param_value_wire.dart` (`serializeParams` / `serializeDirectedParamList`) use cascade notation.
- **`use_super_parameters`** — `OdbcNative` constructor forwards `sqlPointerCacheMaxSize` via `super.` syntax.

## [4.5.0] - 2026-07-31

### Fixed

- **Catalog buffer / lazy strings** — catalog runners seed FFI from `initialResultBufferBytes` / `maxResultBufferBytes` and honor `lazyStrings` / `queryTimeout` from connection options.
- **Multi / prepared FFI seed** — `executeQueryMulti` / `MultiParams` and prepared execute now pass `initialResultBufferBytes` (or `StatementOptions.initialBufferSize`) into `callWithBuffer(initialSize:)`, matching single-result query paths.
- **Async stream `chunkSize`** — `streamQueryBatched` / columnar / async single-result fetches now pass `bufferSize: chunkSize` on every `streamFetch`, matching sync streaming (avoids the FFI 256 KiB seed when callers request a larger chunk).
- **QueryResult buffered encoding** — `executeQueryParamValues` / `executeQueryParamBuffer` always request row-major wire (columnar requests are clamped via `forQueryResultWire`), matching `streamQuery*`. Server profiles no longer rematerialize columnar wire into `List<List<dynamic>>` on QueryResult APIs. Use `executeQueryColumnar*` / `streamQueryColumnar*` for columnar end-to-end.

### Changed

- **Examples cleanup** — `columnar_result_encoding_demo` now teaches `forQueryResultWire` clamp vs `executeQueryColumnar*`; patterns / columnar stream demos pass `recommendedStreamChunkSizeBytes`; typed columnar demo is buffered-only (stream lives in `stream_query_columnar_demo`); pool demo parallel bulk is a smoke + pointer to `bulk_insert_parallel_demo`.
- **Benchmark harness stability** — async concurrency `elapsedMs` is now fractional (from microseconds). CRUD SELECT benches use 1 warmup + median of 3 timed runs; parallel pool insert warms checkouts before timing. Streaming smoke also uses fractional `elapsedMs`. Smoke baselines (`async-smoke`, `streaming-smoke`) refreshed after confirming wall-clock gates on short `SELECT 1` runs were false positives.
- **`streamQuery*` `chunkSize`** — now `int?` (default `null`). Effective size is `chunkSize ?? ConnectionOptions.streamChunkSizeBytes ?? 64 KiB`. Server presets set `streamChunkSizeBytes` to 1 MiB via `ConnectionOptions.fromUsageProfile`.
- **`ConnectionOptions.streamChunkSizeBytes` / `sqlPointerCacheMaxSize`** — additive optional fields.
- **`StatementOptions.initialBufferSize`** — additive optional seed for a single prepared execution (falls back to connection then 64 KiB).
- **Runner default seed** — when connection `initialResultBufferBytes` is null, runners use `defaultInitialResultBufferBytes` (64 KiB). Low-level FFI without an explicit seed still falls back to 256 KiB.
- **`streamQuery` / `streamQueryNamed` / `streamQueryColumnar`** — additive `fetchSize` / `chunkSize` (defaults: fetchSize 1000; chunkSize null → connection/64 KiB), forwarded to batched native start + fetch. Use `ServiceLocator.recommendedStreamChunkSizeBytes` for explicit server 1 MiB scans.
- **Server usage presets** — `balancedServer` / `highThroughput` `ConnectionOptions.fromUsageProfile` now enable `lazyStrings` and set `initialResultBufferBytes` / `streamChunkSizeBytes` to 1 MiB. Text cells compare equal to `String` via `LazyString.==`; callers that use `is String` should read `.value` or keep `lazyStrings: false`.
- **`recommendedStreamChunkSizeBytes`** — exposed on `ResolvedOdbcUsageProfile` and `ServiceLocator` (1 MiB for server presets, 64 KiB otherwise).
- **`defaultResultEncoding`** — documented and used as the default for
  **columnar-typed** APIs only; QueryResult APIs ignore it.

### Performance

- **Native binary float/bool wire** — `Float`/`Double`/`Boolean` cells emit LE IEEE-754 (8 bytes) / single `0|1` byte via `CellReader` and block-fetch; Dart decoders dual-support legacy UTF-8 text and the binary payloads.
- **Prepared cache + NULL inference** — legacy param lists with NULLs that share an inferable sibling type now hit the prepared LRU (typed `SQL_NULL_DATA` rebind) instead of always falling through to `PreparedNullAware`.
- **Stream prepared reuse** — batched `streamQuery*` workers reuse the per-connection prepared LRU via `CachedConnection::with_prepared_mut` when params are cache-eligible.
- **Pool checkout reset opt-out** — `PoolOptions.sessionResetOnCheckout` / DSN `Pool_Session_Reset` / env `ODBC_POOL_SESSION_RESET` (default still reset). Checkin reset remains unconditional.
- **FFI mid-size transient** — `callWithBuffer` prefers transient allocation from the 32 KiB zero-copy floor (was 256 KiB seed), reducing scratch copies for medium frames.
- **Admin `streamStartAsync` chunk** — resolves `ConnectionOptions.streamChunkSizeBytes` / profile recommendation when `chunkSize` is omitted (same chain as `streamQuery*`).
- **`ConnectionOptions.blockFetchBatchSize`** — additive field documenting buffered block-fetch intent (prepared/`ODBC_FAST_BLOCK_FETCH_BATCH` / `streamQuery*` remain the live knobs).
- **Pool checkout session reset** — `is_valid` runs the health query only; `ConnectionPool::get` owns the single per-checkout `pool_session_reset`. Avoids a double reset when `test_on_check_out` is enabled (r2d2 `on_acquire` only runs after `connect`, not on idle checkout). Checkin reset is unchanged.
- **Bulk FFI scratch** — mid-size bulk payloads (≤256 KiB) reuse a per-isolate byte scratch; `rowsInserted` out-param is reused (no per-call malloc).
- **ASCII scalar decode** — float/bool/smallInt/datetime prefer byte parsers without allocating intermediate `String`s; `LazyString.value` uses ASCII `fromCharCodes` when possible.
- **Directed params** — DRT1 encode uses the same two-pass writer as `serializeParams`.
- **`asyncPoll`** — reuses a process-lifetime `Int32` status pointer.
- **FFI scratch gate** — transient/zero-copy path only when `preferTransient` or seed ≥ 256 KiB; 64 KiB OLTP seeds reuse the scratch pool. Transient query path reuses a per-isolate `outWritten` pointer.
- **Row-major type cache** — `OdbcType` resolved once per column (not per cell); INTEGER/BIGINT still decode via frame offsets.
- **`ProtocolByteAccumulator` growth** — snaps past 64 KiB to the 1 MiB pool tier (cap 2) instead of 128/256/512 KiB orphans.
- **Typed lazy strings** — `toTypedColumnarFromWire(assumeLazyStrings:)` skips the LazyString pre-scan when the parse already used lazy mode.
- **Frame / stream / bulk micros** — single header peek in `BinaryFrameAccumulator`; `StreamingQuery` without `.map`; bulk UTF-8 avoids redundant `fromList`; async `executeQueryNamed` forwards `initialBufferBytes`.
- **`initialResultBufferBytes` → FFI** — connection option now seeds `callWithBuffer(initialSize:)` on sync/async/prepared/multi/catalog query paths (clamped by `maxResultBufferBytes`).
- **Row-major INTEGER/BIGINT decode** — uses the frame `ByteData` / LE helpers instead of allocating a `ByteData` view per cell.
- **Typed columnar fallback** — row-major / MULT non-columnar paths use `toTypedColumnarFromWire` (ODBC discriminants) instead of `_inferKind` scans.
- **Params scratch** — native helper scratch capacity raised to 256 KiB (shared with bulk); `StreamStartBatchedRequest` params use `TransferableTypedData` above 32 KiB.
- **`ProtocolByteAccumulator` free-list** — recycles up to four 64 KiB and two 1 MiB backings after growth / GC of fully transferred frames.
- **Multi-stream coalescer** — reuses growable row lists on open cursor when possible (avoids an extra `List.of` copy).
- **MULT → typed** — `parseBufferToTypedColumnar` decodes the first columnar v2 result-set payload directly (`peekFirstResultSetPayload`) instead of rematerializing through `QueryResult` + `toTypedColumnar`.
- **Bulk insert** — `asUint8List` keeps `BulkInsertBuilder.build()` payloads zero-copy on `bulkInsert` / `bulkInsertParallel`.

## [4.4.0] - 2026-07-23

### Fixed

- **Pub publish hook layout** — move `native_library_resolver.dart` to `lib/src/native_assets/` so `hook/` only contains `build.dart` (pub.dev rejects extra hook files while hooks remain experimental).
- **Multi-result stream `fetchSize`** — row-major `streamMultiStartBatched` / `streamMultiStartAsync` call `*_options` (wire=0) when the symbol exists so Dart's default `fetchSize` (1000) is honored instead of the legacy native default (100).
- **`streamQueryMulti` tag-2 coalesce** — continuation batches of the same SQL cursor merge into one `QueryResultMultiItem`, matching `executeQueryMultiFull` item semantics.

### Changed

- **Native Assets hook** — resolution prefers a newer (or equal) local release over `~/.cache/odbc_fast/<version>/`, honors `ODBC_FAST_PREFER_LOCAL_BUILD`, skips GitHub download for non-x64 arches (no flat arm64 assets yet), and verifies SHA-256 when a `<lib>.sha256` sidecar is published. Release workflow now uploads those sidecars; `library_loader` uses the same local-vs-cache prefer-local / mtime policy before Native Assets / PATH so runtime and hook agree on which on-disk binary wins. Unit coverage extended for loader path priority and hook download/skip/SHA mismatch contracts.
- **Capability guards** — requesting `ResultEncoding.columnar*`, non-default `TransactionAccessMode`, or per-txn `lockTimeout` without the matching native symbol now throws `UnsupportedFeatureError` instead of silently falling back to row-major / READ WRITE / engine default. `cancelStatement` remains a stub (`SQLSTATE 0A000`) mapped to `UnsupportedFeatureError` at the service layer; prefer `ConnectionOptions.queryTimeout`.
- **Async `streamQueryMulti`** — isolate path starts with `streamMultiStartAsync` and uses `streamPollAndFetch` (poll + fetch in one hop when ready).

### Performance

- **`streamQueryMulti` knobs** — additive `fetchSize` / `chunkSize` (defaults unchanged: 1000 / 64 KiB); each `streamFetch` seeds `bufferSize: chunkSize`.
- **`MultiStreamCoalescer` growable rows** — tag-2 continuations `addAll` into one growable row list instead of rematerializing with `List.of` per batch.
- **Async multi poll+fetch** — one isolate hop (`streamPollAndFetch`) when the stream is ready, instead of separate poll then fetch round-trips.
- **Multi-stream framing** — `frame_item` moves payload via `append`; producer channel depth is 2 so one frame can be pre-buffered while the consumer copies.
- **MULT writer** — buffered multi-result collect appends items into one growing MULT v2 buffer (`MultiResultWriter`) instead of `Vec` items + second encode. Small batches avoid realloc cascades via per-push `reserve`, payload `append` (move), and `reserve_similar` after the first encoded cursor.
- **Stream FFI copy** — `copy_current_batch_chunk` fills up to the caller's out buffer length (not an artificial `chunk_size` cap when `out` is larger). KPI is fewer FFI poll rounds when Dart's buffer exceeds the stored `chunk_size`; when `bufferSize == chunkSize` (the usual path) behavior matches the previous cap.
- **`executeQuery` one-shot** — no-param `executeQuery` uses the same FFI path as empty `executeQueryParamValues` (no batched stream drain + row stitch).
- **`TypedColumnFloat64`** — columnar float/double wire cells parse once into `Float64List` (+ bool text coerce for flag columns).
- **Stream frame ownership** — `ProtocolByteAccumulator.take` hands off views (zero-copy) instead of `Uint8List.fromList` on every frame.
- **`streamStartAsync` row-major** — admin async stream start ignores columnar repository defaults (same policy as `streamQuery`).
- **FFI/stream polish** — reused stream `outWritten`/`hasMore` and poll status pointers; small-param scratch (≤8 KiB) + skip alloc for empty params; `BulkInsertBuilder` ASCII text encode; ASCII fast-path in `decodeProtocolText`; `toQueryResult` keeps `columnsMetadata`; row→typed fallback uses wire ODBC kinds; `asyncGetResult` honors connection `lazyStrings`.
- **Row-shaped streaming** — `streamQuery` / `streamQueryNamed` / `streamQueryMulti` always request row-major wire even when the repository default is columnar, avoiding typed→row rematerialization. Use `streamQueryColumnar*` for columnar end-to-end.
- **`lazyStrings` on buffered parse** — `parseBufferToQueryResult` and `MultiResultParser` honor `ConnectionOptions.lazyStrings` (same as streams).
- **FFI scratch gate** — `callWithBuffer` uses the scratch pool for small seeds; transient + zero-copy only when `preferTransient` or `initialSize >= 32 KiB` (no longer gates on the 16 MiB max ceiling).
- **Columnar object columns** — decode into the final typed list once (no Object→typed second pass); datetime coerce avoids blind `replaceFirst`.
- **`serializeParams` ASCII** — ASCII string/decimal payloads write code units directly into the wire buffer (UTF-8 encode only for non-ASCII).
- **Isolate TransferableTypedData** — threshold aligned to 32 KiB (same as FFI zero-copy).
- **SqlPointerCache** — savepoints, catalog pair strings, and bulk table/column names reuse the SQL UTF-8 cache (no per-call `toNativeUtf8` + free).
- **FFI result buffer seed** — default `initialBufferSize` raised from 64 KiB to 256 KiB so typical medium frames succeed without a `-2` resize round-trip; streams should still pass `chunkSize` as `initialSize`.
- **Stream frame decode** — `decodeBatchedStreamFrame` uses `BinaryProtocolParser.parse` (direct columnar→row) instead of typed-columnar rematerialization; keep `streamQueryColumnar*` for typed end-to-end paths.
- **Multi-params FFI** — `execQueryMultiParams` reuses `_withParamsBuffer` (same alloc/free path as other param queries).
- **Local transaction begin** — `CachedConnection` caches canonical `engine_id` (single `SQL_DBMS_NAME`); begin uses thin detect (no max-name-len / catalog `SQLGetInfo`), a single connection lock for detect + isolation/access/lock/ autocommit, and `SavepointDialect::Sql92` / `SqlServer` no longer force `ENGINE_UNKNOWN` / hardcoded SQL Server for the isolation/lock matrix.
- **XA start / recover / resume** — same `engine_id` cache + single-lock path; XA handles store `&'static str` engine ids (no per-start `String` / full `DbmsInfo` snapshot).
- **FFI TransactionMaps** — `conn_id → txn_id` reverse index makes `has_active_for_connection` / checkin cleanup O(1).
- **Catalog / plugins / pool** — catalog FFI and plugin live lookup reuse cached `engine_id`; pool checkout warms the cache best-effort.

### Fixed

- **Session lock-timeout leak** — MySQL/MariaDB (`SET SESSION`), SQL Server (`SET LOCK_TIMEOUT`), SQLite (`PRAGMA busy_timeout`), and DB2 (`SET CURRENT LOCK TIMEOUT`) overrides are marked dirty and reset to the documented engine default on commit/rollback/drop and pool checkin. PostgreSQL `SET LOCAL` is unchanged (auto-resets with the transaction). Does not restore a custom pre-txn session value — only the engine default.

### Added

- **`example/native_assets_resolution_demo.dart`** — DSN-free probe of hook / `library_loader` resolution order, `ODBC_FAST_*` env vars, preferred on-disk path, and an `OdbcNative` load smoke check.
- **Async XA / 2PC** — isolate backend now supports the full `odbc_xa_*` lifecycle (`xaStart`, end/prepare/commit/rollback, recover, resume) with `xaId` worker affinity. `XaTransactionHandle` lifecycle methods are `Future<bool>` so sync and async backends share one API (`runInXaTransaction` / `runWithStart` already await; prefer those helpers over manual chaining).
- **Service XA recovery** — `IOdbcService.xaRecover` / `xaResumePrepared` promote the native recover APIs to the repository/service surface.
- **Parameterized streaming** — new FFI `odbc_stream_start_batched_params` / `_options` and async variants;  `streamQueryNamed` streams in batches when the symbol is present (buffered fallback on older binaries).
- **`IDialectService`** — UPSERT / RETURNING / session-init builders aggregated into `IOdbcService` (thin wrap over `OdbcDriverFeatures`).

### Fixed

- **CI Benchmark workflow** — `comparative_bench` no longer panics when the Criterion baseline `main` is missing from a cold/expired Actions cache. The job seeds with `--save-baseline main` on first run, compares with `--baseline main` thereafter, and uploads artifacts even when the bench step fails.
- **FFI pooled busy-count leaks** — `RunnableTargetGuard` restores pooled reservations when global-state re-lock fails after ODBC work (`runnable.rs` and all pooled call sites: bulk, catalog, capabilities, statement, sync query paths). Prevents pools stuck as permanently busy.
- **FFI transaction begin** — `TransactionBeginReservation` clears `transaction_begins_in_progress` on every exit path (including poisoned re-lock after ODBC begin).
- **FFI transaction commit vs savepoint** — concurrent savepoint clone no longer drops the transaction from the registry on `Arc::try_unwrap` failure; handle is restored for retry.
- **FFI streams** — `remove_stream` preserves `stream_id → conn_id` during fetch checkout; `reinsert_stream` drops the stream if the connection was cleaned up mid-fetch. Fixes orphan streams and wrong error routing after the first fetch.
- **FFI catalog cache** — column metadata cache hits require a live connection; stale entries for recycled pooled IDs are removed on checkin (`remove_payloads_with_conn_prefix`).
- **FFI XA** — `xa_end` / `xa_prepare` / one-phase commit / active rollback / prepared commit-rollback re-insert handles on driver failure; re-lock guards avoid dropping transitioned branches; `xa_read_buffer` rejects lengths above 64 bytes before allocation; `xa_start` / `xa_resume_prepared` roll back on XA ID allocation failure; invalid connection during `xa_start` now records a structured error instead of silent `0`.
- **FFI out-parameters on error** — `out_written` zeroed on all error paths in `odbc_execute`, `odbc_exec_query_multi*`, and `odbc_pool_get_state`; pool health check returns `-1` (not `0`) for invalid pool or internal lock failure.
- **FFI pool metrics** — `odbc_pool_get_state` `out_idle` now uses r2d2 idle count (aligned with `odbc_pool_get_state_json`).
- **FFI bulk insert** — row counts above `u32::MAX` return an error instead of truncating `rows_inserted`.
- **Columnar + prepared cache no FFI** — sync query paths (`params.rs`, `runnable.rs`) routed `ResultEncoding` columnar/compressed through a raw `Connection`, bypassing the per-connection statement LRU. All encodings now execute via `CachedConnection` when `statement-handle-reuse` is enabled.

### Performance

- **Block-fetch temporal cells** — Date/Time/Timestamp format without an intermediate `String`; Time stays inline in `CellBytes` (`SmallVec<[u8; 8]>`); Date/Timestamp use a pre-sized `Vec` move into the cell (no per-cell `clone`). Criterion A/B (`cell_reader/temporal_format_materialise`, 10k cells): Time ~56%, Date ~29%, Timestamp ~23% faster vs the legacy path.
- **UTF-16 → UTF-8 ASCII fast-path** — shared `engine::wide_text` short-circuits ASCII-only `SQL_C_WCHAR` cells (common NVARCHAR IDs/codes) without `String::from_utf16_lossy`; non-ASCII keeps the lossy U+FFFD contract. Wired into `cell_reader`, block-fetch, and columnar fetch. Criterion (`cell_reader/wide_text_to_utf8`): ~2.3–4.9× on ASCII lengths 8–4096; CJK fallback parity with legacy.
- **Row-major encode** — in-memory `RowBufferEncoder::encode_result` writes via `Vec::extend_from_slice` / `push` instead of the generic `Write` trait (spill path unchanged). Criterion (`encoder/row_major_vec_vs_writer`): ~11% (1k×10) to ~44% (10k×50) faster.
- **FFI metadata cache** — process-wide cache moved to a dedicated `RwLock` outside `GlobalState`; catalog hit/miss and enable/clear/stats no longer take the outer mutex for cache-only work (LRU maps remain internally synchronized).
- **FFI prepared statements** — statement map + ID allocator moved to `ffi::state::statements` (`Mutex`); prepare/execute/close/cancel no longer contend with pools/txn/XA on the residual `GlobalState` mutex. Disconnect and pool close still clean statements via `retain_statements_not_for_connection`. Synthetic `ffi_contention_bench` (with statement traffic): ~16–27% faster sharded vs monolithic at 1–8 threads.
- **FFI connection pools** — pool maps, pooled connections, busy counts, and ID allocators moved to `ffi::state::pools` (`Mutex`); checkout/checkin and every pooled query/stream busy-count bump no longer contend with transactions/XA on the residual `GlobalState` mutex. Cross-category cleanup (checkin/close/resize) still acquires `GLOBAL_STATE` first for transaction begin reservations, then pools. Synthetic `ffi_contention_bench` (with pool busy traffic) updated to match the sharded layout.
- **FFI local transactions** — transaction map, begin-in-progress set, and ID allocator moved to `ffi::state::transactions` (`Mutex`); begin/commit/rollback/ savepoint no longer contend with XA/env on the residual `GlobalState` mutex. Disconnect and pool checkin/close/resize nest `transactions → pools` for atomic begin-guard + cleanup.
- **FFI XA branches** — active/preparing/prepared maps and shared XA ID allocator moved to `ffi::state::xa` (`Mutex`); start/end/prepare/commit/rollback/resume no longer contend with env init on the residual `GlobalState` mutex. Residual `GlobalState` now holds only `env` (+ optional BCP connection strings).
- **Shared result encoding** — `encode_optional_cursor_with_encoding` unifies `ExecutionEngine` and `CachedConnection`; columnar fast path (`fetch_columnar_into` + `ColumnarEncoder`) works with prepared-handle reuse.
- **Per-query `fetch_size`** — sync execution propagates caller batch override to block fetch instead of always using `configured_batch_size()`.
- **Prepared-cache hit** — LRU lookup with `&str` avoids `sql.to_string()` on cache hit.
- **ODBC metadata** — `describe_and_plan_columns` uses one `col_data_type` call per column (no double describe + plan pass).
- **Row-major cells** — `CellBytes` (`SmallVec<[u8; 8]>`) keeps primitives inline without per-cell `Vec` heap headers.
- **Columnar compression** — streaming zstd in `ColumnarEncoder` writes directly to the output buffer with uncompressed fallback when compression does not shrink payload.
- **Query metrics** — fixed-bucket latency histogram (O(1) record) and `AtomicU64` error counter replace O(N) sorted latency inserts and mutex contention on the hot path.

### Changed

- Criterion benches extended for the new hot paths: temporal format A/B and wide-text ASCII vs lossy in `cell_reader_bench`; `row_major_vec_vs_writer` in `encoder_bench`; statement + pool busy traffic in `ffi_contention_bench`.
- Residual `GlobalState` holds only `env` (+ optional BCP connection strings); lock order docs updated (`GLOBAL_STATE` → xa → transactions → pools → connections → streams → statements → …).
- **Examples aligned to service API** — several demos now prefer `ServiceLocator` + `IOdbcService` over manual `OdbcRepositoryImpl` / raw native wiring: `multi_result_demo` (`executeQueryMultiFull` / `executeQueryMultiParamValues`), `named_parameters_demo` (`executeQueryNamed` / `prepareNamed`), `catalog_reflection_demo`, `dbms_info_demo` (`getConnectionDbmsInfo`), `run_in_transaction_demo`, `output_param_directions_demo`, and `oracle_ref_cursor_demo`. `xa_2pc_demo` adds a `runInXaTransaction` section; skip messages use `ODBC_TEST_DSN` / `ODBC_DSN`. `example/README.md` import matrix updated.
- **XA preserve-on-error Err size** — `end_preserving_*` / `*_preserving_*` helpers return `Box<(OdbcError, Handle)>` so Clippy `result_large_err` stays clean without changing FFI behaviour.
- **Dev dependency bumps** — `very_good_analysis` ^10.3.0; related package constraint refreshes (`code_assets`, `ffi`, `hooks`, `meta`, `opentelemetry`, `coverage`).
- **Docs hygiene** — dual-barrel / `runInXaTransaction` / GlobalState sharding claims aligned in `ARCHITECTURE`, `API_SURFACE` (100 exports, 32 KiB zero-copy), `CAPABILITIES`, `PERFORMANCE`, and PENDING; `ROADMAP_PENDENTES` collapsed to a pointer; added `doc/README.md` index; root `README.md` refreshed for **4.3.4** (replacing the stale 3.10.x “What's New” block); high-level API coverage names corrected (`ParamValue` / `executeQueryMultiParamValues` / `runInXaTransaction`; no fake service-level `xaStart` / `executeQueryParams`).

## [4.3.4] - 2026-06-18

### Fixed

- **Columnar zero-copy decompress** — `columnarDecompressWithNative` no longer uses a `const`/`deeply immutable` `Finalizable` token for `NativeFinalizer.attach` on decompressed blocks ≥ `zeroCopyResultThresholdBytes` (32 KiB). Aligns with `ffi_buffer_helper.dart`: mutable per-buffer owner + `Expando` lifetime. Fixes `Cannot attach NativeFinalizer to deeply immutable object` on `ResultEncoding.columnarCompressed` with large columns.
- **Flaky async init perf test** — `connection_core_test` no longer asserts a fixed 100 ms wall-clock budget for `initialize()` (worker spawn + ODBC init often exceeds that). Validates event-loop responsiveness during init instead.

### Added

- Regression tests (zero-copy ≥ 32 KiB and copy path below threshold) and zstd fixture `columnar_decompress_large_zstd.bin` for large columnar decompress.
- `releaseColumnarDecompressZeroCopyViewForTest` and `isColumnarDecompressZeroCopyViewForTest` for deterministic native cleanup and path assertions in tests.

### Changed

- Columnar and query-result zero-copy `NativeFinalizer.attach` pass `externalSize` for GC scheduling; columnar registers pending release only after a successful attach (avoids native leak on attach failure).
- Native-dependent columnar tests (`columnar_decompress_ffi_test`, `columnar_v2_zstd_golden_test`) use explicit `skip` instead of silent no-op passes.

## [4.3.3] - 2026-06-15

### Fixed

- Zero-copy FFI double-free (per-buffer Finalizable)

## [4.3.2] - 2026-06-15

### Fixed

- FFI export check script multiline lookup regex
- Benchmark CI test-helpers feature for bulk_operations_bench

## [4.3.1] - 2026-06-15

### Fixed

- rustfmt formatting for CI

## [4.3.0] - 2026-06-15

### Added

- **`package:odbc_fast/odbc_fast_native.dart`** — opt-in barrel for direct FFI and infrastructure surfaces (`NativeOdbcConnection`, `AsyncNativeOdbcConnection`, `OdbcRepositoryImpl`, `OdbcPoolFactory`, `AsyncError`, OpenTelemetry FFI, `DriverCapabilitiesMapper`). The main barrel stays domain- and service-oriented.
- **Segregated repository contracts** — `IConnectionRepository`, `IQueryRepository`, `ITransactionRepository`, `IPoolRepository`, and `IAdminRepository` exported from `odbc_fast.dart`; `IOdbcRepository` composes them without changing the aggregate method set.
- **`ServiceLocator` repository accessors** — `connectionRepository`, `queryRepository`, `transactionRepository`, `poolRepository`, and `adminRepository` for callers that depend on a narrow contract.
- **`TelemetryOdbcDecorators`** — factory helpers (`query`, `pool`, `transaction`, `admin`) to wrap sub-interfaces with capability-scoped telemetry instead of the aggregate `TelemetryOdbcServiceDecorator` only.
- **`BinaryProtocolParser`**, **`MultiResultParser`**, and **`MultiResultItem`** exported from `odbc_fast.dart` for advanced protocol consumers.
- **`DriverCapabilitiesMapper`** — infrastructure JSON → domain mapping for `DriverCapabilities` and `DbmsInfo` (via `odbc_fast_native.dart`).
- **Columnar v2 direct decode** — `BinaryProtocolParser` and stream decoders parse columnar v2 wire layouts straight into `TypedColumnarResult` where possible, avoiding row-major materialisation on the hot path.
- **Zero-copy columnar decompress** — `columnarDecompressWithNative` uses `NativeFinalizer` + `odbc_columnar_decompress_free` for large decompressed blocks (same threshold policy as query-result zero-copy).
- **`streamQueryMulti` encoding** — batched multi-result streaming passes the repository `defaultResultEncoding` wire code to `streamMultiStartBatched` / async equivalent (columnar on server profiles).
- **Examples** — `telemetry_decorators_demo.dart` (narrow `TelemetryOdbcDecorators` ISP), `stream_query_columnar_demo.dart` (`balancedServer` + `streamQueryColumnar`); `sub_interfaces_migration_demo.dart` extended with segregated repository getters.

### Changed

- **Public barrel split** — `odbc_fast.dart` no longer re-exports native connection types, `OdbcRepositoryImpl`, or OpenTelemetry FFI; README and `doc/API_SURFACE.md` document the two-entrypoint model.
- **`IOdbcRepository` source layout** — monolithic interface file replaced by focused `i_*_repository.dart` contracts; behaviour unchanged at the aggregate boundary.
- **Stream runners refactor** — `OdbcStreamRunner` delegates to `StreamQueryRunner`, `StreamColumnarRunner`, `StreamCapabilityPolicy`, `StreamErrorMapper`, and `StreamAsyncLifecycleRunner`.
- **Binary protocol module split** — columnar, row-major, cell decode, trailers, and stream frame helpers extracted from the monolithic parser for maintainability.
- **`doc/ARCHITECTURE.md`**, **`doc/API_SURFACE.md`**, and **`example/README.md`** aligned with segregated repositories, native barrel, and streaming decode paths.
- **Removed duplicate `telemetry_service.dart`** — use `itelemetry_service.dart` / `simple_telemetry_service.dart` (already exported from `odbc_fast.dart`).

### Performance

- **Rust streaming columnar batched fetch** — dedicated `batched_fetch` path and `streaming_session` for block-cursor reuse in batched streams.
- **`GlobalState` connections shard** — regular connection registry isolated in `ffi/state/connections.rs` so read-mostly handle lookups do not contend with pool, transaction, or statement state.
- **`GlobalState` stream shard** — stream handle registry isolated in `ffi/state/streams.rs` to reduce lock contention on high-concurrency streaming.
- **`ProtocolByteAccumulator`** — reusable Dart buffer for incremental stream framing; incoming chunks append once and frames materialize via `take` without per-chunk list growth on the hot path.
- **Native pool module split** — `pool_config` and `pool_health` extracted from the monolithic pool implementation.

### Breaking

- **Import migration for native/FFI types** — code that imported `NativeOdbcConnection`, `AsyncNativeOdbcConnection`, `OdbcRepositoryImpl`, `OdbcPoolFactory`, `AsyncError`, or `OpenTelemetryFFI` from `package:odbc_fast/odbc_fast.dart` must add `import 'package:odbc_fast/odbc_fast_native.dart';`. Examples and benchmarks were updated accordingly.

## [4.2.0] - 2026-06-12

### Added

- **`supports_native_bcp`** in `odbc_get_driver_capabilities` / `DbmsInfo.capabilities` JSON — reports compile-time + platform eligibility for SQL Server native BCP (`sqlserver-bcp` on Windows).
- **`DriverCapabilities.supportsNativeBcp`** and **`isNativeBcpAvailable`** — Dart mirrors for capability JSON plus the `ODBC_ENABLE_UNSTABLE_NATIVE_BCP` runtime guard.
- **Native BCP `Text` columns** — `sqlserver_bcp` binds `BulkColumnType::Text` via `SQLCHARACTER` (nullable via null bitmap).
- **`preferTransientFfiBufferForParams`** — sync parameterized query paths (`execQueryParams`, `execQueryMultiParams`, prepared `execute`) skip the scratch pool when param blobs are large so zero-copy results apply safely.
- **`odbc_stream_start_batched_options`** (native FFI) — batched cursor streaming with `ResultEncoding` wire layout (row-major, columnar v2, columnar compressed).
- **`streamQueryColumnarNative`** on `IOdbcRepository` extensions — explicit alias for columnar batched streaming.
- **`MULTI_STREAM_ITEM_TAG_RESULT_SET_BATCH` (tag `2`)** — continuation frames for per-cursor batched encoding in multi-result streaming.
- **`OdbcRepositoryState.defaultResultEncoding`** — `ServiceLocator` wires `recommendedResultEncoding` for `balancedServer` / `highThroughput`.
- **`CachedConnection::pool_session_reset`** and **`PooledConnectionWrapper::cached_mut`** — pooled FFI paths reuse prepared handles via `try_cached_legacy_params`.
- **`test/core/di/repository_profile_encoding_test.dart`** — profile default encoding contracts for `ServiceLocator` / `OdbcRepositoryImpl`.

### Changed

- **`zeroCopyResultThresholdBytes`** lowered from **64 KiB** to **32 KiB** when `odbc_release_buffer` resolves (ABI 1.1+).
- **`bulk_copy_from_memory`** — returns `UnsupportedFeature` with an explicit deferral message; use `bulk_copy_from_payload` (streaming BCP remains open work).
- **`streamQueryColumnar`** — requests columnar v2 on batched streaming FFI when available (`odbc_stream_start_batched_options`); falls back to row-major on older natives.
- **Multi-result streaming** — each ODBC result-set cursor is encoded in fetch-sized batches instead of full cursor materialisation.
- **`doc/PERFORMANCE.md`** — BCP capability JSON, Text column support, zero-copy threshold notes, columnar batched streaming semantics, automatic columnar defaults on server profiles, and pooled prepared-cache routing.
- **r2d2 pool connections** store `CachedConnection` so checkout retains the per-connection prepared-statement LRU.
- **`executeQueryParamValues` / `executeQueryParamBuffer`** — `resultEncoding` is optional; `null` applies the repository default (`columnar` on server presets via `ServiceLocator`).

## [4.1.1] - 2026-06-12

### Added

- **`test/infrastructure/native/bindings/ffi_exports_contract_test.dart`** — regression test that parses `odbc_exports.def` and verifies every `odbc_*` symbol has a Dart `lookup` (with documented exceptions for `otel_*` in `opentelemetry_ffi.dart` and `odbc_release_buffer` in `ffi_buffer_helper.dart`).
- **`isUnstableNativeBcpEnabled`** (`native_bcp_runtime.dart`) — Dart mirror of the native `ODBC_ENABLE_UNSTABLE_NATIVE_BCP` runtime guardrail.

### Changed

- **`doc/API_SURFACE.md`** — aligned with v4.1.0: ABI **1.1**, 96 exported symbols, `odbc_release_buffer`, batched streaming default, `streamQueryBuffer`, `recommendedResultEncoding`, and zero-copy threshold.
- **`streamQueryColumnar` dartdoc** on `IQueryService`, `IOdbcService`, and repository extensions — clarifies row-major `toTypedColumnar` conversion vs native columnar wire via `executeQueryColumnarParamValues`.
- **`doc/PERFORMANCE.md`** — `streamQueryColumnar` vs columnar wire paragraph; BCP runtime env documented with Dart helper reference.
- **`docs_contract_test.dart`** — stale-phrase guards and positive checks for `API_SURFACE.md` ABI 1.1 content.
- Stale ABI **1.0.0** example in `odbc_native.dart` updated to **1.1**.

## [4.1.0] - 2026-06-12

### Changed

- **CRUD bulk insert benchmark** — `test/performance/crud_latency_benchmark_test.dart` uses column-oriented `BulkInsertBuilder.addColumnInt32` / `addColumnText` instead of per-row `addRow`.
- **`bench_baselines/.gitignore`** — tracks `*.baseline.json` for regression compare while ignoring ephemeral `*.json` outputs.
- **Streaming C7 (batched default)** — `streamQuery` on `NativeOdbcConnection`, `AsyncNativeOdbcConnection`, and repository/service layers now routes through cursor-based batched streaming (`odbc_stream_start_batched`) instead of materialising the full result via `odbc_stream_start`. The `chunkSize` parameter is interpreted as `fetchSize` (rows per yielded chunk).
- **Repository streaming** — `streamNativeQueryWithFallback` no longer falls back to buffer-mode streaming; batched streaming is the only path.
- **Native multi-result streaming** — per-result-set encoding reuses `fetch_cursor_into_row_buffer` (block-cursor path when enabled).
- **Rust `execute_streaming`** — documented as legacy buffer-mode; shared `materialize_cursor_to_encoded` helper extracted. Prefer `execute_streaming_batched` / `start_batched_stream` for bounded memory.
- **FFI ABI version** bumped to **1.1** (additive: `odbc_release_buffer`).
- **`doc/PERFORMANCE.md`** — zero-copy FFI thresholds, async param transfer, and SQL Server `sqlserver-bcp` enablement notes.

### Added

- **`ResolvedOdbcUsageProfile.recommendedResultEncoding`** and
  **`ServiceLocator.recommendedResultEncoding`** — server presets (`balancedServer`, `highThroughput`) recommend `ResultEncoding.columnar` for analytics SELECT workloads; other presets keep row-major.
- **CRUD benchmark baseline export** — `test/performance/crud_latency_benchmark_test.dart` writes JSON when `BENCH_BASELINE_OUT` is set; reference baseline at `bench_baselines/crud-produto-5k.baseline.json`.
- **`scripts/run_dart_benchmarks.py --crud`** — runs the 5k columnar bulk CRUD lane and optional `--compare` against `crud-produto-5k.baseline.json`.
- **`streamQueryBuffer`** on sync and async native connections — explicit legacy buffer-mode streaming via `odbc_stream_start` for callers that need single-message accumulation or spill-to-disk semantics.
- **`odbc_release_buffer`** (native FFI, ABI 1.1) — releases buffers allocated with the host C `malloc` allocator.
- **Zero-copy FFI result subset** — `callWithBuffer` returns a `NativeFinalizer`-backed view for successful payloads ≥ 64 KiB when `odbc_release_buffer` resolves, avoiding the `Uint8List.fromList` copy on large query results.
- **`with_disconnect_cleanup`** (native) — centralises cross-map disconnect transitions ahead of further `GlobalState` lock sharding.
- **Transferable async param buffers** — `ExecuteQueryParamsRequest`, `ExecutePreparedRequest`, `ExecuteQueryMultiParamsRequest`, and `ExecuteAsyncStartParamsRequest` expose `withSerializedParams` factories that send large directed parameter blobs via `TransferableTypedData`.

### Breaking

- **Server usage profiles** — `OdbcUsageProfile.balancedServer` and `OdbcUsageProfile.highThroughput` now resolve `recommendedResultEncoding` to `ResultEncoding.columnar`. Per-query method defaults remain `ResultEncoding.rowMajor`; only callers that read `resolvedUsageProfile` / pass `recommendedResultEncoding` are affected. Opt back to row-major with `ResultEncoding.rowMajor` when benchmarking does not justify columnar for your driver.

## [4.0.1] - 2026-06-12

Patch confirming the 4.0 deprecation sweep is complete and removing the last
native `#[deprecated]` surfaces.

### Removed

- **`SecureBuffer::into_vec`** (native) — use `with_bytes` so sensitive bytes are zeroised on drop.
- **`COLUMNAR_DEFAULT_BATCH_SIZE`** (native) — unused re-export; use `block_fetch::configured_batch_size()` when batch sizing matters.

### Changed

- Example and doc comments updated to reference `executeQueryColumnarFromObjects` and `executeQueryParamValuesFromObjects` instead of removed 3.x APIs.
- `tool/generate_runners.py` no longer lists removed `getAsyncWorkerPoolStats`.

## [4.0.0] - 2026-06-12

Major breaking release completing the typed-parameter migration and removing
legacy Dart APIs deprecated since v3.9–v3.10. Native ABI, wire-format
(`MAGIC = 0x4F444243`, MULT v2), and exported Rust symbols are unchanged.

### Removed — breaking Dart API cleanup

- **Untyped `List<dynamic>` parameter surfaces** on `IQueryService`, `IOdbcService`, `IOdbcRepository`, telemetry decorators, and repository runners:
  - `executeQueryParams` → `executeQueryParamValues` or
    `executeQueryParamValuesFromObjects`
  - `executePrepared` → `executePreparedParamValues` or
    `executePreparedParamValuesFromObjects`
  - `executeQueryMultiParams` → `executeQueryMultiParamValues` or
    `executeQueryMultiParamValuesFromObjects`
  - `executeQueryColumnar` → `executeQueryColumnarParamValues` or
    `executeQueryColumnarFromObjects`
  - `executeQuery(sql, {params, connectionId})` no longer accepts `params`;
    use typed execute APIs or `executeQuery(sql, connectionId: id)` for
    parameterless convenience queries.
- **Deprecated connection overloads:** `executeQueryParamsFor`, `executeQueryColumnarFor`, and repository `executeQueryParamsFor`.
- **`QueryResultMulti.firstResultSet`** — use `firstResultSetOrNull` (distinguishes “no cursor” from “empty cursor”).
- **`MultiResultItem(...)` legacy factory** — use `MultiResultItemResultSet` / `MultiResultItemRowCount`.
- **`getAsyncWorkerPoolStats()`** — use `getWorkerPoolStats()` (`null` in sync mode).

### Added

- **`IQueryService` / `IOdbcService` typed bridges** in `i_query_service_extensions.dart`: `executeQueryParamValuesFromObjects`, `executePreparedParamValuesFromObjects`, `executeQueryMultiParamValuesFromObjects`, `executeQueryColumnarFromObjects` (exported from `package:odbc_fast/odbc_fast.dart` and re-exported via `ServiceLocator` for DI consumers).

### Migration guide (3.x → 4.0)

| 3.x (removed) | 4.0 replacement |
|---------------|-----------------|
| `executeQueryParams(id, sql, [1, 'a'])` | `executeQueryParamValuesFromObjects(id, sql, [1, 'a'])` or `executeQueryParamValues(id, sql, paramValuesFromObjects([...]))` |
| `executePrepared(id, stmt, [val], opts)` | `executePreparedParamValuesFromObjects(id, stmt, [val], opts)` |
| `executeQueryMultiParams(id, sql, params)` | `executeQueryMultiParamValuesFromObjects(...)` |
| `executeQuery(sql, params: [...], connectionId: id)` | `executeQueryParamValuesFromObjects(id, sql, [...])` |
| `result.firstResultSet` | `result.firstResultSetOrNull ?? QueryResult(...)` when a placeholder is required |
| `getAsyncWorkerPoolStats()` | `getWorkerPoolStats()` |

`QueryResult.rows` remains `List<List<dynamic>>`; use `QueryResultAccess` for
typed reads. Native low-level APIs (`NativeOdbcConnection.executeQueryParams`,
`executePrepared`) are unchanged.

### Changed — internal refactor (carried from 3.10.x prep, no ABI change)

Internal refactor and audit pass across the Rust native engine and Dart
layers. No public ABI, wire-format (`MAGIC = 0x4F444243`, MULT v2), or
exported-symbol changes. Behaviour is preserved; the work improves module
boundaries, test isolation, and maintainability.

### Changed — Dart clean architecture and service modularization

- **`OdbcService` split into capability delegates.** Query, pool, admin, and transaction orchestration move to `OdbcQueryService`, `OdbcPoolService`, `OdbcAdminService`, and `OdbcTransactionService`. `OdbcService` is now a thin façade that forwards each call; `IOdbcService` remains the aggregate contract for decorators and DI.
- **Domain types promoted out of infrastructure.** `ParamValue` (sealed), `DirectedParam`, `PoolOptions`, `DriverCapabilities`, `AsyncWorkerPoolStats`, `XaTransactionHandle`, and `SqlDataType` now live under `lib/domain/`. Infrastructure protocol modules delegate to or mirror these contracts at the FFI boundary.
- **`OdbcRepositoryImpl` decomposed into focused runners.** Connection, sync/prepared/multi query, stream, transaction, pool, admin, FFI dispatch, and result parsing each have a dedicated runner under `lib/infrastructure/repositories/runners/`, replacing a single monolithic implementation file.
- **`AsyncNativeOdbcConnection` split into `part` modules.** Worker lifecycle, channel dispatch, connection, pool, sync/async query, streaming, transactions, and stats are isolated in `async_*.dart` parts for easier navigation and review.
- **`NativeOdbcConnection` split into `part` modules.** Sync FFI connection, async/audit/metadata, transactions/XA, prepared/query/multi-result, catalog, pool/bulk, and streaming/dispose are isolated in `native_*.dart` parts; public API and behaviour unchanged.
- **`param_value.dart` split into `part` modules.** Wire encode/decode, typed conversion (`toParamValue`, `paramValuesFromObjects`), and literal validators are isolated in `param_value_wire.dart`, `param_value_conversion.dart`, and `param_value_validators.dart`; exports unchanged.
- **`odbc_native_query.dart` split into capability mixins.** Async execute, sync exec/multi + metrics/cache, catalog, prepare/execute, and bulk insert are isolated in `odbc_native_query_*.dart` parts; `OdbcNative` public API unchanged.
- **`bulk_insert_builder.dart` split into `part` modules.** Validation, public types, columnar storage, row API, and wire encoding are isolated in focused parts behind `_BulkInsertBuilderState`; builder behaviour unchanged.
- **`ParamValue` encoding (phases 2–3).** Domain sealed hierarchy with infrastructure two-pass wire encoding (pre-size, then single-buffer write). New typed entry points `executeQueryParamValues` / `executeQueryDirectedParams` route through the same FFI paths as the legacy APIs.
- **`QueryResultAccess` extension** on `QueryResult` adds low-risk typed row/column helpers (`columnIndex`, `cell`, `rowAsMap`, scalar getters) without changing underlying `List<dynamic>` storage.
- **`odbc_fast.dart` exports** extended for the new domain entities, helpers, and `SqlDataType`.
- **`TelemetryOdbcServiceDecorator` split into capability modules.** Query, pool, admin, and transaction instrumentation move to `TelemetryOdbcQueryDecorator`, `TelemetryOdbcPoolDecorator`, `TelemetryOdbcAdminDecorator`, and `TelemetryOdbcTransactionDecorator` with shared helpers in `telemetry_odbc_operations.dart`; the root decorator is a thin façade matching the `OdbcService` delegate layout.

### Changed — Rust native engine module splits

Monolithic engine and protocol files are split into cohesive submodules with
no intended behaviour change.

- **`ffi/`** — the ~10k-line `mod.rs` becomes a thin re-export root over `bulk`, `capabilities` (+ `helpers`), `catalog`, `connection`, `diagnostics`, `global`, `global_state`, `init`, `pool`, `query` (sync / async + `helpers`), `runnable`, `stream` (+ `helpers`), `statement`, `transaction`, and `xa`. Panic guards and `FfiError` codes (including `InternalLock` for poisoned runtime locks) stay ABI-stable.
- **`engine/core/execution/`** — replaces `execution_engine.rs` with `param_binding`, `result_encoding`, `multi_result_collect`, and focused unit tests.
- **`engine/streaming/`** — replaces `streaming.rs` with `chunk`, `columns`, `state`, `worker`, `multi_result`, and per-concern test modules.
- **`engine/transaction/`** — replaces `transaction.rs` with dialect SQL, savepoint handling, and isolation / access-mode / lock-timeout test suites.
- **`engine/xa/`** — replaces `xa_transaction.rs`; `xa_oci` wiring updated.
- **`protocol/bulk_insert/`** — replaces `bulk_insert.rs` with `common`, `legacy`, `v2`, and validation / round-trip test modules.
- **`protocol/param_value/`** — replaces `param_value.rs` with a `mod.rs` + `tests.rs` layout.
- **`plugins/detection.rs`** — driver / DBMS-name resolution extracted from `registry.rs`; registry focuses on registration and dispatch.
- **`plugins/oracle/`** — replaces monolithic `oracle.rs` with `catalog`, `type_catalog`, `session`, `bulk_loader`, `upsert`, `returning`, and focused unit tests.
- **`plugins/sqlserver/`** — replaces monolithic `sqlserver.rs` with `catalog`, `type_catalog`, `session`, `quoting`, `upsert`, `returning`, and tests.
- **`plugins/mysql/`** — replaces monolithic `mysql.rs` with `catalog`, `type_catalog`, `session`, `bulk_loader`, `upsert`, `returning`, and tests.
- **`engine/core/sqlserver_bcp/`** — replaces `sqlserver_bcp.rs` with `bound_column`, `execute`, `helpers`, `library`, `payload`, and tests.
- **`ffi/tests/query/`** — query FFI tests split into `async`, `prepare`, `sync`, `params`, and `timeout` modules under a thin `mod.rs` root.
- **`ffi/query/sync/`** — sync query FFI split into `exec`, `multi`, and `params` modules.

- **`plugins/postgres/`** — replaces monolithic `postgres.rs` with `catalog`, `type_catalog`, `session`, `bulk_loader`, `upsert`, `returning`, and tests.
- **`plugins/db2/`** — replaces monolithic `db2.rs` with `catalog`, `type_catalog`, `session`, `upsert`, `returning`, and tests.
- **`plugins/{snowflake,mariadb,sqlite,sybase}/`** — tier-2 dialect plugins split into `catalog`, `type_catalog`, `session`, `upsert`, `returning`, and focused unit tests; conflicting monolithic `*.rs` stubs removed in favour of directory modules (same hygiene as Oracle).
- **`lib/infrastructure/native/bindings/odbc_bindings.dart`** — FFI binding surface split into `part` modules (`connection`, `query`, `stream`, `transaction`, `xa`, `pool`, `types`); root library is a thin facade under 50 lines.
- **`test/infrastructure/native/async_connection/`** — monolithic `async_native_odbc_connection_test.dart` decomposed into behaviour-focused suites with shared `fake_workers.dart`.
- **`engine/transaction/`** — transaction lifecycle extracted to `lifecycle.rs`; dialect-specific `BEGIN` / isolation / access-mode SQL moves to `dialect_sql.rs` apply helpers; savepoint hooks stay in `savepoint.rs`.
- **`lib/infrastructure/native/isolate/`** — `message_protocol` and `worker_isolate` split into query, stream, transaction, pool, and helper `part` modules; root libraries remain thin re-export facades.
- **`lib/infrastructure/native/protocol/param_value.dart`** — wire encoding, domain conversion, and validators split into `part` modules; root library stays under 150 lines.
- **`lib/infrastructure/native/protocol/bulk_insert_builder.dart`** — validation, columnar/row builders, and wire encode helpers split into `part` modules; root library stays under 150 lines.
- **`lib/infrastructure/native/bindings/odbc_native.dart`** — query FFI surface split from monolithic `odbc_native_query.dart` into `part` modules (`query_sync`, `query_async`, `query_prepare`, `query_catalog`, `query_bulk`); no ABI or behaviour change.

### Security — FFI `unsafe` audit (wave 4)

- **`// SAFETY:` coverage closed on remaining production sites.** OCI XA function-pointer fields (`engine/xa_oci.rs`), SQL Server BCP type aliases (`engine/core/sqlserver_bcp/library.rs`), `OwnedPreparedStatement` transmute alignment (`handles/owned_prepared.rs`), and inner helper blocks in `ffi/capabilities/helpers.rs` and `ffi/query/helpers.rs`. Wave 4 also documents `OutputAwareParams::bind_parameters_to`, `DtcXaBranch::Send`, connection/query sync SQL parsing, and XA recover buffer copies.
- **Criterion baselines (no local bench run required).** Synthetic micro-bench snapshots and refresh workflow live in `native/odbc_engine/benches/baselines/README.md`; the directory starts empty and the reference baselines are captured by the `native_bench_baseline.yml` workflow on the Linux runner — do not commit noisy per-developer snapshots.

### Added — performance regression harness (wave 4)

- **`test/performance/crud_latency_benchmark_test.dart`** — gated CRUD latency benchmark for async worker paths; complements native Criterion baselines.

### Performance — bulk encoding, native parse, and async bulk transport

- **Columnar typed `BulkInsertBuilder` APIs.** `addColumnInt32`, `addColumnInt64`, `addColumnText`, `addColumnDecimal`, `addColumnBinary`, and `addColumnTimestamp` accept typed column buffers (`Int32List`, `Int64List`, `List<String>`, `List<Uint8List>`, …) instead of per-row `List<dynamic>`. Fixed-width columns bulk-copy into the wire buffer; nullable columns use an optional parallel `isNull` mask. Row-oriented `addRow` remains supported and produces identical payloads.
- **`BulkInsertBuilder.build()` two-pass wire encoding.** Phase 1 pre-encodes text/decimal payloads and sizes the BLK2 buffer; phase 2 writes into a single pre-allocated `Uint8List` (no growing `BytesBuilder` / `List<int>` on the hot path). Documented in `README.md` and `doc/PERFORMANCE.md`.
- **Rust bulk payload parse zero-copy path.** `BulkCellBytes` shares one `Arc<[u8]>` backing buffer per parsed Text/Binary column; legacy and v2 parsers slice cells without per-cell `Vec` clones. `bulk_rows_from_vecs` keeps manual and test construction ergonomic.
- **Async bulk insert uses `TransferableTypedData`.** `bulkInsertArray` and `bulkInsertParallel` worker requests carry bulk payloads as transferable byte buffers across isolates (same pattern as query/stream fetch).
- **CRUD latency benchmark scenarios expanded.** Gated harness now reports bulk payload build time vs FFI insert time separately, plus pool-backed `bulkInsertParallel` (`RUN_PERF_TESTS=1`).
- **`param_value_conversion.dart`** — domain helper for typed parameter migration at repository boundaries (complements phase-3 `ParamValue` APIs).

### Fixed — runtime hardening (native)

- **Lock poison handling.** Central `LOCK_POISONED` diagnostic, `internal_lock_error()`, and `lock_mutex()` helper in `error/mod.rs`; FFI returns `FfiError::InternalLock` (-5). Tracing and telemetry paths log and recover from poisoned `RwLock` instead of silent loss; regression test `test_lock_poisoning_recovery` added.
- **`encode_multi` non-panicking contract.** `try_encode_multi` is the fallible encoder; `encode_multi` logs overflow and returns an empty buffer rather than panicking. `encode_row_count_only` and v1 helpers follow the same pattern.

### Fixed — module hygiene and test stability

- **Duplicate plugin modules.** Removed conflicting monolithic `plugins/{oracle,snowflake,mariadb,sqlite,sybase}.rs` files in favour of directory modules; registry wiring unchanged.
- **`binary_protocol_fuzz_test` timing.** Per-iteration 100 ms budget and 30 s group timeout keep fuzz runs bounded in CI without false flakes from slow debug builds.

### Tests — FFI, E2E isolation, and Dart contract updates

- **E2E runner scripts.** `scripts/run_e2e_tests.ps1` and `scripts/run_e2e_tests.sh` load repo-root `.env`, map `RUN_SKIPPED_TESTS` to `ENABLE_SLOW_E2E_TESTS`, and run all 25 `e2e_*` integration suites (382 tests) with `--test-threads=1` and `--include-ignored`; `-Quick` / `--quick` skips slow stress paths.
- **FFI unit tests split** into `ffi/tests/{bulk,catalog,connection,diagnostics,errors,init,pool,query,stream,transaction,xa}` with shared `support.rs`; the `query` tree further splits into `async`, `prepare`, `sync`, `params`, and `timeout`. Maintenance scripts under `native/odbc_engine/scripts/` assist future splits.
- **E2E table isolation.** `unique_e2e_table(prefix)` generates pid + nanosecond + monotonic-counter names validated as SQL identifiers; `sql_drop_table_if_exists` is dialect-aware (SQL Server, Oracle, default `DROP TABLE IF EXISTS`). Bulk, benchmark, and FFI-regression E2E suites migrated off hard-coded table names to avoid parallel-run collisions.
- **ABI regression** — `abi_test.rs` pins `FfiError` layout, documented negative codes, `ParamDirection` `repr(u8)`, and MULT header constants.
- **Dart tests** — `mock_odbc_repository`, `i_query_service_extension_test`, `odbc_service_run_in_xa_transaction_test`, and `query_result_test` updated for typed-parameter APIs and `QueryResultAccess`.

[Unreleased]: https://github.com/cesar-carlos/dart_odbc_fast/compare/v5.1.0...HEAD
[5.1.0]: https://github.com/cesar-carlos/dart_odbc_fast/compare/v5.0.8...v5.1.0
[5.0.8]: https://github.com/cesar-carlos/dart_odbc_fast/compare/v5.0.7...v5.0.8
[5.0.7]: https://github.com/cesar-carlos/dart_odbc_fast/compare/v5.0.6...v5.0.7
[5.0.6]: https://github.com/cesar-carlos/dart_odbc_fast/compare/v5.0.5...v5.0.6
[5.0.5]: https://github.com/cesar-carlos/dart_odbc_fast/compare/v5.0.4...v5.0.5
[5.0.4]: https://github.com/cesar-carlos/dart_odbc_fast/compare/v5.0.3...v5.0.4
[5.0.3]: https://github.com/cesar-carlos/dart_odbc_fast/compare/v5.0.2...v5.0.3
[5.0.2]: https://github.com/cesar-carlos/dart_odbc_fast/compare/v5.0.1...v5.0.2
[5.0.1]: https://github.com/cesar-carlos/dart_odbc_fast/compare/v5.0.0...v5.0.1
[5.0.0]: https://github.com/cesar-carlos/dart_odbc_fast/compare/v4.6.0...v5.0.0
[4.6.0]: https://github.com/cesar-carlos/dart_odbc_fast/compare/v4.5.1...v4.6.0
[4.5.1]: https://github.com/cesar-carlos/dart_odbc_fast/compare/v4.5.0...v4.5.1
[4.5.0]: https://github.com/cesar-carlos/dart_odbc_fast/compare/v4.4.0...v4.5.0
[4.4.0]: https://github.com/cesar-carlos/dart_odbc_fast/compare/v4.3.4...v4.4.0
[4.3.4]: https://github.com/cesar-carlos/dart_odbc_fast/compare/v4.3.3...v4.3.4
[4.3.3]: https://github.com/cesar-carlos/dart_odbc_fast/compare/v4.3.2...v4.3.3
[4.3.2]: https://github.com/cesar-carlos/dart_odbc_fast/compare/v4.3.1...v4.3.2
[4.3.1]: https://github.com/cesar-carlos/dart_odbc_fast/compare/v4.3.0...v4.3.1
[4.3.0]: https://github.com/cesar-carlos/dart_odbc_fast/compare/v4.2.0...v4.3.0
[4.2.0]: https://github.com/cesar-carlos/dart_odbc_fast/compare/v4.1.1...v4.2.0
