# Queries and parameters

Identify which part changed the SQL or the value. Parsing, wire encoding and driver binding have separate tests.

| Change | Start here | Focused checks |
| --- | --- | --- |
| executeQueryParamValues and ResultEncoding | [wire selection](../../lib/domain/entities/result_encoding.dart), [query runner](../../lib/infrastructure/repositories/runners/odbc_query_runner.dart), [sync path](../../lib/infrastructure/repositories/runners/odbc_query_sync_runner.dart) | [encoding selection](../../test/infrastructure/repositories/runners/query_result_encoding_routing_test.dart), [execution](../../test/infrastructure/repositories/odbc_repository_impl/query_runner_test.dart) |
| Named placeholders and quoting | [NamedParameterParser](../../lib/infrastructure/native/protocol/named_parameter_parser.dart) | [SQL parsing](../../test/infrastructure/native/protocol/named_parameter_parser_test.dart), [async binding](../../test/infrastructure/native/async_connection/connection_named_params_test.dart) |
| SqlDataType and input ParamValue tags | [type](../../lib/domain/types/sql_data_type.dart), [conversion](../../lib/infrastructure/native/protocol/param_value_conversion.dart), [wire](../../lib/infrastructure/native/protocol/param_value_wire.dart) | [Dart values](../../test/infrastructure/native/protocol/param_value_test.dart), [Rust decoder](../../native/odbc_engine/src/protocol/param_value/tests.rs) |
| Nullable parameters and SQL NULL | [binding plan](../../native/odbc_engine/src/engine/core/execution/param_binding.rs), [prepared handles](../../native/odbc_engine/src/handles/cached_connection.rs), [batch](../../native/odbc_engine/src/engine/core/batch_executor/planning.rs) | [markers](../../native/odbc_engine/src/engine/core/execution/tests.rs), [type inference](../../native/odbc_engine/src/protocol/param_value/tests.rs) |
| describeQuery, supportsDescribeQuery and PostgreSQL prepared metadata | [PreparedColumnMetadata](../../lib/domain/entities/column_metadata.dart), [Service extension](../../lib/application/services/odbc_service.dart), [optional ABI](../../native/odbc_engine/src/ffi/capabilities/postgres_description.rs) | [Live regression](../../test/e2e/postgres_description_test.dart), [No fallback](../../test/application/repositories/odbc_repository_extension_test.dart), [decoding](../../test/infrastructure/repositories/runners/prepared_fetch_size_test.dart), [bindings](../../test/infrastructure/native/bindings/odbc_bindings_test.dart) |
| Prepared statements, reuse and fetch size | [prepared runner](../../lib/infrastructure/repositories/runners/odbc_query_prepared_runner.dart), [cache](../../native/odbc_engine/src/engine/core/prepared_cache.rs) | [fetch size](../../test/infrastructure/repositories/runners/prepared_fetch_size_test.dart), [invalidation](../../native/odbc_engine/tests/prepared_cache_invalidation_test.rs) |
| DRT1, OUT and INOUT | [directed parameters](../../lib/infrastructure/native/protocol/directed_param.dart), [output binding](../../native/odbc_engine/src/engine/core/output_aware_params.rs) | [directions](../../test/contract/directed_param_out_capability_test.dart), [validation](../../test/infrastructure/native/protocol/directed_param_out_validation_test.dart) |
| Oracle REF CURSOR and RC1 | [Oracle adapter](../../native/odbc_engine/src/engine/core/ref_cursor_oracle.rs), [trailers](../../lib/infrastructure/native/protocol/binary_protocol_trailers.dart) | [OUT parsing](../../test/infrastructure/native/protocol/multi_result_parser_multi_out_test.dart), [Oracle live only](../../native/odbc_engine/tests/e2e_oracle_ref_cursor_test.rs) |

## Prepared metadata

[Usage](../../README.md#describe-a-query-before-execution) requires both
optional exports and a direct connection. The check reads the DBMS and
driver through SQLGetInfo. The engine checks them again under the same
connection lock used for preparation. A probe cannot guarantee that a
particular statement will prepare.

Use one parameter-free SELECT starting with a separate SELECT token.
The conservative check rejects NUL, semicolons and question marks anywhere,
including literals. It is not a SQL parser. The caller owns validation,
authorization, timeouts, transaction state and connection lifetime.
Preparation may acquire locks or fail inside a transaction. No execution,
fetch, statement cache, reconnect or replay is attempted.

The immutable list preserves duplicate labels and one-based positions.
`sqlType` is a signed ODBC code. Zero becomes null. `size` is the ODBC
column size. Only exact numeric columns supply precision and scale.
Unknown nullability stays null. This version leaves `nativeType` null.
See [ABI and limits](../../native/doc/ffi_api.md#prepared-metadata)
and [live checks](../TESTING.md#prepared-description).

For supported directions see the [capability matrix](../notes/TYPE_MAPPING.md#312-directional-capability-matrix-canonical). Follow [results](results.md) if the bound values are correct and the returned rows or trailers differ.
