# FFI API (C ABI) — `odbc_*`

Use the [export tables](../../doc/API_SURFACE.md#1-ffi--superfície-c-abi)
to look up a symbol. This guide explains selected call sequences. Check
[the FFI modules](../odbc_engine/src/ffi/) for the exact signatures and
[state registries](../odbc_engine/src/ffi/state/) for handle ownership.

## Lifecycle

### `odbc_init() -> int`

Initializes the async runtime and the ODBC environment.

- **Returns**: `0` on success; non‑zero on failure.

### `odbc_set_log_level(level: int) -> int`

Sets the log level for the native engine. Affects the `log` crate's max level filter.
A logger (e.g. env_logger) must be initialized by the host for output to appear.

- **level**: `0`=Off, `1`=Error, `2`=Warn, `3`=Info, `4`=Debug, `5`=Trace. Other values map to Off.
- **Returns**: `0` on success.

### `odbc_get_version(buffer, buffer_len, out_written) -> int`

Returns engine version as JSON for client compatibility checks.

- **Output**: UTF-8 JSON `{"api":"<cargo-package-version>","abi":"<abi-major>.<abi-minor>"}`.
  - **api**: package version from `Cargo.toml` via `ApiVersion::current()`.
  - **abi**: FFI contract version via `AbiVersion::current()`; bump on breaking changes.
- **Returns**: `0` on success; `-1` if buffer or out_written is null; `-2` if buffer too small.

### `odbc_validate_connection_string(conn_str, error_buffer, error_buffer_len) -> int`

Validates connection string format without connecting. Checks: non-empty, valid UTF-8,
at least one key=value pair, balanced braces. Does not verify driver availability
or server reachability.

- **Returns**: `0` if valid; `-1` if invalid (error message written to `error_buffer`).
- **error_buffer**: optional; if null or too small, returns -1 without writing.

### `odbc_connect(conn_str: *const c_char) -> unsigned int`

Creates a new ODBC connection and stores it in global state.

- **Returns**: `conn_id > 0` on success; `0` on failure.
- **Errors**: use `odbc_get_error(...)` / `odbc_get_structured_error(...)`.
- **Locking**: global state is used to resolve/register handles; the ODBC
  connection attempt runs outside the global mutex.

### `odbc_connect_with_timeout(conn_str: *const c_char, timeout_ms: unsigned int) -> unsigned int`

Creates a new ODBC connection with login timeout.

- **Returns**: `conn_id > 0` on success; `0` on failure.
- **timeout_ms**: login timeout in milliseconds. Current implementation maps
  `0` to a minimum timeout of `1` second.

### `odbc_disconnect(conn_id: unsigned int) -> int`

Disconnects and removes the connection. Also rolls back any active transactions
belonging to that connection.

- **Returns**: `0` on success; non‑zero on failure.
- **Locking**: transaction rollback and driver disconnect run outside the global
  mutex after the connection is removed from state.

## Audit logging

### `odbc_audit_enable(enabled: int) -> int`

Enables or disables in-memory audit event collection.

- **enabled**: `0` disables logging; non-zero enables logging.
- **Returns**: `0` on success; `-1` on failure.

### `odbc_audit_get_events(buffer, buffer_len, out_written, limit) -> int`

Returns audit events as a JSON array.

- **Returns**: `0` on success; `-1` on error; `-2` if `buffer` is too small.
- **limit**: max number of most recent events (`0` = all available).
- **Buffer contract**:
  - Caller provides `buffer` and `buffer_len`.
  - On success, `out_written` contains bytes copied.
  - On error, `out_written` is set to `0` when pointer is valid.

### `odbc_audit_clear() -> int`

Clears all in-memory audit events.

- **Returns**: `0` on success; `-1` on failure.

### `odbc_audit_get_status(buffer, buffer_len, out_written) -> int`

Returns audit status as a JSON object:

```json
{ "enabled": true, "event_count": 12 }
```

- **Returns**: `0` on success; `-1` on error; `-2` if `buffer` is too small.

## Query execution

### `odbc_exec_query(conn_id, sql, out_buffer, buffer_len, out_written) -> int`

Executes a query and writes the binary protocol into `out_buffer`.

- **Returns**: `0` on success; non‑zero on failure.
- **Buffer contract**:
  - Caller provides `out_buffer` and `buffer_len`.
  - On success, `out_written` is set to the required/used number of bytes.
  - If buffer is too small, the function returns an error (and sets last error).

### `odbc_exec_query_params(conn_id, sql, params_buffer, params_len, out_buffer, buffer_len, out_written) -> int`

Executes a **parameterized** query and writes the binary protocol into `out_buffer`.

- **Returns**: `0` on success; `-1` on error; `-2` if output buffer is too small.
- **Parameters**:
  - `params_buffer`: serialized `ParamValue` array (binary format). Use `NULL` or `params_len == 0` to run a non‑parameterized query (same as `odbc_exec_query`).
  - `params_len`: length of `params_buffer` in bytes.
- **Buffer contract**: same as `odbc_exec_query` for `out_buffer` / `buffer_len` / `out_written`.
- **ParamValue format**: each parameter is `[tag: 1 byte][len: 4 bytes LE][payload]`. Tags: `0` Null, `1` String, `2` Integer (i32), `3` BigInt (i64), `4` Decimal (UTF‑8), `5` Binary. NULL parameters are not supported for binding yet.

### `odbc_exec_query_params_options(conn_id, sql, params_buffer, params_len, result_encoding, out_buffer, buffer_len, out_written) -> int`

Additive variant of `odbc_exec_query_params` that lets Dart request a result
wire encoding.

- **`result_encoding`**: `0` row-major v1 (default), `1` columnar v2,
  `2` columnar v2 with per-column compression.
- **Compatibility**: callers must resolve this symbol dynamically and fall back
  to `odbc_exec_query_params` when unavailable.
- **Buffer contract**: same as `odbc_exec_query_params`; on `-2`,
  `out_written` is the required byte size so clients can retry with the exact
  capacity.

### `odbc_exec_query_multi(conn_id, sql, out_buffer, buffer_len, out_written) -> int`

Executes **batch SQL** (e.g. multiple statements, stored procedures) and returns a **multi-result** binary buffer.

- **Returns**: `0` on success; `-1` on error; `-2` if buffer too small.
- **Output format**: `[count: 4 bytes LE][foreach item: tag(1) + len(4) LE + payload]`. Tag `0` = result set (payload = standard binary protocol); tag `1` = row count (payload = 8 bytes i64 LE). All results are returned via full `SQLMoreResults` iteration (batch SQL, stored procedures, multiple statements).

### `odbc_exec_query_multi_params(conn_id, sql, params_buffer, params_len, out_buffer, buffer_len, out_written) -> int`

Parameterized variant of `odbc_exec_query_multi`.

- **Returns**: `0` on success; `-1` on error; `-2` if buffer too small.
- **Parameters**: serialized `ParamValue` array; `NULL` / `params_len == 0`
  runs without parameters.
- **OUTPUT/INOUT**: not supported on this entry point. Use the directed-OUT
  flow (`odbc_exec_query` with the DRT1 envelope) when output parameters are
  needed.
- **Output format**: same multi-result envelope as `odbc_exec_query_multi`.

### Async Execute (poll-based)

### `odbc_execute_async(conn_id, sql) -> unsigned int`

Starts non-blocking execution and returns a `request_id`.

- **Returns**: `request_id > 0` on success; `0` on failure.

### `odbc_execute_async_params(conn_id, sql, params_buffer, params_len) -> unsigned int`

Starts non-blocking parameterized execution and returns a `request_id`.

- **Returns**: `request_id > 0` on success; `0` on failure.
- **Parameters**:
  - `params_buffer`: serialized `ParamValue` array. Use `NULL` or
    `params_len == 0` for no parameters.
  - `params_len`: length of `params_buffer` in bytes.
- **Compatibility**: Dart treats this symbol as optional and falls back to
  the existing worker execution path when an older native library does not
  export it.

### `odbc_execute_async_params_options(conn_id, sql, params_buffer, params_len, result_encoding) -> unsigned int`

Additive variant of `odbc_execute_async_params` that lets callers request a
result wire encoding.

- **Returns**: `request_id > 0` on success; `0` on failure.
- **`result_encoding`**: `0` row-major v1 (default), `1` columnar v2,
  `2` columnar v2 with per-column compression. Invalid encoding codes fall
  back to row-major.
- **Compatibility**: callers must resolve this symbol dynamically and fall
  back to `odbc_execute_async_params` when unavailable.

### `odbc_async_poll(request_id, out_status) -> int`

Polls request status. For a failed query, [the poll implementation](../odbc_engine/src/ffi/query/async.rs)
stores the structured error on the originating connection and in the legacy
global slot. Capture SQLSTATE and the native code at this call. A successful
poll can report a failed query in `out_status`.

- **Returns**: `0` on success; `-1` on invalid request or pointer.
- **out_status**:
  - `0`: pending
  - `1`: ready (result available via `odbc_async_get_result`)
  - `-1`: completed with error
  - `-2`: cancelled

### `odbc_async_get_result(request_id, out_buffer, buffer_len, out_written) -> int`

Retrieves the binary result for a completed async request.

- **Returns**: `0` on success; `-1` on error/invalid request; `-2` if buffer too small.
- On `-2`, the request result is preserved for retry. Newer builds set
  `out_written` to the required size when it is known.

### `odbc_async_cancel(request_id) -> int`

Best-effort cancellation of a pending async request.

- **Returns**: `0` on success; `-1` if request is unknown.

### `odbc_async_free(request_id) -> int`

Releases resources associated with an async request.

- **Returns**: `0` on success; `-1` if request is unknown.

### Prepare / Execute / Cancel / Close (timeout support)

Workflow: `odbc_prepare` → `odbc_execute` (possibly multiple times) → `odbc_close_statement`. Optional `odbc_cancel` to request cancellation (see limitations below).

#### `odbc_prepare(conn_id, sql, timeout_ms) -> unsigned int`

Prepares a statement with optional query timeout.

- **Returns**: `stmt_id > 0` on success; `0` on failure.
- **conn_id**: accepts either a regular connection ID (`odbc_connect`) or a pooled
  connection ID (`odbc_pool_get_connection`).
- **timeout_ms**: `0` = no timeout; otherwise timeout in milliseconds. Uses ODBC `SQL_ATTR_QUERY_TIMEOUT` where supported (e.g. SQL Server, PostgreSQL).

#### `odbc_execute(stmt_id, params_buffer, params_len, timeout_override_ms, fetch_size, out_buffer, buffer_len, out_written) -> int`

Executes a prepared statement. Same output contract as `odbc_exec_query` / `odbc_exec_query_params`.

- **Returns**: `0` on success; `-1` on error; `-2` if output buffer too small.
- **params_buffer** / **params_len**: Serialized `ParamValue` array; use `NULL` / `0` for no parameters.
- **timeout_override_ms**: Precedence rule:
  - `0` → use timeout from `odbc_prepare` (or none if prepare used `0`).
  - `> 0` → override: use this value (in ms); minimum effective is 1 second.
- **Example**: `odbc_prepare(..., 30000)` + `odbc_execute(..., 2000, ...)` → 2 s timeout for this execution.
- **fetch_size**: optional execution fetch hint (`0` = default behavior).

#### `odbc_cancel(stmt_id) -> int`

Requests cancellation of a statement **currently executing**. **Limitation**: Full cancel (ODBC `SQLCancel`) requires an active ODBC statement handle. The prepare/execute flow is synchronous and does not hold a persistent statement handle during execution; cancel is planned for when async execution or streaming-with-cancel is implemented. **Workaround**: Use query timeout (`odbc_prepare` with `timeout_ms`, or `odbc_connect_with_timeout`) to bound execution time.

**Timeout vs cancel semantics**:
- **Timeout**: Set before execution; the driver aborts the query after the specified duration. Supported by SQL Server, PostgreSQL, and others via `SQL_ATTR_QUERY_TIMEOUT`.
- **Cancel**: Requested during execution; requires the caller to invoke cancel while another thread holds the executing statement. Not yet supported in the current synchronous prepare/execute flow.

#### `odbc_close_statement(stmt_id) -> int`

Closes the prepared statement and releases resources. **Returns**: `0` on success; non‑zero on failure (e.g. invalid `stmt_id`). Statements for a connection are also removed when that connection is disconnected.

#### `odbc_clear_all_statements() -> int`

Closes all tracked prepared statements and clears statement state.

- **Returns**: `0` on success; non-zero on failure.

**Statement handle reuse (default ON since the Unreleased perf follow-ups)**:
the `statement-handle-reuse` feature is now part of `default` in
`odbc_engine`. Each `CachedConnection` keeps a per-connection LRU of
`OwnedPreparedStatement` — an RAII guard that confines the
`mem::transmute` used to fabricate a `'static` lifetime for
`Prepared<StatementImpl<'_>>` in a single point of `unsafe`. Drop order
is enforced by field declaration order in `CachedConnection`
(`stmt_cache` declared before `conn`); a unit test
(`from_borrowed_transmute_size_invariant_holds`) trips if a future
`odbc-api` release changes the layout of `Prepared`. To opt out of the
reuse path (and the `block-cursor-fetch` path below) use
`default-features = false, features = ["test-helpers", "observability"]`.

**Block-cursor fetch (default ON)**: the `block-cursor-fetch` feature is
also part of `default` now. Cursor fetch routes through
`engine::core::block_fetch::fetch_rows_into` (`BlockCursor` +
`ColumnarAnyBuffer`) for queries whose columns can be pre-bound; LOBs and
`WLONGVARCHAR` columns without an advertised max length transparently
fall back to the legacy `cursor.next_row()` path. Batch size honours the
`ODBC_FAST_BLOCK_FETCH_BATCH` environment variable (default `256`,
invalid values fall back to the default) and is cached via `OnceLock`
so `std::env::var` is not consulted on every query. A direct column-major
path (`engine::core::columnar_fetch::fetch_columnar_into`) populates
`RowBufferV2` directly when columnar encoding is requested and the
result is not FOR JSON, skipping the row-major intermediate.

## Streaming (chunked copy-out over FFI)

Streaming provides a way to fetch a large encoded result in pieces without
allocating a huge buffer on the Dart side.

**Two modes:**

1. **Buffer mode** (`odbc_stream_start`): Executes the query, encodes the full
   result, then yields fixed-size chunks. Bounded memory on the Dart side.
   When `ODBC_STREAM_SPILL_THRESHOLD_MB` is set (>0), large results spill to
   temp file; engine reads in chunks without holding full result in memory.
   The global FFI state lock is used only for connection lookup and stream
   registration, not while `prepare`, `execute`, cursor reads, or spill encoding
   are running.

2. **Batched mode** (`odbc_stream_start_batched`): Cursor-based batching. Fetches
   `fetch_size` rows per batch, encodes each batch, and stores only the next
   batch in `BatchedStreamingState`. Memory is bounded in both Rust and Dart.
   HandleManager lock is used briefly to resolve the connection handle; stream
   execution then proceeds on the connection lock.

3. **Async batched mode** (`odbc_stream_start_async` + `odbc_stream_poll_async`):
   same cursor-based batching behavior as batched mode, but with explicit
   poll-based lifecycle and non-blocking readiness check before fetch.

All modes use the same `odbc_stream_fetch` and `odbc_stream_close` APIs.

### `odbc_stream_start(conn_id, sql, chunk_size) -> unsigned int`

Executes `sql`, encodes the entire result to the binary protocol, and creates a
stream handle that can be consumed in chunks (buffer mode).

- **Returns**: `stream_id > 0` on success; `0` on failure.
- **chunk_size**: bytes per FFI chunk; `0` = default (1024).

### `odbc_stream_start_batched(conn_id, sql, fetch_size, chunk_size) -> unsigned int`

Starts **cursor-based batched** streaming. Fetches up to `fetch_size` rows per
batch; each batch is then chunked into `chunk_size`-byte pieces for `odbc_stream_fetch`.

- **Returns**: `stream_id > 0` on success; `0` on failure.
- **fetch_size**: rows per batch (engine-side); `0` = default (100).
- **chunk_size**: bytes per FFI chunk; `0` = default (1024).

### `odbc_stream_start_async(conn_id, sql, fetch_size, chunk_size) -> unsigned int`

Starts **poll-based async batched** streaming. Execution/fetching runs in a
background worker. Use `odbc_stream_poll_async` to observe readiness.

- **Returns**: `stream_id > 0` on success; `0` on failure.
- **fetch_size**: rows per batch (engine-side); `0` = default (100).
- **chunk_size**: bytes per FFI chunk; `0` = default (1024).

### `odbc_stream_poll_async(stream_id, out_status) -> int`

Polls async stream lifecycle status.

- **Returns**: `0` on success; `-1` on invalid stream or null pointer.
- **out_status**:
  - `0`: pending (not ready for fetch yet)
  - `1`: ready (one or more chunks available through `odbc_stream_fetch`)
  - `2`: done (no more data)
  - `-1`: error
  - `-2`: cancelled

Recommended flow:
1. `odbc_stream_start_async(...)`
2. loop `odbc_stream_poll_async(...)`
3. when status is `1`, call `odbc_stream_fetch(...)`
4. when status is `2`, stop and call `odbc_stream_close(...)`

### `odbc_stream_fetch(stream_id, out_buffer, buffer_len, out_written, out_has_more) -> int`

Fetches the next chunk. Works for both buffer and batched streams.

- **Returns**: `0` on success; non‑zero on failure.
- On success:
  - `out_written` is set to the bytes written for this chunk (may be `0` on EOF).
  - `out_has_more` is set to `1` if there is more, otherwise `0`.
- If the function returns `-2`, the stream offset is not advanced; retry with a
  larger buffer to receive the same chunk.
- Chunks are copied directly into `out_buffer`; the FFI fetch path does not
  allocate an intermediate chunk buffer.

### `odbc_stream_cancel(stream_id) -> int`

Requests cancellation of a stream. Supported for batched and async-batched
streams; buffer-mode streams (`odbc_stream_start`) treat cancel as no-op.

- **Returns**: `0` on success; non‑zero if `stream_id` is invalid.
- After cancel, `odbc_stream_fetch` will eventually return `out_has_more = 0`.

### `odbc_stream_close(stream_id) -> int`

Releases the stream state (buffer or batched).

### `odbc_stream_multi_start_batched(conn_id, sql, chunk_size) -> unsigned int`

Starts a streaming multi-result batch. Each chunk emitted by
`odbc_stream_fetch` carries one frame:

```
[tag: u8] [len: u32 LE] [payload: len bytes]
```

- `tag = 0` payload is a `binary_protocol` row-buffer.
- `tag = 1` payload is `i64 LE` row count.

Decode incrementally with `MultiResultStreamDecoder` (Dart) as bytes
accumulate. Reuses `odbc_stream_fetch`, `odbc_stream_cancel`, and
`odbc_stream_close`.

- **Returns**: `stream_id > 0` on success; `0` on failure or when the
  loaded native library predates v3.3.0.

### `odbc_stream_multi_start_async(conn_id, sql, chunk_size) -> unsigned int`

Async variant of `odbc_stream_multi_start_batched`. Status is observable
through the existing `odbc_stream_poll_async`; data flows via
`odbc_stream_fetch`.

- **Returns**: `stream_id > 0` on success; `0` on failure or when the
  loaded native library predates v3.3.0 (or lacks the async variant).

### Dart/worker usage (poll-based async stream)

```dart
final streamId = native.streamStartAsync(connId, sql);
if (streamId == null || streamId == 0) throw Exception(native.getError());

while (true) {
  final status = native.streamPollAsync(streamId);
  if (status == 0) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
    continue;
  }
  if (status == 2) break; // done
  if (status == -1 || status == -2 || status == null) {
    throw Exception(native.getError());
  }
  final chunk = native.streamFetch(streamId);
  // decode/process chunk
}
native.streamClose(streamId);
```

## Catalog / Metadata

Catalog functions use `INFORMATION_SCHEMA` (TABLES, COLUMNS) and return the same
binary protocol as `odbc_exec_query`. Decode with `BinaryProtocolDecoder`.
Connection lookup, cache lookup, and metrics/error writes use global state;
metadata SQL execution runs outside the global mutex.

### Metadata cache controls

#### `odbc_metadata_cache_enable(max_size, ttl_secs) -> int`

Configures metadata cache capacity and TTL (seconds).

- **Returns**: `0` on success; non-zero on failure.
- **max_size**: number of cache entries (`0` keeps current/default behavior).
- **ttl_secs**: entry TTL in seconds (`0` keeps current/default behavior).

#### `odbc_metadata_cache_stats(buffer, buffer_len, out_written) -> int`

Returns cache statistics as UTF-8 JSON.

- **Returns**: `0` on success; `-1` on error; `-2` if `buffer` is too small.

#### `odbc_metadata_cache_clear() -> int`

Clears metadata cache entries.

- **Returns**: `0` on success; non-zero on failure.

### `odbc_catalog_tables(conn_id, catalog, schema, out_buffer, buffer_len, out_written) -> int`

Lists tables from `INFORMATION_SCHEMA.TABLES`.

- **Returns**: `0` on success; `-1` on error; `-2` if buffer too small.
- **catalog** / **schema**: `NULL` or empty = no filter. Non-empty UTF‑8
  null‑terminated strings filter by `TABLE_CATALOG` / `TABLE_SCHEMA`.
- **Output**: Standard binary protocol (columns: TABLE_CATALOG, TABLE_SCHEMA,
  TABLE_NAME, TABLE_TYPE; only BASE TABLE and VIEW).

### `odbc_catalog_columns(conn_id, table, out_buffer, buffer_len, out_written) -> int`

Lists columns for a table from `INFORMATION_SCHEMA.COLUMNS`.

- **Returns**: `0` on success; `-1` on error; `-2` if buffer too small.
- **table**: UTF‑8 null‑terminated. Use `"TABLE_NAME"` or `"schema.TABLE_NAME"`.
- **Output**: Standard binary protocol (columns: TABLE_CATALOG, TABLE_SCHEMA,
  TABLE_NAME, COLUMN_NAME, ORDINAL_POSITION, DATA_TYPE, IS_NULLABLE).

### `odbc_catalog_type_info(conn_id, out_buffer, buffer_len, out_written) -> int`

Returns distinct data types from `INFORMATION_SCHEMA.COLUMNS` (minimal type
info; not full ODBC `SQLGetTypeInfo`).

- **Returns**: `0` on success; `-1` on error; `-2` if buffer too small.
- **Output**: Standard binary protocol (single column: `type_name`).

### `odbc_catalog_primary_keys(conn_id, table, out_buffer, buffer_len, out_written) -> int`

Lists primary keys for a table from `INFORMATION_SCHEMA`.

- **Returns**: `0` on success; `-1` on error; `-2` if buffer too small.
- **table**: UTF‑8 null‑terminated. Use `"TABLE_NAME"` or `"schema.TABLE_NAME"`.
- **Output**: Standard binary protocol (columns: TABLE_NAME, COLUMN_NAME, 
  ORDINAL_POSITION, CONSTRAINT_NAME).
- **Query**: Joins `TABLE_CONSTRAINTS` and `KEY_COLUMN_USAGE` where `CONSTRAINT_TYPE = 'PRIMARY KEY'`.

### `odbc_catalog_foreign_keys(conn_id, table, out_buffer, buffer_len, out_written) -> int`

Lists foreign keys for a table from `INFORMATION_SCHEMA`.

- **Returns**: `0` on success; `-1` on error; `-2` if buffer too small.
- **table**: UTF‑8 null‑terminated. Use `"TABLE_NAME"` or `"schema.TABLE_NAME"`.
- **Output**: Standard binary protocol (columns: CONSTRAINT_NAME, FROM_TABLE, 
  FROM_COLUMN, TO_TABLE, TO_COLUMN, UPDATE_RULE, DELETE_RULE).
- **Query**: Joins `REFERENTIAL_CONSTRAINTS` and `KEY_COLUMN_USAGE` to resolve 
  FK references.

### `odbc_catalog_indexes(conn_id, table, out_buffer, buffer_len, out_written) -> int`

Lists indexes for a table from `INFORMATION_SCHEMA`.

- **Returns**: `0` on success; `-1` on error; `-2` if buffer too small.
- **table**: UTF‑8 null‑terminated. Use `"TABLE_NAME"` or `"schema.TABLE_NAME"`.
- **Output**: Standard binary protocol (columns: INDEX_NAME, TABLE_NAME, COLUMN_NAME, 
  IS_UNIQUE, IS_PRIMARY, ORDINAL_POSITION).
- **Query**: Returns indexes derived from `TABLE_CONSTRAINTS` (PRIMARY KEY and UNIQUE 
  constraints). Does not include non-unique indexes created outside of constraints.
- **Note**: Full index metadata (including non-unique indexes) requires database-specific 
  queries (e.g., `sys.indexes` for SQL Server, `pg_indexes` for PostgreSQL).

## Transactions

Transactions are implemented with:

- Autocommit control (`set_autocommit(false/true)`)
- `commit()` / `rollback()`
- Isolation level applied via SQL‑92:
  `SET TRANSACTION ISOLATION LEVEL <READ COMMITTED | ...>`

### `odbc_transaction_begin(conn_id, isolation_level, savepoint_dialect) -> unsigned int`

Begins a transaction for an existing connection.

Isolation levels (ODBC mapping):

- `0`: ReadUncommitted
- `1`: ReadCommitted
- `2`: RepeatableRead
- `3`: Serializable

Savepoint dialect (determines SQL syntax for savepoints):

- `0`: Auto — resolved at runtime via `SQLGetInfo(SQL_DBMS_NAME)`. SQL Server resolves to `SqlServer`; everything else to `Sql92`. **Recommended default since v3.1**.
- `1`: SQL Server (SAVE TRANSACTION, ROLLBACK TRANSACTION)
- `2`: SQL-92 (SAVEPOINT, ROLLBACK TO SAVEPOINT, RELEASE SAVEPOINT) — PostgreSQL, MySQL, etc.

Returns `txn_id > 0` on success; `0` on failure.

This entry-point delegates internally to `odbc_transaction_begin_v2` with
`access_mode = 0` (ReadWrite). The v1 ABI is preserved byte-for-byte.

### `odbc_transaction_begin_v2(conn_id, isolation_level, savepoint_dialect, access_mode) -> unsigned int`

Same lifecycle as `odbc_transaction_begin` plus the SQL-92 access-mode
hint. Added in v3.4.

`access_mode`:

- `0`: ReadWrite (default; engine default everywhere — no `SET` is emitted).
- `1`: ReadOnly. PostgreSQL / MySQL / MariaDB / DB2 / Oracle emit
  `SET TRANSACTION READ ONLY`. SQL Server / SQLite / Snowflake silently
  no-op (logged at debug); enforce with `DENY` grants instead.

Returns `txn_id > 0` on success; `0` on failure. Delegates to
`odbc_transaction_begin_v3` with `lock_timeout_ms = 0`.

### `odbc_transaction_begin_v3(conn_id, isolation_level, savepoint_dialect, access_mode, lock_timeout_ms) -> unsigned int`

Same lifecycle as `_v2` plus a per-transaction lock timeout. Added in v3.5.

`lock_timeout_ms` (`0` = engine default; any positive value is the
maximum number of milliseconds a statement inside the transaction
will wait for a lock):

- SQL Server: `SET LOCK_TIMEOUT <ms>`.
- PostgreSQL: `SET LOCAL lock_timeout = '<ms>ms'` (auto-resets on commit/rollback).
- MySQL / MariaDB: `SET SESSION innodb_lock_wait_timeout = <s>` (sub-second values **round UP to 1 s** so the bound is never silently relaxed).
- DB2: `SET CURRENT LOCK TIMEOUT <s>` (same rounding policy).
- SQLite: `PRAGMA busy_timeout = <ms>`.
- Oracle / Snowflake / others: silently no-op (logged at debug); use per-statement options instead.

Returns `txn_id > 0` on success; `0` on failure.

### `odbc_transaction_commit(txn_id) -> int`

Attempts commit. See the completion statuses below.

### `odbc_transaction_rollback(txn_id) -> int`

Attempts rollback. Both operations use the [same completion contract](../odbc_engine/src/ffi/transaction.rs).

| Status | Local handle | Caller action |
| --- | --- | --- |
| `0` | Consumed | Completion succeeded. |
| `1` | Consumed or invalid ID | Preserve diagnostics and reconcile an unknown database outcome. |
| `2` | Retained | Busy. Keep affinity and retry completion only when available. |

Missing evidence does not establish a terminal status. See the
[transaction tests](../../doc/Features/transactions.md).

## XA / 2PC

X/Open distributed-transaction lifecycle for engines that support
2PC at the SQL level:

| Engine | Status |
| ------ | ------ |
| PostgreSQL, MySQL/MariaDB, DB2 | Full SQL-level 2PC (`xa_start` → `xa_prepare` → Phase 2 commit/rollback) |
| Oracle 10g+ | `DBMS_XA` PL/SQL path (production default through any Oracle ODBC driver) |
| SQL Server | MSDTC enlistment on Windows with `--features xa-dtc`; advanced `Reenlist` / RM recovery remains operational scope |
| SQLite / Snowflake / others | `UnsupportedFeature` — no 2PC |

Optional OCI XA (`xa-oci` Cargo feature) is scaffolded in `xa_oci.rs` as a
future alternative if the underlying `OCIServer*` handle becomes reachable;
deployments should use the `DBMS_XA` path documented in `example/xa_2pc_demo.dart`.

### `odbc_xa_start(conn_id, format_id, gtrid_ptr, gtrid_len, bqual_ptr, bqual_len) -> unsigned int`

Start a new XA branch on `conn_id` with the given XID components
(`gtrid` 1..64 bytes; `bqual` 0..64 bytes; `null + 0` accepted as
empty bqual). Returns `xa_id > 0` on success; `0` on failure.

### `odbc_xa_end(xa_id) -> int`

Detach the branch from the connection. Required before `xa_prepare`.
Returns `0` on success; non-zero on failure.

### `odbc_xa_prepare(xa_id) -> int`

Phase 1 of 2PC. Promotes the branch from `Idle` to `Prepared`.

### `odbc_xa_commit_prepared(xa_id) -> int`

Phase 2 commit on a previously prepared branch.

### `odbc_xa_rollback_prepared(xa_id) -> int`

Phase 2 rollback on a previously prepared branch.

### `odbc_xa_commit_one_phase(xa_id) -> int`

1RM optimisation: fuse `xa_end` + `xa_commit(TMONEPHASE)` for the
case where this branch is the sole RM in the global transaction.
**Only safe when no other RM has enlisted.**

### `odbc_xa_rollback_active(xa_id) -> int`

Roll back an Active branch (no PREPARE issued). No recovery path
exists after this call.

### `odbc_xa_recover_count(conn_id) -> int`

Step 1 of crash recovery: query the engine for prepared XIDs and
cache the result on the calling thread. Returns the count
(`-1` on failure). PostgreSQL reads `pg_prepared_xacts`; MySQL/MariaDB/DB2
run `XA RECOVER`.

### `odbc_xa_recover_get(index, out_format_id, gtrid_buf, gtrid_buf_len, out_gtrid_len, bqual_buf, bqual_buf_len, out_bqual_len) -> int`

Step 2: extract one XID component triple from the cache populated by
`odbc_xa_recover_count`. Caller-allocated buffers (max 64 bytes each
is always safe). Returns `0` on success; `1` on failure (index out
of range or buffer too small — `out_*_len` is populated with the
required size for retry).

### `odbc_xa_resume_prepared(conn_id, format_id, gtrid_ptr, gtrid_len, bqual_ptr, bqual_len) -> unsigned int`

Resume a previously prepared XID — rebuilds an `xa_id` handle for
crash-recovery scenarios. Returns `xa_id > 0` on success; `0` on
failure. The handle goes straight to the `Prepared` state; callers
drive Phase 2 with `odbc_xa_commit_prepared` / `odbc_xa_rollback_prepared`.

### Savepoints

Savepoint operations run inside an active transaction and keep the transaction active.
The SQL syntax depends on the `savepoint_dialect` passed to `odbc_transaction_begin`.
The transaction handle is temporarily removed from global state while savepoint
SQL executes, then reinserted after completion.

### `odbc_savepoint_create(txn_id, name) -> int`

Creates a savepoint (SAVEPOINT &lt;name&gt; or SAVE TRANSACTION &lt;name&gt; per dialect).

### `odbc_savepoint_rollback(txn_id, name) -> int`

Rolls back to the savepoint (ROLLBACK TO SAVEPOINT or ROLLBACK TRANSACTION per dialect).

### `odbc_savepoint_release(txn_id, name) -> int`

Releases the savepoint (RELEASE SAVEPOINT for SQL-92; no-op for SQL Server).

## Connection pool (r2d2)

### `odbc_pool_create(conn_str, max_size) -> unsigned int`

Creates a pool in global state with default `PoolOptions`.

Returns `pool_id > 0` on success; `0` on failure.

### `odbc_pool_create_with_options(conn_str, max_size, options_json) -> unsigned int`

Creates a pool with explicit eviction / timeout options.

- **`options_json`** (UTF-8 NUL-terminated): JSON with optional fields
  `idle_timeout_ms`, `max_lifetime_ms`, `connection_timeout_ms`. Pass
  `NULL` or `""` to use defaults.
- **Returns**: `pool_id > 0` on success; `0` on failure.
- **Compatibility**: callers must resolve this symbol dynamically and fall
  back to `odbc_pool_create` when unavailable.

### `odbc_pool_get_connection(pool_id) -> unsigned int`

Checks out a pooled connection and stores it in `pooled_connections`.

Returns `pooled_conn_id > 0` on success; `0` on failure.

### `odbc_pool_release_connection(pooled_conn_id) -> int`

Releases the checked-out pooled connection back to the pool. Before return, any active
transaction is rolled back and autocommit is restored (RAII). Prepared statements for
this connection are closed.
Rollback/autocommit cleanup runs outside the global mutex; the pooled ID is
recycled only after the wrapper is dropped back to r2d2.

### `odbc_pool_health_check(pool_id) -> int`

Returns `1` if pool checkout succeeds, otherwise `0`.

### `odbc_pool_get_state(pool_id, out_size, out_idle) -> int`

Writes pool state:

- `out_size`: total connections
- `out_idle`: idle connections

### `odbc_pool_get_state_json(pool_id, buffer, buffer_len, out_written) -> int`

Writes pool state as UTF-8 JSON into `buffer`. Returns `0` on success; `-1` on error; `-2` if buffer too small.

JSON format:

```json
{
  "total_connections": 10,
  "idle_connections": 8,
  "active_connections": 2,
  "max_size": 10,
  "wait_count": 0,
  "wait_time_ms": 0,
  "max_wait_time_ms": 0,
  "avg_wait_time_ms": 0
}
```

`wait_*` fields are reserved for future instrumentation (r2d2 does not expose them).

### `odbc_pool_set_size(pool_id, new_max_size) -> int`

Resizes the pool by recreating it with the new max size. All connections must be
released before resize. Returns `0` on success; `-1` on error (invalid pool,
connections checked out, active pooled FFI operations, or pool creation failed).
r2d2 does not support in-place resize; the pool is recreated with the same
connection string and the new pool is created outside the global mutex.

### `odbc_pool_close(pool_id) -> int`

Closes and removes the pool. Before close, any checked-out connections have their
active transactions rolled back and autocommit restored (RAII). Prepared statements
for those connections are closed. Connections are then invalidated/removed from
global state.
Close is rejected while a pooled connection is temporarily busy in a long FFI
call. Checked-out connection cleanup runs outside the global mutex.

## Bulk insert

### `odbc_bulk_insert_array(conn_id, table, columns, column_count, data_buffer, buffer_len, row_count, rows_inserted) -> int`

Performs bulk insert on a regular connection. When feature `sqlserver-bcp` is enabled, uses
`BulkCopyExecutor` (ArrayBinding path); otherwise uses `ArrayBinding` directly.

- **Returns**: `0` on success; `-1` on failure.
- **Data source**: current implementation reads table/columns/rows from `data_buffer`
  (serialized bulk payload); `table`/`columns`/`column_count`/`row_count` parameters are
  currently ignored by the Rust side.
- **Wire format**: `data_buffer` may be legacy v1 or v2 (`BLK2`). v2 is the
  Dart default and stores per-cell lengths for text/decimal/binary cells, so
  binary values may contain embedded `0x00` bytes. Legacy v1 remains accepted
  for compatibility.
- **Locking**: connection lookup and error recording use global FFI state; ODBC
  bulk execution runs outside the global mutex.

### `odbc_bulk_insert_parallel(pool_id, table, columns, column_count, data_buffer, buffer_len, parallelism, rows_inserted) -> int`

Performs parallel bulk insert using a pool (`rayon` workers + pooled checkout). Uses
`bulk_insert_payload` (BulkCopyExecutor when `sqlserver-bcp` enabled, else ArrayBinding).
On partial failure, returns consolidated error with chunk indices and rows inserted before failure.

- **Returns**: `0` on success; `-1` on failure.
- **parallelism** must be `>= 1`.
- As above, table/column shape is taken from `data_buffer`.
- **Chunking**: the default ArrayBinding path executes each worker over a row
  range of the original payload to avoid cloning the chunk payload. With
  `sqlserver-bcp`, the BCP executor still materializes an owned chunk per worker
  because its API consumes a full `BulkInsertPayload`.

## Errors

### `odbc_get_error(out_buffer, buffer_len) -> int`

Writes the last error message (UTF‑8) into `out_buffer`.

- **Returns**: bytes written (excluding null terminator), or `-1` on error.

### `odbc_get_structured_error(out_buffer, buffer_len, out_written) -> int`

Writes the last structured error into `out_buffer` (binary encoding).
When the ODBC driver provides diagnostic information, **SQLSTATE** (5 bytes) and
**native error code** (4 bytes LE) are preserved and included in the payload;
otherwise they are zero. Format: `[sqlstate: 5][native_code: 4 LE][message_len: 4 LE][message: N]`.
- **Return behavior**:
  - `0`: structured error written
  - `1`: no structured error available (`out_written = 0`)
  - negative values: failure (e.g., invalid pointers/buffer issues)

### `odbc_get_structured_error_for_connection(conn_id, out_buffer, buffer_len, out_written) -> int`

Same binary format as `odbc_get_structured_error`, but scoped to a specific connection.
Per-connection isolation: when `conn_id != 0`, returns only that connection's error (no global fallback).

- **conn_id**: connection ID; `0` = use global fallback (same as `odbc_get_structured_error`).
- **Return behavior**:
  - `0`: structured error written
  - `1`: no structured error for this connection
  - `-1`: invalid pointers or mutex error
  - `-2`: buffer too small

## Metrics

### `odbc_get_metrics(out_buffer, buffer_len, out_written) -> int`

Writes a fixed 40-byte binary payload (5 little-endian `u64` values):

- query_count
- error_count
- uptime_secs
- total_latency_millis
- avg_latency_millis

### `odbc_get_cache_metrics(out_buffer, buffer_len, out_written) -> int`

Writes a fixed 64-byte payload with prepared-statement cache metrics
(`u64` counters + `f64` for average executions/statement).

### `odbc_clear_statement_cache() -> int`

Clears prepared-statement cache metrics/state.

## Driver helper

### `odbc_detect_driver(conn_str, out_buf, buffer_len) -> int`

Attempts to detect driver family from the connection string and writes the
detected name to `out_buf`.

- **Returns**: `1` if known driver detected; `0` if unknown (writes `"unknown"`).

### `odbc_get_driver_capabilities(conn_str, buffer, buffer_len, out_written) -> int`

Returns driver capabilities as a JSON object, detected heuristically from the
connection string (no active connection required).

- **conn_str**: null-terminated UTF-8 connection string.
- **buffer**: output buffer for JSON payload (UTF-8).
- **buffer_len**: size of buffer.
- **out_written**: actual bytes written.
- **Returns**: `0` on success; `-1` on error (e.g. null pointers, invalid UTF-8).

**JSON schema**:

```json
{
  "supports_prepared_statements": true,
  "supports_batch_operations": true,
  "supports_streaming": true,
  "max_row_array_size": 2000,
  "driver_name": "SQL Server",
  "driver_version": "Unknown"
}
```

**Capabilities by database** (heuristic from connection string):

| driver_name   | max_row_array_size | supports_* |
|---------------|--------------------|------------|
| SQL Server    | 2000               | all true   |
| PostgreSQL    | 2000               | all true   |
| MySQL         | 1500               | all true   |
| Unknown       | 1000               | all true   |

### Prepared metadata

Resolve both optional symbols on the active library. Only a return of 1
from `odbc_supports_describe_query_v1(conn_id)` indicates support.
`odbc_describe_query_v1(conn_id, sql, sql_len, buffer, buffer_len, out_written)`
uses a nonempty UTF-8 input and disjoint writable byte buffer and aligned
uint32 length. All lengths are byte counts. Input and encoded output are
each limited to 16 MiB. SQLSMALLINT bounds the number of columns and the
UTF-16 label capacity including the terminator.

Success (0) writes a UTF-8 JSON array without a trailing NUL. Each object
has `name`, `sqlType`, `size`, `precision`, `scale` and `nullable`. Array
position determines the ordinal. On insufficient space (-2), the length
reports required bytes. On failure (-1), a valid length output is zero.
Do not retry or execute the SQL to recover missing metadata.

### `odbc_get_connection_dbms_info(conn_id, buffer, buffer_len, out_written) -> int`

Live DBMS introspection for an open connection. Calls
`SQLGetInfo(SQL_DBMS_NAME)` and returns a JSON document with the
server-reported product name, derived canonical engine, identifier limits
and the same capabilities shape used by `odbc_get_driver_capabilities`.

- **Returns**: `0` on success; `-1` on error (invalid handle / `SQLGetInfo`
  failed); `-2` if `buffer_len` is too small (`out_written` reports the
  required size).
- **Use this** instead of the heuristic when the connection is already open;
  it resolves DSN-only strings, custom drivers, and MariaDB vs MySQL
  ambiguity. See `cross_database.md` for the field-by-field contract.

## Plugin SQL helpers (driver-aware DML rewrites)

These helpers run entirely on the Dart side: no live connection is required.
The connection string is parsed only to select the right plugin.

### `odbc_build_upsert_sql(conn_str, table, payload_json, out_buf, buf_len, out_written) -> int`

Returns a dialect-specific UPSERT statement (e.g. SQL Server `MERGE`,
PostgreSQL `ON CONFLICT`, MySQL `ON DUPLICATE KEY UPDATE`).

- **`payload_json`**: UTF-8 JSON
  `{ "columns": [...], "conflict": [...], "update": [...]? }`.
- **Returns**: `0` on success; `-1` invalid argument; `-2` buffer too small;
  `-3` unsupported plugin (engine not registered for that connection
  string).

### `odbc_append_returning_sql(conn_str, sql, verb, columns_csv, out_buf, buf_len, out_written) -> int`

Appends a `RETURNING` (PostgreSQL/Oracle/SQLite) or `OUTPUT` (SQL Server)
clause to an INSERT/UPDATE/DELETE statement.

- **`verb`**: `0`=Insert, `1`=Update, `2`=Delete.
- **`columns_csv`**: UTF-8 comma-separated column names.
- **Returns**: `0` on success; `-1` invalid argument; `-2` buffer too small;
  `-3` unsupported plugin.

### `odbc_get_session_init_sql(conn_str, options_json, out_buf, buf_len, out_written) -> int`

Returns the post-connect session-init SQL statements for the connection's
plugin as a JSON array of strings (e.g. `SET application_name`,
`SET search_path`, `SET timezone`).

- **`options_json`**: UTF-8 JSON of `SessionOptions`
  `{ "application_name"?, "timezone"?, "charset"?, "schema"?, "extra_sql"? }`
  or null/empty for plugin defaults.
- **Returns**: `0` on success; `-1` invalid argument; `-2` buffer too small.

## Minimal usage example (C-style)

```c
int rc = odbc_init();
if (rc != 0) { /* read odbc_get_error */ }

unsigned int conn = odbc_connect("Driver={...};Server=...;UID=...;PWD=...;");
if (conn == 0) { /* read odbc_get_error */ }

unsigned int written = 0;
unsigned char buf[1024 * 1024];
rc = odbc_exec_query(conn, "SELECT 1 AS value", buf, (unsigned int)sizeof(buf), &written);
if (rc != 0) { /* read odbc_get_error */ }

odbc_disconnect(conn);
```

### Parameterized query example (C-style)

```c
/* Build params_buffer: e.g. one Integer(42).
 * Tag 2 = Integer, len 4, then 4 bytes LE of 42. */
unsigned char params_buf[9];
params_buf[0] = 2;                    /* tag Integer */
*(uint32_t *)(params_buf + 1) = 4;    /* len */
*(int32_t *)(params_buf + 5) = 42;    /* value LE */

unsigned int written = 0;
unsigned char out_buf[1024 * 1024];
rc = odbc_exec_query_params(conn, "SELECT ? AS value",
    params_buf, sizeof(params_buf), out_buf, sizeof(out_buf), &written);
if (rc != 0) { /* read odbc_get_error (rc == -2 if buffer too small) */ }
```

## Notes for Dart/Flutter integration

- The FFI functions are designed to work with **pre-allocated buffers**. For large results:
  - prefer `odbc_stream_*` (chunked copy-out) or a larger buffer for `odbc_exec_query`.
- Errors are stored in global state; after any non-zero return / `0` id, call:
  - `odbc_get_error(...)` or `odbc_get_structured_error(...)`.

### Adaptive usage (driver capabilities)

Use `odbc_get_driver_capabilities` to adapt behavior by database:

```dart
final caps = locator.nativeConnection.getDriverCapabilities(connectionString);
if (caps != null && caps.driverName == 'PostgreSQL') {
  // Use PostgreSQL-specific optimizations (e.g. LIMIT, array fetch)
} else if (caps?.driverName == 'SQL Server') {
  // Use SQL Server-specific patterns (e.g. TOP)
}
```
