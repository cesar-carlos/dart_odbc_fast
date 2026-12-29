import 'dart:ffi';
import 'dart:io';

import 'package:odbc_fast/infrastructure/native/bindings/odbc_bindings.dart';
import 'package:test/test.dart';

void main() {
  final path = Platform.environment['ODBC_CORE_SYMBOL_FIXTURE'];
  group(
    'engine without optional exports',
    () {
      late OdbcBindings api;
      setUpAll(() {
        final library = DynamicLibrary.open(path!);
        addTearDown(library.close);
        api = OdbcBindings(library);
      });
      test('should_report_absent_capabilities_without_executing_sql', () {
        expect(
          [
            api.supportsAuditApi,
            api.supportsDriverCapabilitiesApi,
            api.supportsConnectionDbmsInfoApi,
            api.supportsCapabilitiesApi,
            api.supportsMetadataCacheApi,
            api.supportsStructuredErrorForConnection,
            api.supportsDescriptionApi,
            api.supportsPoolCreateWithOptions,
            api.supportsExecQueryMultiParams,
            api.supportsExecQueryMultiFetch,
            api.supportsExecQueryMultiParamsFetch,
            api.supportsExecuteOptions,
            api.supportsExecQueryParamsOptions,
            api.supportsExecQueryParamsFetch,
            api.supportsAsyncExecuteApi,
            api.supportsAsyncExecuteParamsApi,
            api.supportsAsyncExecuteParamsOptionsApi,
            api.supportsAsyncExecuteParamsFetchApi,
            api.supportsStreamResultEncodingOptions,
            api.supportsStreamStartParamsOptions,
            api.supportsStreamStartParams,
            api.supportsStreamAsyncEncodingOptions,
            api.supportsStreamAsyncStartParams,
            api.supportsMultiResultStreamEncodingOptions,
            api.supportsMultiResultStreamAsyncEncodingOptions,
            api.supportsAsyncStreamApi,
            api.supportsMultiResultStream,
            api.supportsAsyncMultiResultStream,
            api.supportsMultiResultStreamParams,
            api.supportsAsyncMultiResultStreamParams,
            api.supportsTransactionAccessMode,
            api.supportsTransactionLockTimeout,
            api.supportsXa,
            api.supportsNativeTypes,
          ],
          everyElement(isFalse),
        );
        expect(api.parallelWithDiagnostics, isNull);
        expect(api.multiWithCounts, isNull);
        expect(api.subscribe(1, 1), isFalse);
      });
      test('should_preserve_absent_query_and_stream_return_contracts', () {
        expect(api.odbc_stream_multi_start_batched(1, nullptr, 128), isNull);
        expect(api.odbc_stream_multi_start_async(1, nullptr, 128), isNull);
        expect(api.odbc_stream_poll_async(1, nullptr), isNull);
        expect(
          api.odbc_exec_query_params_fetch(
            1,
            nullptr,
            nullptr,
            0,
            0,
            1,
            nullptr,
            0,
            nullptr,
          ),
          -1,
        );
        expect(
          () => api.odbc_exec_query_multi_params(
            1,
            nullptr,
            nullptr,
            0,
            nullptr,
            0,
            nullptr,
          ),
          throwsStateError,
        );
      });
      test('should_reject_xa_operations_before_dereferencing_buffers', () {
        for (final call in [
          () => api.odbc_xa_start(1, 0, nullptr, 0, nullptr, 0),
          () => api.odbc_xa_end(1),
          () => api.odbc_xa_prepare(1),
          () => api.odbc_xa_commit_prepared(1),
          () => api.odbc_xa_rollback_prepared(1),
          () => api.odbc_xa_commit_one_phase(1),
          () => api.odbc_xa_rollback_active(1),
          () => api.odbc_xa_recover_count(1),
          () => api.odbc_xa_recover_get(
                0,
                nullptr,
                nullptr,
                0,
                nullptr,
                nullptr,
                0,
                nullptr,
              ),
          () => api.odbc_xa_resume_prepared(1, 0, nullptr, 0, nullptr, 0),
        ]) {
          expect(call, throwsUnsupportedError);
        }
      });
    },
    skip: path == null
        ? 'Set ODBC_CORE_SYMBOL_FIXTURE to the lookup-only library'
        : false,
  );
}
