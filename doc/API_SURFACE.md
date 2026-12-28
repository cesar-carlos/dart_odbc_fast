# Superfície de API de `odbc_engine` e `odbc_fast`

Para localizar uma implementação e seus testes, use o [índice por tarefa](Features/README.md).
A [lista de exportações](../native/odbc_engine/odbc_exports.def) define os nomes
da ABI **1.1**. As tabelas resumem as chamadas. Confira as assinaturas nos
[módulos FFI](../native/odbc_engine/src/ffi/) e no cabeçalho gerado pelo build.
Veja [geração e validação dos bindings](BUILD.md#ffi-bindings).

## 1. FFI — Superfície C ABI

**119 símbolos exportados** em `odbc_exports.def`, incluindo 113 funções
`odbc_*` e 6 funções [`otel_*`](../native/odbc_engine/src/observability/telemetry/mod.rs).

Para interpretar IDs, códigos de conclusão e `out_written`, consulte as
[convenções da FFI](../native/doc/ffi_conventions.md).

### 1.1 Bootstrap & introspecção (4)

| Função | Propósito |
|---|---|
| `odbc_init() -> c_int` | Inicializa runtime async + ambiente ODBC singleton. Idempotente. |
| `odbc_set_log_level(level) -> c_int` | Define nível global do `log` (0=off … 5=trace). |
| `odbc_get_version(buffer, buffer_len, out_written) -> c_int` | Retorna `api` e `abi` em [JSON](../native/doc/ffi_api.md#odbc_get_versionbuffer-buffer_len-out_written---int). |
| `odbc_validate_connection_string(conn_str, ...) -> c_int` | Valida sintaxe da connection string sem conectar. |

### 1.2 Conexões diretas (4)

| Função | Propósito |
|---|---|
| `odbc_connect(conn_str) -> conn_id` | Abre conexão. |
| `odbc_enable_native_types(conn_id) -> c_int` | Ativa resultados numéricos binários em uma conexão regular recém-aberta. Opcional desde 5.1.0. |
| `odbc_connect_with_timeout(conn_str, timeout_ms) -> conn_id` | Idem com login timeout. |
| `odbc_disconnect(conn_id) -> c_int` | Fecha conexão e libera handles dependentes. |

Com a opção `ConnectionOptions(nativeTypes: true)`, o motor envia REAL,
FLOAT e DOUBLE em células de nove bytes nos formatos v1 e v2. O primeiro
byte é `0xff` e os demais representam um double IEEE 754 em little-endian.
BIT usa um byte, 0 ou 1. A marcação de NULL não muda. Sem a opção, o motor
mantém a representação da versão 5.0.8.

### 1.3 Pool de conexões r2d2 (9)

| Função | Propósito |
|---|---|
| `odbc_pool_create(conn_str, max_size) -> pool_id` | Cria pool com `PoolAutocommitCustomizer`. |
| `odbc_pool_create_with_options(conn_str, max_size, options_json) -> pool_id` | [Opções de ciclo de vida](../native/doc/ffi_api.md#odbc_pool_create_with_optionsconn_str-max_size-options_json---unsigned-int) em JSON. |
| `odbc_pool_get_connection(pool_id) -> conn_id` | Checkout sem segurar mutex global; o `conn_id` pode ser usado diretamente em `odbc_transaction_begin*`. |
| `odbc_pool_release_connection(conn_id) -> c_int` | Invalida transações locais restantes; falha de rollback/reset descarta a conexão e retorna erro, com o handle consumido. |
| `odbc_pool_health_check(pool_id) -> c_int` | 1=saudável, 0=falha; executa validação explícita mesmo com teste no checkout desativado. |
| `odbc_pool_get_state(pool_id, ...)` | Métricas binárias do pool (size, idle, wait). |
| `odbc_pool_get_state_json(pool_id, ...)` | Mesmo conteúdo em JSON estruturado. |
| `odbc_pool_set_size(pool_id, new_max) -> c_int` | Resize dinâmico preservando a config resolvida do pool; rejeita checkouts pendentes, conexões checked-out e operações transacionais em andamento. |
| `odbc_pool_close(pool_id) -> c_int` | Drena checkouts e rollbacka transações locais pendentes antes de remover. |

### 1.4 Transações & savepoints (8)

| Função | Propósito |
|---|---|
| `odbc_transaction_begin(conn_id, isolation, dialect) -> txn_id` | Inicia transação (v1 — sem access mode / lock timeout), inclusive em `conn_id` vindo de `odbc_pool_get_connection`. |
| `odbc_transaction_begin_v2(conn_id, isolation, dialect, access_mode) -> txn_id` | Idem com `TransactionAccessMode` (v3.1+), também para conexões pooled checked-out. |
| `odbc_transaction_begin_v3(conn_id, isolation, dialect, access_mode, lock_timeout_ms) -> txn_id` | Idem com `LockTimeout` (v3.4+), com serialização de `begin` por conexão. |
| `odbc_transaction_commit(txn_id) -> c_int` | Commit com `0` para sucesso, `1` para falha terminal e `2` para handle ocupado. |
| `odbc_transaction_rollback(txn_id) -> c_int` | Rollback com `0` para sucesso, `1` para falha terminal e `2` para handle ocupado. |
| `odbc_savepoint_create(txn_id, name) -> c_int` | Nome validado/quotado. |
| `odbc_savepoint_rollback(txn_id, name) -> c_int` | Rollback para savepoint nomeado. |
| `odbc_savepoint_release(txn_id, name) -> c_int` | SQL-92 `RELEASE`; no-op em SQL Server. |

Contrato atual:
- `conn_id` emitido por `odbc_pool_get_connection` participa normalmente de
  `odbc_transaction_begin*`, `commit`, `rollback` e savepoints.
- `odbc_transaction_begin_v3` serializa `begin` por conexão para evitar
  transações locais concorrentes no mesmo handle.
- Durante commit/rollback, a conexão permanece reservada. Se o driver falhar,
  seu estado passa a ser indeterminado: descarte a conexão, sem repetir a
  finalização. `TransactionHandle` no Dart só continua ativo no retorno 2.

### 1.5 X/Open XA — 2PC (10)

Adicionados em v3.4.0 (PostgreSQL, MySQL/MariaDB, DB2) e v3.4.1 (Oracle via `DBMS_XA`).
`xa-dtc` (v3.4.0b) cobre SQL Server / MSDTC (Windows-only).

Observação de camada Dart: `XaTransactionHandle` é async (`Future<bool>`) nos
backends sync e isolate. O worker isolate mantém afinidade por `xaId` (espelhando
transações locais). `IOdbcService.xaRecover` / `xaResumePrepared` expõem recovery.

| Função | Propósito |
|---|---|
| `odbc_xa_start(conn_id, format_id, gtrid, bqual, ...) -> xa_id` | Demarca início de ramo XA. |
| `odbc_xa_end(xa_id) -> c_int` | Desassocia o ramo da thread. |
| `odbc_xa_prepare(xa_id) -> c_int` | Phase 1 — prepara (pode retornar `XA_RDONLY`). |
| `odbc_xa_commit_prepared(xa_id) -> c_int` | Phase 2 — commit. |
| `odbc_xa_rollback_prepared(xa_id) -> c_int` | Phase 2 — rollback. |
| `odbc_xa_commit_one_phase(xa_id) -> c_int` | Commit de fase única (1RM optimization). |
| `odbc_xa_rollback_active(xa_id) -> c_int` | Rollback enquanto o ramo ainda está ativo. |
| `odbc_xa_recover_count(conn_id) -> c_int` | Popula o cache de ramos in-doubt; retorna contagem. |
| `odbc_xa_recover_get(conn_id, idx, ...) -> c_int` | Lê ramo in-doubt do cache por índice. |
| `odbc_xa_resume_prepared(conn_id, format_id, gtrid, bqual, ...) -> xa_id` | Reconecta a ramo prepared para Phase 2. |

### 1.6 Diagnóstico de erro (3)

| Função | Propósito |
|---|---|
| `odbc_get_error(buf, buf_len) -> c_int` | Mensagem simples (legacy). |
| `odbc_get_structured_error(buf, ...) -> c_int` | `{sqlstate[5], native_code, message}` binário. |
| `odbc_get_structured_error_for_connection(conn_id, ...)` | Filtra por conn_id (sem race). |

### 1.7 Auditoria (4)

| Função | Propósito |
|---|---|
| `odbc_audit_enable(enabled) -> c_int` | Ativa/desativa coleta. |
| `odbc_audit_get_events(buf, ...) -> c_int` | Despeja eventos como JSON. |
| `odbc_audit_clear() -> c_int` | Limpa buffer in-memory. |
| `odbc_audit_get_status(buf, ...) -> c_int` | JSON com contadores e estado. |

### 1.8 Métricas (2)

| Função | Propósito |
|---|---|
| `odbc_get_metrics(buf, ...) -> c_int` | Snapshot JSON: `{query_count, error_count, latency_p50/p95/p99, ...}`. |
| `odbc_get_cache_metrics(buf, ...) -> c_int` | Hits/misses do prepared cache + statement cache. |

### 1.9 Caches de metadata (4)

| Função | Propósito |
|---|---|
| `odbc_metadata_cache_enable(max_size, ttl_secs) -> c_int` | Liga cache LRU+TTL de metadata. |
| `odbc_metadata_cache_stats(buf, ...) -> c_int` | Estatísticas do cache de schemas. |
| `odbc_metadata_cache_clear() -> c_int` | Invalida cache de schemas. |
| `odbc_clear_statement_cache() -> c_int` | Limpa cache de prepared statements. |

### 1.10 Detecção de driver e descrição (5)

| Função | Propósito |
|---|---|
| `odbc_detect_driver(conn_str, buf, ...) -> c_int` | Heurístico via connection string. |
| `odbc_get_driver_capabilities(conn_str, buf, ...) -> c_int` | JSON com `{engine, driver_name, prepared, batch, ...}`. |
| `odbc_get_connection_dbms_info(conn_id, buf, ...) -> c_int` | Detecção real via `SQLGetInfo` em conexão aberta. |
| `odbc_supports_describe_query_v1(conn_id) -> c_int` | Verifica o driver da conexão sem SQL. |
| `odbc_describe_query_v1(conn_id, sql, sql_len, buffer, buffer_len, out_written) -> c_int` | [Metadados antes da execução](../native/doc/ffi_api.md#prepared-metadata). |

### 1.11 Geração de SQL por dialeto (3)

Adicionados em v3.0.0. Despacham via `PluginRegistry` — sem I/O, geradores puros de SQL.

| Função | Propósito |
|---|---|
| `odbc_build_upsert_sql(conn_str, ...) -> c_int` | Gera UPSERT no dialeto do driver. |
| `odbc_append_returning_sql(conn_str, ...) -> c_int` | Adiciona cláusula RETURNING/OUTPUT. |
| `odbc_get_session_init_sql(conn_str, ...) -> c_int` | JSON array com SQL de pós-conexão. |

### 1.12 Execução de queries (6)

| Função | Propósito |
|---|---|
| `odbc_exec_query(conn_id, sql, buf, ...) -> c_int` | Sync, sem parâmetros. |
| `odbc_exec_query_params(conn_id, sql, params, ...) -> c_int` | Sync, com `ParamValue` / DRT1 serializado e bind dinâmico de parâmetros (sem teto artificial local; limites reais vêm do protocolo/driver). |
| `odbc_exec_query_params_options(conn_id, sql, params, encoding, ...) -> c_int` | Idem com `ResultEncoding` (row-major / columnar / columnar comprimido) (v3.9+). |
| `odbc_exec_query_params_fetch(conn_id, sql, params, params_len, result_encoding, fetch_size, ...) -> c_int` | Execução parametrizada com formato do resultado e tamanho de leitura. |
| `odbc_exec_query_multi(conn_id, sql, buf, ...) -> c_int` | Multi-resultset (batch `;`). |
| `odbc_exec_query_multi_fetch(conn_id, sql, fetch_size, ...) -> c_int` | Múltiplos resultados com tamanho de leitura explícito. |

### 1.13 Multi-resultset com parâmetros (2)

| Função | Propósito |
|---|---|
| `odbc_exec_query_multi_params(conn_id, sql, params, ...) -> c_int` | Multi-resultset + parâmetros DRT1 (v3.2+) com bind dinâmico de parâmetros. |
| `odbc_exec_query_multi_params_fetch(conn_id, sql, params, params_len, fetch_size, ...) -> c_int` | Múltiplos resultados com parâmetros e tamanho de leitura. |
| `odbc_exec_query_multi_counts_v1(conn_id, sql, params, params_len, fetch_size, ...) -> c_int` | Optional buffered MULT with per-item row count evidence. |

### 1.14 Execução assíncrona (9)

| Função | Propósito |
|---|---|
| `odbc_execute_async(conn_id, sql) -> request_id` | Submete para Tokio runtime. |
| `odbc_execute_async_params(conn_id, sql, params_buffer, params_len) -> request_id` | Async com parâmetros DRT1 (v3.2+). |
| `odbc_execute_async_params_options(conn_id, sql, params_buffer, params_len, result_encoding) -> request_id` | Async parametrizado com `ResultEncoding` (v3.9+). |
| `odbc_execute_async_params_fetch(conn_id, sql, params, params_len, result_encoding, fetch_size) -> request_id` | Submete a consulta com formato e tamanho de leitura. |
| `odbc_async_subscribe(request_id, port, post) -> c_int` | Opcional. Registra uma porta exclusiva do pedido e a função Dart_PostCObject da VM. Retorna 1 se registrado. Ao receber null, ou se o registro retornar 0, confirme o estado via poll. |
| `odbc_async_poll(request_id, &out_status) -> c_int` | Consulta o estado da requisição. Em caso de falha, preserva SQLSTATE e código nativo no diagnóstico da conexão. |
| `odbc_async_get_result(request_id, buf, ...) -> c_int` | Recupera buffer quando pronto. |
| `odbc_async_cancel(request_id) -> c_int` | `JoinHandle::abort()` cooperativo. |
| `odbc_async_free(request_id) -> c_int` | Libera slot do `AsyncRequestManager`. |

### 1.15 Statements preparados (6)

| Função | Propósito |
|---|---|
| `odbc_prepare(conn_id, sql, timeout_ms) -> stmt_id` | Prepara e cacheia. |
| `odbc_execute(stmt_id, params, buf, ...) -> c_int` | Executa com bind dinâmico, reutilizando o mesmo pipeline parametrizado do runtime. |
| `odbc_execute_options(stmt_id, params, params_len, timeout_override_ms, fetch_size, result_encoding, ...) -> c_int` | Execução de statement preparado com opções de timeout, leitura e formato. |
| `odbc_cancel(stmt_id) -> c_int` | `SQLCancel`; gera erro estruturado se driver não suporta. |
| `odbc_close_statement(stmt_id) -> c_int` | Fecha e remove do cache. |
| `odbc_clear_all_statements() -> c_int` | Limpa todos os statements (shutdown helper). |

### 1.16 Streaming de resultados (19)

Streaming **single-result** no Dart (`streamQuery`, repositório e serviço) usa
**batched** por padrão (`odbc_stream_start_batched`). `streamQueryColumnar` usa
`odbc_stream_start_batched_options` quando disponível (v4.2+). Named / positional
params usam `odbc_stream_start_batched_params*` (Input-only; fallback buffered se
o símbolo estiver ausente). O modo legado buffer (`odbc_stream_start`) permanece
em `streamQueryBuffer` e spill-to-disk.

| Função | Propósito |
|---|---|
| `odbc_stream_start(conn_id, sql, fetch_size, ...) -> stream_id` | Cursor síncrono (legado buffer-mode). |
| `odbc_stream_start_batched(conn_id, sql, fetch_size, chunk_size, ...) -> stream_id` | Worker thread + `mpsc` (**default Dart**). |
| `odbc_stream_start_batched_options(conn_id, sql, fetch_size, chunk_size, result_encoding, ...) -> stream_id` | Batched com `ResultEncoding` wire (row-major, columnar v2, columnar compressed). |
| `odbc_stream_start_batched_params(conn_id, sql, params, params_len, fetch_size, chunk_size, ...) -> stream_id` | Batched com buffer de params Input (mesmo wire de `odbc_exec_query_params`). |
| `odbc_stream_start_batched_params_options(..., result_encoding, ...) -> stream_id` | Batched + params + `ResultEncoding`. |
| `odbc_stream_start_async(conn_id, sql, ...) -> stream_id` | Worker + status async. |
| `odbc_stream_start_async_options(conn_id, sql, fetch_size, chunk_size, result_encoding) -> stream_id` | Stream assíncrono com formato explícito. |
| `odbc_stream_start_async_params(conn_id, sql, params, ...) -> stream_id` | Stream assíncrono com parâmetros de entrada. |
| `odbc_stream_start_async_params_options(conn_id, sql, params, params_len, fetch_size, chunk_size, result_encoding) -> stream_id` | Parâmetros e formato explícito. |
| `odbc_stream_multi_start_batched(conn_id, sql, ...) -> stream_id` | Múltiplos resultados em lotes. Cada frame contém `[tag:u8][len:u32][payload]`. |
| `odbc_stream_multi_start_batched_options(conn_id, sql, fetch_size, chunk_size, result_encoding) -> stream_id` | Lotes com formato explícito. |
| `odbc_stream_multi_start_batched_params_options(conn_id, sql, params, params_len, fetch_size, chunk_size, result_encoding) -> stream_id` | Lotes com parâmetros e formato explícito. |
| `odbc_stream_multi_start_async(conn_id, sql, ...) -> stream_id` | Múltiplos resultados assíncronos. |
| `odbc_stream_multi_start_async_options(conn_id, sql, fetch_size, chunk_size, result_encoding) -> stream_id` | Múltiplos resultados assíncronos com formato explícito. |
| `odbc_stream_multi_start_async_params_options(conn_id, sql, params, params_len, fetch_size, chunk_size, result_encoding) -> stream_id` | Múltiplos resultados assíncronos com parâmetros e formato explícito. |
| `odbc_stream_poll_async(stream_id, &out_status) -> c_int` | Pending/Ready/Done/Cancelled/Error. |
| `odbc_stream_fetch(stream_id, buf, buf_len, &out_written, &has_more) -> c_int` | Lê próximo chunk. |
| `odbc_stream_cancel(stream_id) -> c_int` | Cancelamento cooperativo. |
| `odbc_stream_close(stream_id) -> c_int` | Libera worker e arquivos spill. |

### 1.17 Catálogo (6)

| Função | Propósito |
|---|---|
| `odbc_catalog_tables(conn_id, ...) -> c_int` | `SQLTables`. |
| `odbc_catalog_columns(conn_id, table, ...) -> c_int` | `SQLColumns`. |
| `odbc_catalog_type_info(conn_id, ...) -> c_int` | `SQLGetTypeInfo`. |
| `odbc_catalog_primary_keys(conn_id, ...) -> c_int` | `SQLPrimaryKeys`. |
| `odbc_catalog_foreign_keys(conn_id, ...) -> c_int` | `SQLForeignKeys`. |
| `odbc_catalog_indexes(conn_id, ...) -> c_int` | `SQLStatistics`. |

### 1.18 Bulk insert (2)

| Função | Propósito |
|---|---|
| `odbc_bulk_insert_array(conn_id, table, payload, ...) -> c_int` | Array binding (`SQL_ATTR_PARAMSET_SIZE`). |
| `odbc_bulk_insert_parallel(pool_id, payload, parallelism, ...) -> c_int` | Inserção paralela legada com um diagnóstico agregado. |
| `odbc_bulk_insert_parallel_v2(pool_id, payload, len, parallelism, rows, diagnostic, capacity) -> c_int` | Opcional. Zero indica sucesso, valor negativo indica erro e valor positivo informa o tamanho do diagnóstico parcial em bytes. |

Para `odbc_bulk_insert_parallel_v2`, use buffers separados e inicializados.
O diagnóstico requer pelo menos 25 bytes. O Dart reserva 64 KiB por chamada.
Em falha parcial, `rows` contém apenas as linhas confirmadas. O diagnóstico
começa com o total de blocos com falha (u32 little-endian), seguido por pares
de índice de bloco (u32, base zero) e `StructuredError` (SQLSTATE de 5 bytes,
código i32, tamanho u32 e mensagem UTF-8). Todos os inteiros são little-endian.
A última mensagem pode terminar em `...` e pode haver menos registros que o
total. Não repita a operação para obter os demais diagnósticos.

### 1.19 Columnar decompress (4)

| Função | Propósito |
|---|---|
| `odbc_columnar_decompress(algo, in_ptr, in_len, out, out_len, out_cap) -> c_int` | Descomprime coluna (zstd=1, lz4=2) retornando buffer alocado pelo Rust. |
| `odbc_columnar_decompress_free(p, len, cap)` | Libera buffer retornado por `odbc_columnar_decompress`. |
| `odbc_columnar_decompress_release(pointer)` | Libera pelo ponteiro registrado. Pode ser chamada pelo finalizador. |
| `odbc_columnar_decompress_allocation_count() -> u64` | Conta buffers ainda registrados. Retorna `u64::MAX` se o registro estiver corrompido por um panic. |

Bindings Dart: `columnar_decompress_ffi.dart` (fora de `OdbcBindings`).

### 1.20 Liberação de buffer FFI (1) — ABI 1.1+

| Função | Propósito |
|---|---|
| `odbc_release_buffer(ptr, len)` | Libera buffers alocados com o `malloc` do host. Exportado para simetria ABI; Dart usa `malloc.nativeFree` via `NativeFinalizer` em `ffi_buffer_helper.dart`. |

Zero-copy em Dart: payloads ≥ **32 KiB** (`zeroCopyResultThresholdBytes`) usam
um `NativeFinalizer(malloc.nativeFree)` para buffers transitórios alocados pelo
próprio Dart. Portanto, esse caminho não depende de `odbc_release_buffer` estar
presente; o símbolo continua exportado somente para consumidores C que adotem
esse contrato de liberação.

### 1.21 Telemetria OpenTelemetry (6)

| Função | Propósito |
|---|---|
| `otel_init(endpoint, attrs, ...) -> i32` | Inicializa exporter (OTLP HTTP ou Console). |
| `otel_export_trace(trace_json, len) -> i32` | Envia spans em JSON. |
| `otel_export_trace_to_string(buf, len) -> i32` | Snapshot string para teste. |
| `otel_get_last_error(buf, len) -> i32` | Último erro do exporter. |
| `otel_cleanup_strings()` | No-op para compatibilidade ABI. |
| `otel_shutdown()` | Flush + drop do exporter. |

---

## 2. API Rust pública (rlib)

Reexportada por `lib.rs` (crate-root re-exports):

```rust
pub use engine::{
    execute_multi_result, execute_query_with_connection, execute_query_with_params,
    OdbcConnection, OdbcEnvironment,
};
pub use error::{OdbcError, Result, StructuredError};
pub use protocol::{
    decode_multi, deserialize_params, encode_multi, serialize_params,
    BinaryProtocolDecoder, ColumnInfo, DecodedResult, MultiResultItem, ParamValue,
};
// Gated features:
// #[cfg(feature = "columnar-v2")]  pub use protocol::columnar_v2;
// #[cfg(feature = "ffi-tests")]    pub use ffi::{ odbc_connect, odbc_init, ... };
```

Confira a visibilidade em [lib.rs](../native/odbc_engine/src/lib.rs).
Os módulos públicos são `engine`, `ffi`, `observability`, `plugins`, `pool`,
`protocol` e `security`. O módulo `test_helpers` depende de `test-helpers`.
As seções abaixo também descrevem tipos internos de `error` e `versioning`.
Os tipos de erro reexportados ficam acessíveis pela raiz do crate.

### 2.1 `engine::` — núcleo de execução

| Item | Tipo | Descrição |
|---|---|---|
| `OdbcEnvironment` | struct | Ambiente ODBC singleton (Box::leak). |
| `OdbcConnection` | struct | Wrapper de `Connection<'static>` com lifecycle gerenciado. |
| `Transaction`, `IsolationLevel`, `SavepointDialect`, `TransactionState` | structs/enums | Transações com isolamento + dialeto. |
| `LockTimeout` | struct | Typed wrapper para lock timeout por transação (v3.4+). |
| `Savepoint` | struct | Savepoint nominal validado via `quote_identifier`. |
| `StatementHandle` | struct | Wrapper de prepared statement com TTL. |
| `StreamingExecutor`, `StreamState`, `BatchedStreamingState`, `AsyncStreamingState`, `StreamingState`, `AsyncStreamStatus` | streaming | Três modos: sync buffer, batched (mpsc), async batched (Tokio). |
| `list_tables`, `list_columns`, `list_primary_keys`, `list_foreign_keys`, `list_indexes`, `get_type_info` | fn | Catálogo high-level. |
| `execute_multi_result`, `execute_query_with_connection`, `execute_query_with_params`, `execute_query_with_params_and_timeout`, `execute_query_with_cached_connection`, `get_global_metrics` | fn | Helpers de query; os caminhos parametrizados aceitam contagem dinâmica de parâmetros. |

### 2.2 `engine::core::` — engines e adapters internos

| Item | Descrição |
|---|---|
| `ExecutionEngine` | Engine de query com `SpanGuard`, prepared cache, plugin dispatch. |
| `ConnectionManager` | Gerencia ciclo de vida de `CachedConnection`. |
| `BatchExecutor`, `BatchParam`, `BatchQuery` | Execução em lote. |
| `ArrayBinding` | Bulk INSERT via `SQL_ATTR_PARAMSET_SIZE` com identifiers quotados. |
| `BulkCopyExecutor`, `BulkCopyFormat` | SQL Server BCP wrapper (feature `sqlserver-bcp`). |
| `ParallelBulkInsert` (`ParallelMode::{Independent, PerChunkTransactional}`) | rayon + chunked insert. |
| `QueryPipeline`, `QueryPlan` | DAG simples para encadear operações. |
| `MemoryEngine` | Buffer pool com quota global. |
| `MetadataCache`, `TableSchema`, `ColumnMetadata` | LRU+TTL de schemas. |
| `PreparedStatementCache`, `PreparedStatementMetrics` | Cache de SQL strings. |
| `DiskSpillStream`, `DiskSpillWriter`, `SpillReadSource` | Spill em disco com Drop seguro. |
| `DriverCapabilities` | Capacidades por engine. |
| `ProtocolEngine`, `ProtocolVersion` | Selector de protocolo wire. |
| `SecurityLayer`, `SecureBuffer` | Camada de segurança. |

### 2.3 `engine::identifier::` — validação e quoting

| Item | Descrição |
|---|---|
| `validate_identifier(name) -> Result<()>` | Whitelist `[A-Za-z_][A-Za-z0-9_]{0,127}`. |
| `quote_identifier(name, style)` | Quoting per-DB (`""`, `[]`, `` ` ``). |
| `quote_identifier_default(name)` | Atalho SQL-92 com `""`. |
| `quote_qualified_default(qualified)` | `schema.table` → `"schema"."table"`. |
| `IdentifierQuoting::{DoubleQuote, Brackets, Backtick}` | Estilo de quoting. |
| `MAX_IDENTIFIER_LEN = 128` | Limite conservador. |

### 2.4 `error::` — sistema de erros estruturados

```rust
pub enum OdbcError {
    OdbcApi(String),
    InvalidHandle(u32),
    EmptyConnectionString,
    EnvironmentNotInitialized,
    Structured { sqlstate: [u8; 5], native_code: i32, message: String },
    PoolError(String),
    InternalError(String),
    ValidationError(String),
    UnsupportedFeature(String),
    NoMoreResults,
    MalformedPayload(String),
    RollbackFailed(String),
    ResourceLimitReached(String),
    Cancelled,
    WorkerCrashed(String),
    BulkPartialFailure { rows_inserted_before_failure, failed_chunks, detail },
}

pub enum ErrorCategory { Transient, Fatal, Validation, ConnectionLost }
```

Métodos: `sqlstate()`, `native_code()`, `message()`, `is_retryable()`,
`is_connection_error()`, `error_category()`, `to_structured()`.

### 2.5 `protocol::` — codecs binários

| Item | Descrição |
|---|---|
| `RowBuffer`, `ColumnMetadata` | Buffer linha-orientado. |
| `RowBufferV2`, `ColumnBlock`, `ColumnData`, `CompressionType` | Buffer columnar v2 com compressão. |
| `RowBufferEncoder`, `ColumnarEncoder` | Encoders para os dois formatos. |
| `BinaryProtocolDecoder`, `DecodedResult`, `ColumnInfo` | Decoder do formato wire. |
| `compress`, `decompress` | Zstd/Lz4. |
| `Arena` | Bump allocator para hot path. |
| `row_buffer_to_columnar` | Converte row → columnar com bind binário. |
| `MultiResultItem`, `encode_multi`, `decode_multi` | Multi-resultset. |
| `OdbcType` | Enum com 19 variantes, mapeamento SQL ↔ Rust (discriminantes 1–19 estáveis). |
| `BulkInsertPayload`, `BulkColumnSpec`, `BulkColumnData`, `BulkColumnType`, `BulkTimestamp` | Payload de bulk insert. |
| `parse_bulk_insert_payload`, `serialize_bulk_insert_payload` | Round-trip com caps `MAX_BULK_*`. |
| `null_bitmap_size`, `is_null`, `is_null_strict` | Bitmap helpers. |
| `ParamValue`, `serialize_params`, `deserialize_params`, `param_values_to_strings` | Sistema de parâmetros (v0). |

### 2.6 `pool::` — connection pool

| Item | Descrição |
|---|---|
| `ConnectionPool` | Wrapper r2d2 com `PoolAutocommitCustomizer` e snapshot da config resolvida para resize seguro. |
| `PoolOptions` | `{idle_timeout, max_lifetime, connection_timeout}`. |
| `PooledConnectionWrapper` | Acessores `get_connection`/`get_connection_mut`. |

### 2.7 `plugins::` — sistema de drivers

| Item | Descrição |
|---|---|
| `DriverPlugin` (trait) | `name`, `get_capabilities`, `map_type`, `optimize_query`, `get_optimization_rules`. |
| `DriverCapabilities` | `{prepared, batch, streaming, array_fetch, max_row_array_size, name, version}`. |
| `OptimizationRule::*` | Hints de otimização por engine. |
| `PluginRegistry` | Registro thread-safe com `is_supported()` e `plugin_id_for_dbms_name()`. |
| Implementações | `SqlServerPlugin`, `OraclePlugin`, `PostgresPlugin`, `MySqlPlugin`, `MariaDbPlugin`, `SybasePlugin`, `SqlitePlugin`, `Db2Plugin`, `SnowflakePlugin` (9 plugins). |

### 2.8 `security::` — secrets & sanitização

| Item | Descrição |
|---|---|
| `Secret`, `SecretManager` | Storage zerável; `with_secret()`. |
| `SecureBuffer` | Buffer zerável; `with_bytes()`. |
| `AuditLogger` | Eventos in-memory com truncagem. |
| `sanitize_connection_string` | Respeita `{...}`, 14 chaves secretas. |

### 2.9 `observability::` — métricas, traces, logs

| Item | Descrição |
|---|---|
| `Metrics`, `QueryMetrics`, `PoolMetrics` | Contadores e histograma fixo (1 000 amostras). |
| `Tracer`, `QuerySpan` | Spans por query com metadata. |
| `SpanGuard` | RAII para evitar leak em error paths. |
| `StructuredLogger` | Logger com sanitização de SQL. |
| `sanitize_sql_for_log` | Mascara literais; opt-out via `ODBC_FAST_LOG_RAW_SQL=1`. |

### 2.10 `observability::telemetry::` — OpenTelemetry

| Item | Descrição |
|---|---|
| `ConsoleExporter` | Exporter para stdout. |
| `OtlpExporter` | Exporter HTTP OTLP (feature `observability`). |
| `TelemetryExporter` (trait) | Interface comum. |
| FFI: `otel_init` … `otel_shutdown` | Bindings OpenTelemetry (ver $1.20). |

### 2.11 `versioning::` — protocolo & ABI

| Item | Descrição |
|---|---|
| `ApiVersion::current()` | Lê `env!("CARGO_PKG_VERSION")`. |
| `AbiVersion::current()` | ABI estável (**1.1**; aditiva desde 1.0). |
| `ProtocolVersion::current()` | Wire format (V2). |
| Métodos | `is_compatible_with`, `is_breaking_change`. |

### 2.12 `ffi::guard::` — wrappers de segurança FFI

| Item | Descrição |
|---|---|
| `call_int<F>`, `call_id<F, U>`, `call_ptr<F, T>`, `call_size<F>` | Wrappers `catch_unwind` para os tipos de retorno. |
| `FfiError` (`#[repr(i32)]`) | Códigos negativos: `NullPointer (-1)` … `Cancelled (-9)`, `Generic (-100)`. |
| `ffi_guard_int!`, `ffi_guard_id!`, `ffi_guard_ptr!` | Açúcar sintático. |

---

## 3. Capacidades por feature flag (`Cargo.toml`)

| Feature | Default | Adiciona |
|---|---|---|
| `observability` | ✓ | `OtlpExporter` (HTTP via `ureq`). |
| `test-helpers` | ✗ | `load_dotenv()` para carregar `.env` em testes. |
| `block-cursor-fetch` | ✓ | `BlockCursor` + `ColumnarAnyBuffer` row-major fetch e rota colunar direta (`engine::core::block_fetch` / `columnar_fetch`). Batch tunável via `ODBC_FAST_BLOCK_FETCH_BATCH`. |
| `statement-handle-reuse` | ✓ | LRU per-conexão de `OwnedPreparedStatement` (RAII que confina o `mem::transmute` em um único ponto). Reutiliza parâmetros legacy sem NULL ou com tipo inferível; streaming MULT invalida no erro/cancelamento/abandono. |
| `sqlserver-bcp` | ✗ | `BulkCopyExecutor` (Windows + DLL `bcp.dll`). |
| `ffi-tests` | ✗ | Habilita `tests/ffi_compatibility_test.rs` e expõe FFI no `lib`. |
| `xa-dtc` | ✗ | XA / 2PC no SQL Server via MSDTC (Windows-only, COM + `windows` crate). |
| `xa-oci` | ✗ | Adaptador OCI experimental. O fluxo Oracle suportado usa `SYS.DBMS_XA` via ODBC. |
| `columnar-v2` | ✗ | Constantes de protocolo columnar v2 e bench de referência. |

Para optar pelos perfis legados (caminho per-cell sem reuso de prepared):
`odbc_engine = { version = "...", default-features = false, features = ["test-helpers", "observability"] }`.

---

## 4. Mapeamento Dart ↔ FFI (resumo)

O package Dart `odbc_fast` consome a ABI C via `dart:ffi`. Os helpers de mais alto nível em Dart cobrem:

| Capacidade Rust FFI | Helper Dart típico |
|---|---|
| `odbc_supports_describe_query_v1` / `odbc_describe_query_v1` | [Extensão de OdbcService](Features/queries.md#prepared-metadata) |
| `odbc_connect*` / `odbc_disconnect` | `NativeOdbcConnection` / `IOdbcService.connect` |
| `odbc_pool_*` | `IPoolService` / `OdbcPoolFactory` (native barrel) |
| `odbc_transaction_*` / `odbc_savepoint_*` | `ITransactionService` / `TransactionHandle` |
| `odbc_xa_*` | `XaTransactionHandle` / `IOdbcService.runInXaTransaction` |
| `odbc_exec_query*` / `odbc_exec_query_multi*` | `executeQuery*` / `executeQueryMultiFull` / `executeQueryMultiParamValues` / `executeQueryDirectedParams` |
| `odbc_execute_async`, `odbc_async_*` | `Future<Result>` / async lifecycle APIs |
| `odbc_stream_*` | `streamQuery` (batched default), `streamQueryBuffer` (legado), `streamQueryMulti` (coalescido) e `streamQueryMultiBatches` (um item por fetch) |
| `streamQueryColumnar` (Dart) | [Processamento colunar por lote](../lib/infrastructure/repositories/runners/stream_columnar_runner.dart) e [seleção de suporte](../lib/infrastructure/repositories/runners/stream_capability_policy.dart) |
| `recommendedResultEncoding` | `ServiceLocator` / `ResolvedOdbcUsageProfile` (server presets → columnar) |
| `zeroCopyResultThresholdBytes` | `ffi_buffer_helper.dart` — **32 KiB**, disponível para buffers transitórios alocados por Dart sem depender de símbolo nativo opcional |
| `odbc_bulk_insert_*` | `bulkInsert` / `bulkInsertParallel` |
| `odbc_catalog_*` | `catalogTables` / `catalogColumns` / … |
| `odbc_build_upsert_sql` / `odbc_append_returning_sql` / `odbc_get_session_init_sql` | `OdbcDriverFeatures` |
| `otel_*` | OpenTelemetry export bridge (`odbc_fast_native.dart`) |
| `odbc_columnar_decompress*` | `columnarDecompressWithNative()` |

---

## 5. Itens NÃO expostos (intencionalmente internos)

- `engine::core::sqlserver_bcp` — só compilado em Windows + feature `sqlserver-bcp`.
- `handles::CachedConnection` — interno do pool.
- `async_bridge` — runtime Tokio compartilhado.
- `ffi::guard::*` (call_*) — APIs internas para implementar `extern "C"`.
- `engine::core::pipeline::QueryPipeline` — DAG em desenvolvimento.
- `engine::core::memory_engine::MemoryEngine` — buffer pool interno.

---

## 6. Referências para conferência

| Contrato | Fonte |
| --- | --- |
| Símbolos nativos e bindings | [Verificador de exportações](../tool/check_ffi_exports.dart) |
| Features e dependências opcionais | [Cargo.toml](../native/odbc_engine/Cargo.toml) |
| Plugins por driver | [Matriz de capacidades](CAPABILITIES_v3.md#compatibility-matrix) |
| Tipos, parâmetros e resultados | [Mapeamento de tipos](notes/TYPE_MAPPING.md) |

---

## 7. Suplemento Dart / protocolo

### 7.1 Entrada Dart nativa (`odbc_fast_native.dart`)

A maioria dos consumidores deve importar apenas `package:odbc_fast/odbc_fast.dart`.
Use `package:odbc_fast/odbc_fast_native.dart` quando precisar de superfícies FFI
ou de infraestrutura que o barrel principal omite de propósito:

| Símbolo / área | Barrel | `odbc_fast_native.dart` |
| -------------- | ------ | ----------------------- |
| `ServiceLocator`, `IOdbcService`, sub-interfaces, `IQueryRepository` / `IPoolRepository` / … | ✅ | ❌ Importe o barrel principal |
| `NativeOdbcConnection`, `AsyncNativeOdbcConnection` | ❌ | ✅ |
| `OdbcRepositoryImpl` (façade que compõe os runners) | ❌ | ✅ |
| `OdbcPoolFactory`, `PoolOptions` | Apenas `PoolOptions` | Factory e as mesmas opções de domínio |
| `AsyncError` / `AsyncErrorCode` | ❌ | ✅ |
| OpenTelemetry FFI (`OpenTelemetryFFI`) | ❌ | ✅ |
| `DriverCapabilitiesMapper` (JSON → domínio) | ❌ | ✅ |

Regra prática: **aplicação** → `odbc_fast.dart`; **demo/benchmark que fala FFI
direto ou monta `OdbcRepositoryImpl`** → acrescente `odbc_fast_native.dart`.
Evite `package:odbc_fast/infrastructure/...` em código de produto salvo símbolos
ainda não expostos. Consulte os [exemplos por tarefa](../example/README.md).

### 7.2 Tabela de arquivos

| Área | Arquivo(s) |
|---|---|
| `SqlDataType` e seus valores de `kind` | `lib/domain/types/sql_data_type.dart` |
| `ParamDirection` | `lib/domain/types/param_direction.dart` |
| `DirectedParam` / `serializeDirectedParams` (DRT1) | `lib/infrastructure/native/protocol/directed_param.dart` |
| Flags columnar v2 (detecção de cabeçalho) | `lib/infrastructure/native/protocol/columnar_v2_flags.dart` |
| `OdbcDriverFeatures` (upsert/returning/session init) | `lib/infrastructure/native/driver_capabilities_v3.dart` |
| `XaTransactionHandle` | [Contrato](../lib/domain/entities/xa_transaction_handle.dart) e [adaptador nativo](../lib/infrastructure/native/wrappers/xa_transaction_handle.dart) |
| `OdbcUsageProfile` / `ResolvedOdbcUsageProfile` | `lib/domain/entities/odbc_usage_profile.dart` and `lib/core/di/resolved_odbc_usage_profile.dart` |
