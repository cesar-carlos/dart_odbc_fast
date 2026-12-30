import 'dart:isolate';

import 'package:odbc_fast/domain/errors/odbc_error.dart';
import 'package:odbc_fast/odbc_fast_native.dart';
import 'package:test/test.dart';

import '../../../helpers/load_env.dart';
import 'fake_workers.dart';

void main() {
  loadTestEnv();
  group('stream completion and failure', () {
    late ReceivePort events;
    late AsyncNativeOdbcConnection connection;

    Future<void> start({
      int status = 1,
      bool failFetch = false,
      bool failCleanup = false,
    }) async {
      events = ReceivePort();
      addTearDown(events.close);
      connection = AsyncNativeOdbcConnection(
        requestTimeout: const Duration(seconds: 5),
        isolateEntry: streamLifecycleWorker(
          events.sendPort,
          status: status,
          failFetch: failFetch,
          failCleanup: failCleanup,
        ),
      );
      addTearDown(connection.dispose);
      await connection.initialize();
    }

    Future<void> expectCleanup() async {
      expect(
        await events.take(2).toList().timeout(const Duration(seconds: 5)),
        [('streamCancel', 41), ('streamClose', 41)],
      );
    }

    const sql = 'SELECT 1';
    test('should_report_cancellation_when_async_poll_is_cancelled', () async {
      await start(status: -2);
      await expectLater(
        connection.streamAsync(1, sql).drain<void>(),
        throwsA(
          isA<AsyncError>().having(
            (e) => e.toOdbcError(),
            'failure',
            isA<CancelledError>(),
          ),
        ),
      );
      await expectCleanup();
    });

    test('should_reject_unknown_async_poll_status_as_protocol_error', () async {
      await start(status: 44);
      await expectLater(
        connection.streamAsync(1, sql).drain<void>(),
        throwsA(
          isA<AsyncError>().having(
            (e) => e.toOdbcError(),
            'failure',
            isA<MalformedPayloadError>(),
          ),
        ),
      );
      await expectCleanup();
    });

    test('should_retain_the_driver_failure_when_polling_fails', () async {
      await start(status: -1);
      await expectLater(
        connection.streamAsync(1, sql).drain<void>(),
        throwsA(
          isA<AsyncError>()
              .having((e) => e.message, 'message', 'poll rejected'),
        ),
      );
      await expectCleanup();
    });

    test('should_poll_and_close_a_low_level_batched_stream', () async {
      await start(status: 2);
      final id = await connection.streamMultiStartBatched(1, sql);
      expect(await connection.streamPollAsync(id), 2);
      expect(await connection.streamClose(id), isTrue);
      expect(await events.first, ('streamClose', id));
    });

    for (final mode in ['buffered', 'batched', 'columnar', 'async']) {
      Future<void> run({int? limit}) => switch (mode) {
            'buffered' => connection
                .streamQuery(1, sql, maxBufferBytes: limit)
                .drain<void>(),
            'batched' => connection
                .streamQueryBatched(1, sql, maxBufferBytes: limit)
                .drain<void>(),
            'columnar' => connection
                .streamQueryColumnarBatched(1, sql, maxBufferBytes: limit)
                .drain<void>(),
            _ => connection
                .streamAsync(1, sql, maxBufferBytes: limit)
                .drain<void>(),
          };
      test('should_release_${mode}_stream_when_buffer_limit_is_exceeded',
          () async {
        await start();
        await expectLater(
          run(limit: 1),
          throwsA(
            isA<AsyncError>().having(
              (error) => error.code,
              'code',
              AsyncErrorCode.resourceExhausted,
            ),
          ),
        );
        await expectCleanup();
      });
      test('should_preserve_${mode}_fetch_error_when_both_cleanup_steps_fail',
          () async {
        await start(failFetch: true, failCleanup: true);
        await expectLater(
          run(),
          throwsA(
            isA<OdbcError>()
                .having((e) => e.message, 'primary', 'fetch rejected')
                .having(
              (e) => e.details.secondaryErrors.map((s) => s.details.operation),
              'secondary errors',
              ['streamCancel', 'streamClose'],
            ),
          ),
        );
        await expectCleanup();
      });
    }
  });

  group('AsyncNativeOdbcConnection streaming protocol', () {
    late AsyncNativeOdbcConnection async;

    setUp(() {
      async = AsyncNativeOdbcConnection(
        isolateEntry: fakeWorkerStreamingSupport,
      );
    });

    tearDown(() {
      async.dispose();
    });

    test('streamQueryBatched should parse streamed native payload', () async {
      await async.initialize();
      final chunks =
          await async.streamQueryBatched(1, 'SELECT 1', fetchSize: 10).toList();

      expect(chunks.length, equals(1));
      expect(chunks.first.rowCount, equals(1));
      expect(chunks.first.columnCount, equals(1));
      expect(chunks.first.columns.first.name, equals('id'));
      expect(chunks.first.rows.first.first, equals(1));
    });

    test('streamQuery should parse streamed native payload', () async {
      await async.initialize();
      final chunks = await async.streamQuery(1, 'SELECT 1').toList();

      expect(chunks.length, equals(1));
      expect(chunks.first.rowCount, equals(1));
      expect(chunks.first.columnCount, equals(1));
      expect(chunks.first.columns.first.name, equals('id'));
      expect(chunks.first.rows.first.first, equals(1));
    });
  });

  group('AsyncNativeOdbcConnection async stream', () {
    test('streamAsync should poll and parse streamed native payload', () async {
      final async = AsyncNativeOdbcConnection(
        isolateEntry: fakeWorkerAsyncStreamSupport,
      );
      await async.initialize();

      final chunks = await async.streamAsync(1, 'SELECT 1').toList();
      expect(chunks.length, equals(1));
      expect(chunks.first.rowCount, equals(1));
      expect(chunks.first.columnCount, equals(1));
      expect(chunks.first.columns.first.name, equals('id'));
      expect(chunks.first.rows.first.first, equals(1));

      async.dispose();
    });
  });

  group('AsyncNativeOdbcConnection streaming failures', () {
    test('streamQuery should throw AsyncError when stream start fails',
        () async {
      final async = AsyncNativeOdbcConnection(
        isolateEntry: fakeWorkerStreamStartFailure,
      );
      await async.initialize();

      await expectLater(
        () => async.streamQuery(1, 'SELECT 1').toList(),
        throwsA(
          isA<AsyncError>()
              .having((e) => e.code, 'code', AsyncErrorCode.queryFailed)
              .having(
                (e) => e.message,
                'message',
                contains('stream start failed'),
              ),
        ),
      );
      async.dispose();
    });

    test(
      'streamQuery should close failed stream before next start attempt',
      () async {
        final async = AsyncNativeOdbcConnection(
          isolateEntry: fakeWorkerFetchFailureRequiresClose,
        );
        await async.initialize();

        Future<void> runAndExpectFetchFailure() async {
          await expectLater(
            () => async.streamQuery(1, 'SELECT 1').toList(),
            throwsA(
              isA<AsyncError>()
                  .having((e) => e.code, 'code', AsyncErrorCode.queryFailed)
                  .having(
                    (e) => e.message,
                    'message',
                    contains('fetch failed'),
                  ),
            ),
          );
        }

        await runAndExpectFetchFailure();
        await runAndExpectFetchFailure();
        async.dispose();
      },
    );
  });
}
