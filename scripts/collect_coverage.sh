#!/usr/bin/env bash
# Linux only. Run in a clean checkout against disposable databases.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${ODBC_COVERAGE_POSTGRES:?PostgreSQL Unicode DSN required}"
: "${ODBC_COVERAGE_MSSQL:?SQL Server DSN required}"
: "${ODBC_COVERAGE_MYSQL:?MySQL Unicode DSN required}"
: "${ODBC_COVERAGE_ORACLE:?Oracle DSN required}"
[[ $ODBC_COVERAGE_MYSQL == *'MySQL ODBC'* && $ODBC_COVERAGE_ORACLE == *'Oracle Instant Client'* &&
   $ODBC_COVERAGE_POSTGRES == *'PostgreSQL Unicode'* && $ODBC_COVERAGE_MSSQL == *'SQL Server'* ]] ||
  { echo 'Unexpected coverage drivers' >&2; exit 1; }
[[ ! -f .env && ! -f native/.env && ! -f native/odbc_engine/.env ]] ||
  { echo 'Use a clean checkout without local .env files' >&2; exit 1; }
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work"/{profiles,raw,rust}
export CI=true RUN_LIVE_TESTS=0 ENABLE_E2E_TESTS=0 ODBC_TEST_DSN='' ODBC_DSN=''
export ODBC_EXAMPLE_DISABLE_DSN=1 ODBC_FAST_SKIP_DOWNLOAD=true
export RUN_STRESS_TESTS=0 RUN_PERF_TESTS=0 RUN_SKIPPED_TESTS=0

native_report() {
  local name=$1
  shift
  local log="$work/$name.log"
  echo "Rust $name"
  (cd native && cargo tarpaulin --locked --engine llvm -p odbc_engine --skip-clean \
    --timeout 600 --out Lcov --output-dir "$work/rust/$name" "$@") >"$log" 2>&1 ||
    { tail -80 "$log" >&2; return 1; }
  grep 'test result:' "$log"
  python3 scripts/coverage_gate.py check-native "$name" "$log"
}

native_report offline --lib --tests -- --test-threads=1
features=(--features "test-helpers,ffi-tests")
native_report ffi "${features[@]}" --test ffi_compatibility_test -- --test-threads=1

export ENABLE_E2E_TESTS=1 RUN_LIVE_TESTS=1 ODBC_TEST_DSN="$ODBC_COVERAGE_MSSQL"
export ODBC_TEST_PG_DSN="$ODBC_COVERAGE_POSTGRES"
native_report liblive "${features[@]}" --lib -- ffi::tests:: --test-threads=1 --nocapture
native_report wire "${features[@]}" --lib -- sqlserver_wire --ignored --test-threads=1 --nocapture
native_report sqlserver "${features[@]}" \
  --test e2e_streaming_test --test e2e_pool_test --test e2e_execution_engine_test \
  --test e2e_statement_reuse_test --test e2e_catalog_test --test e2e_savepoint_test \
  --test e2e_async_api_test --test e2e_bulk_operations_test \
  --test e2e_ffi_refactor_regression_test --test e2e_batch_executor_test \
  --test e2e_transaction_access_mode_test --test e2e_transaction_lock_timeout_test \
  --test e2e_timeout_test --test e2e_structured_error_test --test e2e_driver_capabilities_test \
  --test e2e_basic_connection_test --test e2e_sqlserver_test --test e2e_multi_db_basic_test \
  -- --test-threads=1 --nocapture --skip test_e2e_access_mode_read_only_on_engines_with_native_hint
native_report streams "${features[@]}" --test regression_test -- m8_streaming_multi_result --test-threads=1 --nocapture
native_report contracts "${features[@]}" --test live_contract_test -- \
  --include-ignored --skip postgres --skip sqlite --test-threads=1 --nocapture

export ODBC_TEST_DSN="$ODBC_COVERAGE_POSTGRES"
native_report postgres "${features[@]}" --test e2e_xa_transaction_test --test live_contract_test -- \
  postgres --include-ignored --test-threads=1 --nocapture
native_report pg_basic "${features[@]}" --test e2e_multi_db_basic_test -- test_multi_db_ --test-threads=1 --nocapture
for engine in mysql oracle; do
  var="ODBC_COVERAGE_${engine^^}"
  export ODBC_TEST_DSN="${!var}"
  native_report "$engine" "${features[@]}" --test e2e_xa_transaction_test -- "test_e2e_xa_$engine" --test-threads=1 --nocapture
  native_report "${engine}_basic" "${features[@]}" --test e2e_multi_db_basic_test -- test_multi_db_ --test-threads=1 --nocapture
done
ODBC_TEST_DSN="$ODBC_COVERAGE_ORACLE" E2E_ORACLE_REFCURSOR=1 native_report cursor "${features[@]}" --test e2e_oracle_ref_cursor_test -- --ignored --test-threads=1 --nocapture
unset ODBC_TEST_PG_DSN
export ODBC_TEST_DSN='Driver={SQLite3};Database=:memory:;'
native_report sqlite_basic "${features[@]}" --test e2e_multi_db_basic_test -- test_multi_db_ --test-threads=1 --nocapture
native_report sqlite "${features[@]}" --test live_contract_test -- sqlite --ignored --test-threads=1 --nocapture

