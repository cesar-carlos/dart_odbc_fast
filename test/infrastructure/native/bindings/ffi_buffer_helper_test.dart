import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:odbc_fast/infrastructure/native/bindings/ffi_buffer_helper.dart';
import 'package:test/test.dart';

void main() {
  test('rejects nonpositive budgets and inconsistent success lengths', () {
    for (final transient in [false, true]) {
      expect(
        callWithBuffer(
          (_, __, ___) => fail('invalid size'),
          initialSize: 0,
          preferTransient: transient,
        ),
        isNull,
      );
      expect(
        callWithBuffer(
          (_, size, written) {
            written.value = size + 1;
            return 0;
          },
          initialSize: 8,
          preferTransient: transient,
        ),
        isNull,
      );
    }
    expect(
      streamCallWithBuffer(
        (_, __, ___, ____) => fail('invalid limit'),
        maxSize: 0,
      ),
      isNull,
    );
    expect(
      streamCallWithBuffer(
        (_, size, written, more) {
          written.value = size + 1;
          return 0;
        },
        initialSize: 8,
      ),
      isNull,
    );
  });

  test('reentrant transient calls preserve the outer count and stream flag',
      () {
    final payload = callWithBuffer(
      (buf, size, written) {
        buf.value = 45;
        written.value = 1;
        final nested = callWithBuffer((_, __, ___) => 0, preferTransient: true);
        expect(nested, isEmpty);
        return 0;
      },
      preferTransient: true,
    );
    expect(payload, [45]);

    final stream = streamCallWithBuffer((buf, size, written, more) {
      buf.value = 46;
      written.value = 1;
      more.value = 1;
      final nested = streamCallWithBuffer((_, __, ___, ____) => -1);
      expect(nested, isNull);
      return 0;
    });
    expect(stream?.data, [46]);
    expect(stream?.hasMore, isTrue);
  });

  test('transient callback failures release reusable buffers', () {
    expect(
      () => callWithBuffer(
        (_, __, ___) => throw StateError('abort'),
        preferTransient: true,
      ),
      throwsStateError,
    );
    expect(
      () => streamCallWithBuffer(
        (_, __, ___, ____) => throw StateError('abort'),
      ),
      throwsStateError,
    );
    expect(callWithBuffer((_, __, ___) => 0, preferTransient: true), isEmpty);
    expect(streamCallWithBuffer((_, __, ___, ____) => 0)?.data, isNull);
  });

  test('materialization respects borrowed, transferred and detached ownership',
      () {
    final data = malloc<Uint8>(2)..value = 7;
    final borrowed = materializeFfiBytes(
      data,
      1,
      transferOwnership: false,
      allowZeroCopy: true,
    );
    data.value = 8;
    expect(borrowed, [7]);
    expect(
      materializeFfiBytes(
        data,
        1,
        transferOwnership: true,
        allowZeroCopy: false,
      ),
      [8],
    );
    expect(
      materializeFfiBytes(
        malloc<Uint8>(),
        0,
        transferOwnership: true,
        allowZeroCopy: false,
      ),
      isEmpty,
    );
    final owned = materializeFfiBytes(
      malloc<Uint8>(zeroCopyResultThresholdBytes),
      zeroCopyResultThresholdBytes,
      transferOwnership: true,
      allowZeroCopy: true,
    );
    final payload = detachZeroCopyPayload(owned)!;
    expect(payload.length, zeroCopyResultThresholdBytes);
    releaseAdoptedNativePayload(payload);
  });

  test('crossing zero copy threshold retries only within the limit', () {
    final sizes = <int>[];
    final data = callWithBuffer(
      (buf, size, written) {
        sizes.add(size);
        if (size < zeroCopyResultThresholdBytes) {
          written.value = zeroCopyResultThresholdBytes;
          return -2;
        }
        buf.value = 42;
        written.value = 1;
        return 0;
      },
      initialSize: 16,
      maxSize: zeroCopyResultThresholdBytes,
    );
    expect(data, [42]);
    expect(sizes, [16, zeroCopyResultThresholdBytes]);
  });

  test('zero-copy result buffers do not require a native release symbol', () {
    resetZeroCopyResultBufferBindingForTest();

    expect(isZeroCopyResultBufferAvailable, isTrue);
  });

  group('callWithBuffer', () {
    test('should invoke callback again when buffer is too small', () {
      var calls = 0;
      final attemptedSizes = <int>[];

      final result = callWithBuffer(
        (buf, bufLen, outWritten) {
          calls++;
          attemptedSizes.add(bufLen);
          if (bufLen < 6) {
            outWritten.value = 6;
            return -2;
          }
          buf.asTypedList(6).setAll(0, [1, 2, 3, 4, 5, 6]);
          outWritten.value = 6;
          return 0;
        },
        initialSize: 2,
        maxSize: 8,
      );

      expect(calls, equals(2));
      expect(attemptedSizes, equals([2, 6]));
      expect(result, equals([1, 2, 3, 4, 5, 6]));
    });

    test('uses scratch pool slots for reentrant calls', () {
      Uint8List? innerResult;

      final outerResult = callWithBuffer(
        (outerBuf, outerLen, outerWritten) {
          final outerBytes = outerBuf.asTypedList(outerLen);
          outerBytes[0] = 1;

          innerResult = callWithBuffer(
            (innerBuf, innerLen, innerWritten) {
              innerBuf.asTypedList(innerLen).setAll(0, [9, 8]);
              innerWritten.value = 2;
              return 0;
            },
            initialSize: 2,
            maxSize: 2,
          );

          expect(outerBytes[0], equals(1));
          outerBytes[1] = 2;
          outerWritten.value = 2;
          return 0;
        },
        initialSize: 2,
        maxSize: 2,
      );

      expect(innerResult, equals([9, 8]));
      expect(outerResult, equals([1, 2]));
    });

    test('returns null when callback reports a hard failure', () {
      final result = callWithBuffer(
        (_, __, ___) => 1,
        initialSize: 8,
        maxSize: 8,
      );

      expect(result, isNull);
    });

    test('returns null when required size exceeds maxSize', () {
      final result = callWithBuffer(
        (_, __, outWritten) {
          outWritten.value = 32;
          return -2;
        },
        initialSize: 4,
        maxSize: 8,
      );

      expect(result, isNull);
    });

    test('returns empty list when callback succeeds with zero bytes', () {
      final result = callWithBuffer(
        (_, __, outWritten) {
          outWritten.value = 0;
          return 0;
        },
        initialSize: 8,
        maxSize: 8,
      );

      expect(result, isEmpty);
    });

    test(
      'default_initialBufferSize_avoids_resize_for_medium_payloads',
      () {
        var calls = 0;
        // Larger than the historical 64 KiB seed, smaller than the new default.
        const n = 128 * 1024;
        final result = callWithBuffer(
          (buf, bufLen, outWritten) {
            calls++;
            if (bufLen < n) {
              outWritten.value = n;
              return -2;
            }
            buf.asTypedList(n).fillRange(0, n, 3);
            outWritten.value = n;
            return 0;
          },
          maxSize: maxBufferSize,
        );

        expect(calls, equals(1));
        expect(result, isNotNull);
        expect(result, hasLength(n));
        expect(result, everyElement(3));
      },
    );

    test('returns copied list for payloads below zero-copy threshold', () {
      const n = zeroCopyResultThresholdBytes - 1;
      final result = callWithBuffer(
        (buf, bufLen, outWritten) {
          expect(bufLen, greaterThanOrEqualTo(n));
          buf.asTypedList(n).fillRange(0, n, 7);
          outWritten.value = n;
          return 0;
        },
        initialSize: zeroCopyResultThresholdBytes,
        maxSize: zeroCopyResultThresholdBytes,
      );

      expect(result, isNotNull);
      expect(result, hasLength(n));
      expect(result, everyElement(7));
    });

    test(
      'keeps scratch pool when initialSize is below FFI default seed',
      () {
        const n = zeroCopyResultThresholdBytes;
        var calls = 0;

        final result = callWithBuffer(
          (buf, bufLen, outWritten) {
            calls++;
            expect(bufLen, greaterThanOrEqualTo(n));
            buf.asTypedList(n).fillRange(0, n, 3);
            outWritten.value = n;
            return 0;
          },
          initialSize: n,
          maxSize: n,
          allowZeroCopy: true,
        );

        expect(calls, 1);
        expect(result, hasLength(n));
        expect(result, everyElement(3));
      },
    );

    test(
      'keeps scratch pool when seed is small even if maxSize is large',
      () {
        const n = 64;
        var calls = 0;

        final result = callWithBuffer(
          (buf, bufLen, outWritten) {
            calls++;
            expect(bufLen, equals(n));
            buf.asTypedList(n).fillRange(0, n, 9);
            outWritten.value = n;
            return 0;
          },
          initialSize: n,
          maxSize: maxBufferSize,
          allowZeroCopy: true,
        );

        expect(calls, 1);
        expect(result, hasLength(n));
        expect(result, everyElement(9));
      },
    );

    test(
      'bypasses scratch pool for default FFI seed (256 KiB)',
      () {
        const n = zeroCopyResultThresholdBytes;
        var calls = 0;

        final result = callWithBuffer(
          (buf, bufLen, outWritten) {
            calls++;
            buf.asTypedList(n).fillRange(0, n, 5);
            outWritten.value = n;
            return 0;
          },
          initialSize: initialBufferSize,
          allowZeroCopy: true,
        );

        expect(calls, 1);
        expect(result, hasLength(n));
        expect(result, everyElement(5));
      },
    );
  });

  group('streamCallWithBuffer', () {
    test('should seed first allocation from initialSize', () {
      final attemptedSizes = <int>[];

      final result = streamCallWithBuffer(
        (buf, bufLen, outWritten, hasMore) {
          attemptedSizes.add(bufLen);
          buf.asTypedList(4).setAll(0, [1, 2, 3, 4]);
          outWritten.value = 4;
          hasMore.value = 0;
          return 0;
        },
        initialSize: 1024,
        maxSize: 4096,
      );

      expect(attemptedSizes, equals([1024]));
      expect(result, isNotNull);
      expect(result!.data, equals([1, 2, 3, 4]));
      expect(result.hasMore, isFalse);
    });

    test('should resize when buffer is too small then succeed', () {
      final attemptedSizes = <int>[];

      final result = streamCallWithBuffer(
        (buf, bufLen, outWritten, hasMore) {
          attemptedSizes.add(bufLen);
          if (bufLen < 16) {
            outWritten.value = 16;
            return -2;
          }
          buf.asTypedList(16).fillRange(0, 16, 9);
          outWritten.value = 16;
          hasMore.value = 1;
          return 0;
        },
        initialSize: 4,
        maxSize: 32,
      );

      expect(attemptedSizes, equals([4, 16]));
      expect(result, isNotNull);
      expect(result!.data, hasLength(16));
      expect(result.hasMore, isTrue);
    });

    test('should return null on hard failure', () {
      final result = streamCallWithBuffer(
        (_, __, ___, ____) => 1,
        initialSize: 8,
        maxSize: 8,
      );
      expect(result, isNull);
    });
  });
}
