# FFI, build and validation

Choose the boundary being changed. For a symbol, find the defining Rust module and the Dart lookup by name before opening generated files.

| Change | Start here | Focused checks |
| --- | --- | --- |
| ABI or exported symbol | [definitions](../../native/odbc_engine/src/ffi/), [exports](../../native/odbc_engine/odbc_exports.def), [cbindgen](../../native/odbc_engine/cbindgen.toml), [Dart lookup](../../lib/infrastructure/native/bindings/odbc_bindings.dart) | [export check](../../tool/check_ffi_exports.dart), [bindings](../../test/infrastructure/native/bindings/ffi_exports_contract_test.dart), [ABI](../../native/odbc_engine/tests/abi_test.rs) |
| Columnar binding generation | [build script](../../native/odbc_engine/build.rs), [generator](../../tool/ffigen.dart) | [FFI contract](../../test/infrastructure/native/columnar_decompress_ffi_test.dart), [generation steps](../BUILD.md#ffi-bindings) |
| Zero-copy buffers and finalizers | [buffer helper](../../lib/infrastructure/native/bindings/ffi_buffer_helper.dart), [byte view](../../lib/infrastructure/native/bindings/native_byte_view.dart) | [allocation](../../test/infrastructure/native/bindings/ffi_buffer_helper_test.dart), [views](../../test/infrastructure/native/bindings/native_byte_view_test.dart) |
| Native assets or library resolution | [hook](../../hook/build.dart), [resolver](../../lib/src/native_assets/native_library_resolver.dart), [loader](../../lib/infrastructure/native/bindings/library_loader.dart) | [hook resolution](../../test/hook/native_library_resolver_test.dart), [runtime](../../test/infrastructure/native/bindings/library_loader_test.dart) |
| Cargo feature gates and CI | [manifest](../../native/odbc_engine/Cargo.toml), [CI matrix](../../.github/workflows/ci.yml) | [Rust tests](../TESTING.md#rust), [feature selection](../../.cursor/rules/rust_testing.mdc) |
| Documentation and examples | [package guide](../../README.md), [examples](../../example/README.md), [documentation](../README.md) | [contracts](../../test/documentation/docs_contract_test.dart), [example smoke](../../test/example/opt_in_examples_smoke_test.dart) |
| Performance or benchmark regression | [Dart cases](../../benchmarks/), [Rust cases](../../native/odbc_engine/benches/) | [method](../../.cursor/rules/performance.mdc), [commands](../PERFORMANCE.md#running-benchmarks) |
| Release and version alignment | [manifest](../../pubspec.yaml), [automation](../version/RELEASE_AUTOMATION.md), [workflow](../../.github/workflows/release.yml) | [release checks](../version/RELEASE_AUTOMATION.md#release-checklist), [docs](../../test/documentation/docs_contract_test.dart) |

For ABI changes run `dart tool/check_ffi_exports.dart` and update the [FFI tables](../API_SURFACE.md#1-ffi--superfície-c-abi). For live integration use only the relevant [opt-in flags](../TESTING.md#canonical-opt-in-environment-variables).