# Collect the engine lines exercised through the shared library by Dart too.
export RUN_LIVE_TESTS=0 ENABLE_E2E_TESTS=0 ODBC_TEST_DSN=''
(cd native && cargo build --locked --release -p odbc_engine &&
  cargo rustc --locked -p odbc_engine --lib -- -Cinstrument-coverage)
export ODBC_FAST_NATIVE_LIBRARY="$PWD/native/target/debug/libodbc_engine.so"
export LLVM_PROFILE_FILE="$work/profiles/%p-%m.profraw"
dart pub get

dart_report() {
  local name=$1
  shift
  local log="$work/dart-$name.log"
  echo "Dart $name"
  dart test --coverage="$work/raw/$name" --file-reporter="json:$work/$name.json" \
    -r expanded "$@" >"$log" 2>&1 || { grep -A10 '\[E\]' "$log" >&2; tail -10 "$log" >&2; return 1; }
  tail -1 "$log"
  python3 scripts/coverage_gate.py check-dart "$name" "$work/$name.json"
}

cc -shared -fPIC test/fixtures/core_symbols.c -o "$work/core.so"
ODBC_CORE_SYMBOL_FIXTURE="$work/core.so" dart_report legacy -j 1 test/integration/legacy_symbols_test.dart
dart_report offline -j 4 test/application test/domain test/infrastructure test/core test/hook \
  test/helpers/database_detection_test.dart test/public_api_exports_test.dart \
  test/native_assets_test.dart test/contract test/validation
export ENABLE_E2E_TESTS=1 RUN_LIVE_TESTS=1
ODBC_TEST_DSN="$ODBC_COVERAGE_MYSQL" dart_report mysql_smoke -j 1 test/e2e/odbc_smoke_test.dart
ODBC_TEST_DSN="$ODBC_COVERAGE_ORACLE" dart_report oracle_smoke -j 1 test/e2e/odbc_smoke_test.dart
ODBC_TEST_DSN='Driver={SQLite3};Database=:memory:;' dart_report sqlite_smoke -j 1 test/e2e/odbc_smoke_test.dart
common=(test/e2e/live_service_contract_test.dart test/e2e/transaction_evidence_test.dart
  test/e2e/odbc_smoke_test.dart test/e2e/stream_query_multi_test.dart)
export ODBC_TEST_DSN="$ODBC_COVERAGE_POSTGRES" ODBC_E2E_TRANSACTION_EVIDENCE=postgres ODBC_CONTRACT_DB=postgres
export E2E_PG_DIRECTED_OUT=1 ODBC_DESCRIBE_TEST_DSN="$ODBC_TEST_DSN" ODBC_DESCRIBE_EXPECT=current
dart_report postgres -j 1 "${common[@]}" test/e2e/postgres_description_test.dart test/e2e/postgres_directed_out_test.dart
export ODBC_TEST_DSN="$ODBC_COVERAGE_MSSQL" ODBC_E2E_TRANSACTION_EVIDENCE=mssql ODBC_CONTRACT_DB=mssql
export E2E_MSSQL_DIRECTED_OUT=1 E2E_MSSQL_DIRECTED_OUT_MULTI=1 ODBC_EXAMPLE_DISABLE_DSN=0
dart_report sqlserver -j 1 "${common[@]}" test/e2e/mssql_directed_out_test.dart \
  test/e2e/mssql_directed_out_multi_rset_test.dart test/e2e/mssql_large_parameters_test.dart \
  test/e2e/mssql_native_types_test.dart test/e2e/mssql_unicode_sql_test.dart test/e2e/mssql_examples_test.dart
dart_report integration -j 1 test/integration/named_parameters_integration_test.dart \
  test/integration/pool_integration_test.dart test/integration/streaming_integration_test.dart \
  test/integration/multi_result_integration_test.dart
# Re-run the six gated offline cases with their actual prerequisites.
RUN_SKIPPED_TESTS=1 ODBC_CUSTOM_LIB_PATH="$ODBC_FAST_NATIVE_LIBRARY" \
  dart_report configured -j 1 test/native_assets_test.dart test/validation/m2_validation_test.dart \
    test/application/services/odbc_service_integration_simple_test.dart
export ODBC_TEST_DSN='Driver={SQLite3};Database=:memory:;' ODBC_REQUIRED_TEST_DB=sqlite
dart_report sqlite test/e2e/sqlite_unicode_sql_test.dart
dart run coverage:format_coverage --lcov --in="$work/raw" --out="$work/dart.info" \
  --packages=.dart_tool/package_config.json --report-on=lib
llvm="$(rustc --print sysroot)/lib/rustlib/$(rustc -vV | sed -n 's/^host: //p')/bin"
"$llvm/llvm-profdata" merge -sparse "$work/profiles" -o "$work/ffi.profdata"
"$llvm/llvm-cov" export --format=lcov --instr-profile="$work/ffi.profdata" \
  "$ODBC_FAST_NATIVE_LIBRARY" >"$work/ffi.info"
python3 scripts/coverage_gate.py report "$work"
