import 'dart:convert';
import 'dart:typed_data';

import 'package:odbc_fast/domain/entities/query_result.dart';
import 'package:odbc_fast/domain/entities/typed_columnar_result.dart';
import 'package:odbc_fast/domain/helpers/typed_columnar_converter.dart';
import 'package:odbc_fast/infrastructure/native/protocol/binary_protocol.dart';
import 'package:odbc_fast/infrastructure/native/protocol/binary_protocol_cell_decode.dart';
import 'package:odbc_fast/infrastructure/native/protocol/binary_protocol_columnar.dart';
import 'package:odbc_fast/infrastructure/native/protocol/binary_protocol_row_major.dart';
import 'package:odbc_fast/infrastructure/native/protocol/lazy_string.dart';
import 'package:odbc_fast/infrastructure/native/protocol/odbc_type.dart';
import 'package:odbc_fast/infrastructure/native/protocol/param_value.dart';
import 'package:test/test.dart';

void main() {
  group('BinaryProtocolParser', () {
    test('should_restore_signed_values_when_integer_cells_are_padded', () {
      final frame = _createTestBuffer(
        columns: const [
          (name: 'a', type: 2),
          (name: 'b', type: 3),
          (name: 'c', type: 1),
        ],
        rows: [
          [
            [...(-2147483648).toBytes(4), 0],
            [...(-4294967297).toBytes(8), 0, 0],
            'next',
          ]
        ],
      );
      expect(
        BinaryProtocolParser.parse(frame).rows.single,
        [-2147483648, -4294967297, 'next'],
      );
    });

    test('should_decode_integer_views_when_bytes_start_unaligned', () {
      for (final (type, width, value) in [
        (OdbcType.integer, 4, -2147483648),
        (OdbcType.bigInt, 8, -4294967297),
        (OdbcType.bigInt, 8, 9223372036854775807),
      ]) {
        final storage = Uint8List.fromList([255, ...value.toBytes(width)]);
        final bytes = Uint8List.sublistView(storage, 1);
        expect(decodeProtocolCell(bytes, type.discriminant), value);
        expect(decodeProtocolCell(utf8.encode('42'), type.discriminant), '42');
      }
    });

    test('should_decode_signed_ascii_when_text_is_representable', () {
      final input = [
        '  +12 ',
        '-7',
        '0',
        '00000000000000000000001',
        '9223372036854775807',
        '-9223372036854775808',
        ' ',
        '+',
        '-',
        '1a',
        'é',
        '',
      ];
      final frame = _createTestBuffer(
        columns: const [(name: 'n', type: 12)],
        rows: [
          for (final text in input) [utf8.encode(text)],
        ],
      );
      expect(BinaryProtocolParser.parse(frame).rows.map((row) => row.single), [
        12,
        -7,
        0,
        1,
        9223372036854775807,
        -9223372036854775808,
        ' ',
        '+',
        '-',
        '1a',
        'é',
        '',
      ]);
    });

    test('should_preserve_non_numeric_values_when_legacy_text_is_unknown', () {
      final frame = _createTestBuffer(
        columns: const [(name: 'bool', type: 13), (name: 'float', type: 14)],
        rows: [
          ['maybe', utf8.encode('não')],
        ],
      );
      expect(BinaryProtocolParser.parse(frame).rows.single, ['maybe', 'não']);
    });

    test('should_reject_invalid_headers_when_decoding_typed_or_embedded_rows',
        () {
      final frame = _createTestBuffer(columns: [], rows: []);
      for (final offset in [0, 4]) {
        final invalid = Uint8List.fromList(frame)..[offset] = 99;
        expect(
          () => BinaryProtocolParser.parseColumnarToTyped(invalid),
          throwsFormatException,
        );
        expect(() => parseRowMajorV1(invalid), throwsFormatException);
        if (offset == 4) {
          expect(
            () => BinaryProtocolParser.messageLengthFromHeader(invalid),
            throwsFormatException,
          );
        }
      }
      ByteData.sublistView(frame)
        ..setUint16(6, 5, Endian.little)
        ..setUint32(8, 5, Endian.little);
      expect(() => BinaryProtocolParser.parse(frame), throwsFormatException);
    });

    test('should_preserve_outputs_and_cursors_when_typed_query_receives_v1',
        () {
      final main = _createTestBuffer(
        columns: const [
          (name: 'n', type: 2),
        ],
        rows: [
          [17],
        ],
      );
      final cursor = _createTestBuffer(
        columns: const [
          (name: 'k', type: 1),
        ],
        rows: [
          ['result'],
        ],
      );
      final message = Uint8List.fromList([
        ...main,
        ...BinaryProtocolParser.outputFooterMagic.toBytes(4),
        ...1.toBytes(4),
        ...serializeParams([const ParamValueInt32(21)]),
        ...BinaryProtocolParser.refCursorFooterMagic.toBytes(4),
        ...1.toBytes(4),
        ...cursor.length.toBytes(4),
        ...cursor,
      ]);
      final result = BinaryProtocolParser.parseColumnarWithOutputs(message);
      expect(fromTypedColumnar(result.columnarResult).rows.single, [17]);
      expect((result.outputParamValues.single as ParamValueInt32).value, 21);
      expect(result.refCursorRowBuffers.single.rows.single, ['result']);
      for (final magic in [
        BinaryProtocolParser.outputFooterMagic,
        BinaryProtocolParser.refCursorFooterMagic,
      ]) {
        final short = Uint8List.fromList([...main, ...magic.toBytes(4), 1]);
        expect(
          () => BinaryProtocolParser.parseColumnarWithOutputs(short),
          throwsFormatException,
        );
      }
    });

    test('should_preserve_precision_and_nulls_when_typed_columns_are_mixed',
        () {
      final bytes = ByteData(8)..setFloat64(0, -0.125, Endian.little);
      final frame = _createColumnarV2Buffer(
        columns: const [
          (name: 'amount', type: 4),
          (name: 'id', type: 17),
          (name: 'ratio', type: 15),
          (name: 'n', type: 12),
        ],
        rows: [
          ['9007199254740993.00', 'abc', bytes.buffer.asUint8List(), '42'],
          [null, null, null, null],
        ],
      );
      final typed = BinaryProtocolParser.parseColumnarToTyped(frame);
      expect(typed.columns.first.kind, TypedColumnKind.decimal);
      expect(fromTypedColumnar(typed).rows, [
        ['9007199254740993.00', 'abc', -0.125, '42'],
        [null, null, null, null],
      ]);
    });

    for (final (type, width) in [(2, 4), (3, 8)]) {
      test('should_reject_truncated_padding_when_last_integer_is_${width}B',
          () {
        final frame = _createTestBuffer(
          columns: [(name: 'i', type: type)],
          rows: [
            [(-42).toBytes(width)],
          ],
        );
        final length = frame.length - width - 4;
        ByteData.sublistView(frame).setUint32(length, width + 1, Endian.little);
        expect(() => BinaryProtocolParser.parse(frame), throwsFormatException);
      });
    }

    test('should_preserve_text_when_smallint_exceeds_signed_64_bits', () {
      final rows = [
        ['9223372036854775808'],
        ['-9223372036854775809'],
        ['18446744073709551617'],
      ];
      final frame = _createTestBuffer(
        columns: const [(name: 'n', type: 12)],
        rows: rows,
      );
      expect(BinaryProtocolParser.parse(frame).rows, rows);
    });

    test('should_report_format_error_when_embedded_cursor_is_truncated', () {
      final outer = _createTestBuffer(columns: [], rows: []);
      final inner = _createTestBuffer(
        columns: const [(name: 'id', type: 2)],
        rows: [
          [1],
        ],
      );
      for (var n = 0; n < inner.length; n++) {
        final frame = Uint8List.fromList([
          ...outer,
          ...BinaryProtocolParser.refCursorFooterMagic.toBytes(4),
          ...1.toBytes(4),
          ...n.toBytes(4),
          ...inner.take(n),
        ]);
        expect(
          () => BinaryProtocolParser.parseWithOutputs(frame),
          throwsFormatException,
          reason: 'prefix $n',
        );
      }
    });

    test('should_preserve_labels_when_columns_repeat_or_change_in_a_view', () {
      final labels = [
        '',
        'a',
        'abcdefg',
        'abcdefgh',
        'abcdefghi',
        'ação',
        '東京🌳',
        'x' * 128,
        'y' * 129,
        'a' * 128,
        'b' * 129,
      ];
      final rows = <List<String?>>[
        for (final label in labels) ...[
          [label, 'other$label'],
          [null, null],
          [label, 'other$label'],
          ['z$label', 'other$label'],
        ],
      ];
      for (final encode in [_createTestBuffer, _createColumnarV2Buffer]) {
        final frame = encode(
          columns: const [(name: 'a', type: 1), (name: 'b', type: 8)],
          rows: [
            for (final row in rows)
              [
                for (final v in row)
                  if (v == null) null else utf8.encode(v),
              ],
          ],
        );
        final outer = Uint8List(frame.length + 12)..setAll(5, frame);
        final view = Uint8List.sublistView(outer, 5, frame.length + 5);
        expect(BinaryProtocolParser.parse(view).rows, rows);
        expect(
          BinaryProtocolParser.parse(view, lazyStrings: true).rows[4][0],
          isA<LazyString>(),
        );
      }
    });

    test('should_preserve_malformed_utf8_and_reject_truncated_labels', () {
      final frame = _createTestBuffer(
        columns: const [(name: 'a', type: 1)],
        rows: [
          for (var i = 0; i < 2; i++)
            [
              <int>[0xff, 0x41],
            ],
        ],
      );
      expect(BinaryProtocolParser.parse(frame).rows, [
        ['�A'],
        ['�A'],
      ]);
      ByteData.sublistView(frame)
          .setUint32(frame.length - 6, 99, Endian.little);
      expect(() => BinaryProtocolParser.parse(frame), throwsFormatException);
    });

    test(
        'should_preserve_empty_binary_null_and_embedded_zeros_in_typed_columns',
        () {
      final frame = _createColumnarV2Buffer(
        columns: const [(name: 'blob', type: 7), (name: 'text', type: 1)],
        rows: [
          [
            [0, 255, 0],
            utf8.encode('ação'),
          ],
          [<int>[], ''],
          [null, null],
        ],
      );
      final result = parseColumnarV2ToTyped(frame);
      expect(result.columns.first, isA<TypedColumnObject<Uint8List>>());
      expect(fromTypedColumnar(result).rows, [
        [
          Uint8List.fromList([0, 255, 0]),
          'ação',
        ],
        [Uint8List(0), ''],
        [null, null],
      ]);
    });
    test('should_reject_truncated_or_trailing_variable_length_cells', () {
      for (final type in [1, 7]) {
        final frame = _createColumnarV2Buffer(
          columns: [(name: 'v', type: type)],
          rows: const [
            ['xyz'],
          ],
        );
        // Keep the envelope intact and vary only the byte count of the cell.
        for (final length in [2, 4]) {
          ByteData.sublistView(frame)
              .setUint32(frame.length - 7, length, Endian.little);
          expect(() => parseColumnarV2ToTyped(frame), throwsFormatException);
        }
        final truncated = _createColumnarV2Buffer(
          columns: [(name: 'v', type: type)],
          rows: const [
            [null],
          ],
        )..last = 0;
        expect(() => parseColumnarV2ToTyped(truncated), throwsFormatException);
      }
    });
    test('should_reject_corrupt_headers_before_allocating_columns', () {
      final empty = _createColumnarV2Buffer(columns: const [], rows: const []);
      expect(parseColumnarV2ToTyped(empty).rowCount, 0);
      expect(parseColumnarV2ToRowBuffer(empty).rows, isEmpty);
      for (final offset in [0, 4, 8, 10, 15]) {
        final bad = Uint8List.fromList(empty)..[offset] = 255;
        expect(() => parseColumnarV2ToTyped(bad), throwsFormatException);
        // The public parser validates the header before the row adapter.
        expect(() => BinaryProtocolParser.parse(bad), throwsFormatException);
      }
    });
    test('should_distinguish_tagged_floats_from_legacy_text', () {
      final values = [
        -0.0,
        1.23456789012345,
        double.infinity,
        double.nan,
        ByteData.sublistView(Uint8List.fromList('12345678'.codeUnits))
            .getFloat64(0, Endian.little),
      ];
      final cells = [
        for (final v in values)
          [
            Uint8List(9)
              ..[0] = 255
              ..buffer.asByteData().setFloat64(1, v, Endian.little),
          ],
        ['Infinity'],
        ['12345678'],
        [null],
      ];
      const columns = [(name: 'v', type: 15)];
      final row = BinaryProtocolParser.parse(
        _createTestBuffer(columns: columns, rows: cells),
      ).rows;
      final col = BinaryProtocolParser.parseColumnarToTyped(
        _createColumnarV2Buffer(columns: columns, rows: cells),
      );
      for (final decoded in [row, fromTypedColumnar(col).rows]) {
        expect((decoded[0][0] as double).isNegative, isTrue);
        expect(decoded[1][0], values[1]);
        expect(decoded[2][0], double.infinity);
        expect(decoded[3][0], isNaN);
        expect(decoded[4][0], values[4]);
        expect(decoded[5][0], double.infinity);
        expect(decoded[6][0], 12345678.0);
        expect(decoded[7][0], isNull);
      }
    });

    test('should_preserve_mixed_numeric_cells_when_decoding_views', () {
      const texts = [
        '-0.0',
        '0.00000000000001',
        '999999999999999',
        '12345678',
        '1.0000000000000002',
        '-2.75e+2',
        ' +1.5 ',
        'Infinity',
        '-.5',
        '5.',
      ];
      final frame = _createColumnarV2Buffer(
        columns: [(name: 'f', type: 15), (name: 'b', type: 13)],
        rows: [
          [null, null],
          [
            Uint8List(9)
              ..[0] = 255
              ..buffer.asByteData().setFloat64(1, -1.5, Endian.little),
            Uint8List.fromList([1]),
          ],
          for (final (i, value) in texts.indexed)
            [
              value,
              ['0', '1', 'FaLSE', 'true', '  false '][i % 5],
            ],
          [null, Uint8List(1)],
        ],
      );
      final offset = Uint8List.fromList([42, ...frame]);
      for (final lazy in [false, true]) {
        final result = BinaryProtocolParser.parseColumnarToTyped(
          Uint8List.sublistView(offset, 1),
          lazyStrings: lazy,
        );
        final rows = fromTypedColumnar(result).rows;
        expect(rows.first, [null, null]);
        expect(rows[1], [-1.5, true]);
        expect((rows[2].first as double).isNegative, isTrue);
        for (final (i, value) in texts.indexed) {
          expect(rows[i + 2], [double.parse(value), i % 5 == 1 || i % 5 == 3]);
        }
        expect(rows.last, [null, false]);
      }
    });

    test('should_reject_bad_lengths_and_invalid_numeric_text_after_valid_cells',
        () {
      for (final type in [13, 15]) {
        final data = _createColumnarV2Buffer(
          columns: [
            (name: 'x', type: type),
          ],
          rows: [
            ['1'],
            ['?'],
          ],
        );
        expect(
          () => BinaryProtocolParser.parseColumnarToTyped(data),
          throwsFormatException,
        );
        data[data.length - 5] = 9;
        expect(
          () => BinaryProtocolParser.parseColumnarToTyped(data),
          throwsFormatException,
        );
      }
    });

    test('should_match_local_and_offset_times_when_fractions_wrap_or_change',
        () {
      const stamps = [
        '1969-12-31 23:59:59.999999',
        null,
        '1969-12-31 23:59:59.000000',
        '1970-01-01 00:00:00.000001',
        '2070-01-01 00:00:00.000001',
        '2070-01-02 00:00:00.000001',
        '2070-01-02 00:01:00.000001',
        '2070-01-02 00:01:01.000001',
        '2070-01-02 00:01:01.000001',
        '2024-03-10 02:30:00.123456',
        '2024-03-10 02:30:00.654321',
        '2024-11-03 01:30:00.100000',
        '2024-11-03 01:30:00.950000',
        '2024-11-03 01:30:00.950000Z',
        '2024-11-03 01:30:00.123456+03:00',
        '2024-11-03 01:30:00.003',
      ];
      const columns = [(name: 'time', type: 6)];
      final cells = [
        for (final s in stamps) [s],
      ];
      final v1 = BinaryProtocolParser.parse(
        _createTestBuffer(columns: columns, rows: cells),
      );
      final v2 = BinaryProtocolParser.parseColumnarToTyped(
        _createColumnarV2Buffer(columns: columns, rows: cells),
      );
      for (final rows in [v1.rows, fromTypedColumnar(v2).rows]) {
        for (final (i, s) in stamps.indexed) {
          expect(rows[i].single, s == null ? null : DateTime.parse(s));
        }
      }
      const invalid = '1970-01-01 00:00:00.00000x';
      final bad = [
        ['1970-01-01 00:00:00.000001'],
        [invalid],
      ];
      expect(
        BinaryProtocolParser.parse(
          _createTestBuffer(columns: columns, rows: bad),
        ).rows.last.single,
        invalid,
      );
      expect(
        () => BinaryProtocolParser.parseColumnarToTyped(
          _createColumnarV2Buffer(columns: columns, rows: bad),
        ),
        throwsFormatException,
      );
    });

    test('should_match_local_clock_when_dense_timestamps_span_transitions', () {
      const columns = [(name: 'ts', type: 6)];
      final input = <String?>[
        for (final hour in [
          '0001-01-01 01',
          '1969-12-31 23',
          '2011-12-30 14',
          '2018-11-04 00',
          '2024-03-10 02',
          '2024-04-07 01',
          '2024-10-06 02',
          '2024-11-03 01',
          '2024-11-03 02',
          '9999-12-31 23',
        ]) ...[
          for (var m = 0; m < 60; ++m) ...[
            if (m % 7 == 0) null,
            '$hour:${m.toString().padLeft(2, '0')}:23.654321',
          ],
          '$hour:59:59.999999',
          '$hour:00:00.000000',
        ],
        '2024-11-03T01:30:00.000123Z',
        '2024-11-03T01:30:00+05:30',
      ];
      final rows = [
        for (final cell in input) [cell],
      ];
      final expected = [
        for (final cell in input)
          if (cell == null) null else DateTime.parse(cell),
      ];
      final typed = BinaryProtocolParser.parseColumnarToTyped(
        _createColumnarV2Buffer(columns: columns, rows: rows),
      ).column<TypedColumnObject<DateTime>>('ts');
      final decoded = BinaryProtocolParser.parse(
        _createTestBuffer(columns: columns, rows: rows),
      );
      expect(typed.values, expected);
      expect(decoded.rows.map((row) => row.single), expected);
    });

    test('should_reject_damaged_digits_after_dense_timestamp_run', () {
      const columns = [(name: 'dt', type: 6)];
      for (final invalid in [
        '2024-01-01 12:4x:01.123456',
        '2024-01-01 12:43:0x.123456',
        '2024-01-01 12:43:01.12345x',
      ]) {
        final rows = [
          for (var i = 10; i < 50; i++) ['2024-01-01 12:$i:01.123456'],
          [invalid],
        ];
        expect(
          () => BinaryProtocolParser.parseColumnarToTyped(
            _createColumnarV2Buffer(columns: columns, rows: rows),
          ),
          throwsFormatException,
        );
        expect(
          BinaryProtocolParser.parse(
            _createTestBuffer(columns: columns, rows: rows),
          ).rows.last.single,
          invalid,
        );
      }
    });

    test('should_compare_complete_labels_across_lengths_nulls_and_utf8', () {
      final cells = <List<int>?>[
        [],
        [],
        null,
        utf8.encode('Ação 🙂'),
        utf8.encode('Ação 🙂'),
        [0xef, 0xbb, 0xbf, 65],
        [255, 65],
        [255, 65],
        for (final size in [1, 7, 8, 9, 16, 31, 128, 129])
          for (var j = 0; j < size; j++) ...[
            List.filled(size, 65),
            null,
            List.filled(size, 65),
            List.filled(size, 65)..[j] = 66,
          ],
      ];
      for (final type in [1, 8]) {
        final result = BinaryProtocolParser.parseColumnarToTyped(
          _createColumnarV2Buffer(
            columns: [(name: 'label', type: type)],
            rows: [
              for (final cell in cells) [cell],
            ],
          ),
        );
        expect(
          result.column<TypedColumnObject<String>>('label').values,
          [
            for (final cell in cells)
              if (cell == null)
                null
              else
                utf8.decode(cell, allowMalformed: true),
          ],
        );
      }
    });

    test('should_distinguish_exact_bit_words_from_prefixes_and_near_matches',
        () {
      const columns = [(name: 'flag', type: 13)];
      final result = BinaryProtocolParser.parseColumnarToTyped(
        _createColumnarV2Buffer(
          columns: columns,
          rows: const [
            ['true'],
            ['false'],
            ['TRUE'],
            [' False '],
            ['1'],
            ['0'],
            [null],
            [
              [1],
            ],
            [
              [0],
            ],
          ],
        ),
      );
      expect(
        result.column<TypedColumnObject<bool>>('flag').values,
        [true, false, true, false, true, false, null, true, false],
      );
      for (final bad in ['truex', 'tRuee', 'falsx', 'ftrue', 'trux']) {
        expect(
          () => BinaryProtocolParser.parseColumnarToTyped(
            _createColumnarV2Buffer(
              columns: columns,
              rows: [
                [bad],
              ],
            ),
          ),
          throwsFormatException,
        );
      }
    });

    test('should_keep_repeated_timestamps_local_to_each_column_and_frame', () {
      const a = '2024-02-29 12:00:00.123456';
      const b = '2024-02-29T12:00:00.123456Z';
      final rows = BinaryProtocolParser.parse(
        _createTestBuffer(
          columns: [(name: 'a', type: 6), (name: 'b', type: 6)],
          rows: [
            [a, b],
            [null, b],
            [a, 'bad'],
            [b, a],
            [b, a],
          ],
        ),
      ).rows;
      expect(rows[1][0], isNull);
      expect(rows[2][1], 'bad');
      expect(rows[2][0], DateTime.parse(a));
      expect(rows[4], [DateTime.parse(b), DateTime.parse(a)]);
      expect((rows[4][0] as DateTime).isUtc, isTrue);
      expect((rows[4][1] as DateTime).isUtc, isFalse);
    });
    test('should validate magic number', () {
      final invalidBuffer = Uint8List(16);
      expect(
        () => BinaryProtocolParser.parse(invalidBuffer),
        throwsFormatException,
      );
    });

    test('should parse simple buffer with one column and one row', () {
      final buffer = _createTestBuffer(
        columns: [
          (name: 'id', type: 2),
        ],
        rows: [
          [1],
        ],
      );

      final result = BinaryProtocolParser.parse(buffer);

      expect(result.columnCount, equals(1));
      expect(result.rowCount, equals(1));
      expect(result.columns[0].name, equals('id'));
      expect(result.columns[0].odbcType, equals(2));
      expect(result.rows[0][0], equals(1));
    });

    test('should parse row-major data from non-zero Uint8List view offset', () {
      final buffer = _createTestBuffer(
        columns: [
          (name: 'id', type: 2),
          (name: 'name', type: 1),
        ],
        rows: [
          [42, 'Alice'],
        ],
      );
      final padded = Uint8List.fromList([0xAA, 0xBB, ...buffer, 0xCC]);
      final view = Uint8List.sublistView(padded, 2, padded.length - 1);

      final result = BinaryProtocolParser.parse(view);

      expect(result.columnNames, equals(['id', 'name']));
      expect(result.rows.single, equals([42, 'Alice']));
    });

    test('should handle null values', () {
      final buffer = _createTestBuffer(
        columns: [
          (name: 'value', type: 1),
        ],
        rows: [
          [null],
        ],
      );

      final result = BinaryProtocolParser.parse(buffer);

      expect(result.rows[0][0], isNull);
    });

    test('v1 with OUT1 footer recovers output ParamValues', () {
      var buffer = _createTestBuffer(
        columns: const [
          (name: 'a', type: 2),
        ],
        rows: const [
          [1],
        ],
      );
      final out = <int>[
        // Same as [BinaryProtocolParser.outputFooterMagic] / `b"OUT1"` (LE u32)
        ...0x3154554F.toBytes(4),
        ...1.toBytes(4),
        ...const ParamValueInt32(99).serialize(),
      ];
      buffer = Uint8List.fromList([...buffer, ...out]);

      final msg = BinaryProtocolParser.parseWithOutputs(buffer);
      expect(msg.outputParamValues.length, 1);
      expect(msg.outputParamValues[0], isA<ParamValueInt32>());
      expect(
        (msg.outputParamValues[0] as ParamValueInt32).value,
        99,
      );
      expect(msg.rowBuffer.rowCount, 1);
    });

    test('RC1 trailer parses one embedded v1 result', () {
      final main = _createTestBuffer(
        columns: const [
          (name: 'm', type: 2),
        ],
        rows: const [
          [0],
        ],
      );
      final inner = _createTestBuffer(
        columns: const [
          (name: 'c', type: 2),
        ],
        rows: const [
          [7],
        ],
      );
      final b = <int>[
        ...main,
        ...0x00314352.toBytes(4),
        ...1.toBytes(4),
        ...inner.length.toBytes(4),
        ...inner,
      ];
      final p = BinaryProtocolParser.parseWithOutputs(Uint8List.fromList(b));
      expect(p.refCursorRowBuffers.length, 1);
      expect(p.refCursorRowBuffers[0].rowCount, 1);
      expect(p.refCursorRowBuffers[0].rows[0][0], 7);
    });

    test('columnar v2 single column int round-trips', () {
      final b = <int>[];
      void u16(int v) {
        b.addAll(v.toBytes(2));
      }

      void u32(int v) {
        b.addAll(v.toBytes(4));
      }

      u32(0x4F444243);
      u16(2);
      u16(0);
      u16(1);
      u32(1);
      b.add(0);
      u32(0);
      final payloadAt = b.length;
      u16(2);
      u16(1);
      b
        ..add('n'.codeUnitAt(0))
        ..add(0);
      u32(5);
      b
        ..add(0)
        ..addAll(42.toBytes(4));
      final pay = b.length - payloadAt;
      b[15] = pay & 0xff;
      b[16] = (pay >> 8) & 0xff;
      b[17] = (pay >> 16) & 0xff;
      b[18] = (pay >> 24) & 0xff;
      final data = Uint8List.fromList(b);
      final p = BinaryProtocolParser.parseWithOutputs(data);
      expect(p.rowBuffer.rowCount, 1);
      expect(p.rowBuffer.columnCount, 1);
      expect(p.rowBuffer.rows[0][0], 42);
    });

    test('columnar v2 multiple columns fill row-major output directly', () {
      final data = _createColumnarV2Buffer(
        columns: const [
          (name: 'id', type: 2),
          (name: 'name', type: 1),
          (name: 'count', type: 3),
        ],
        rows: [
          [1, 'Alice', 10000000000],
          [2, null, 20000000000],
          [3, 'Carol', null],
        ],
      );

      final parsed = BinaryProtocolParser.parse(data);

      expect(parsed.columnCount, equals(3));
      expect(parsed.rowCount, equals(3));
      expect(parsed.rows, [
        [1, 'Alice', 10000000000],
        [2, null, 20000000000],
        [3, 'Carol', null],
      ]);
    });

    test('parseColumnarToTyped matches toTypedColumnar for columnar v2', () {
      final data = _createColumnarV2Buffer(
        columns: const [
          (name: 'id', type: 2),
          (name: 'name', type: 1),
          (name: 'count', type: 3),
        ],
        rows: [
          [1, 'Alice', 10000000000],
          [2, null, 20000000000],
          [3, 'Carol', null],
        ],
      );

      final typed = BinaryProtocolParser.parseColumnarToTyped(data);
      final rowMajor = BinaryProtocolParser.parse(data);
      final viaRows = toTypedColumnar(
        QueryResult(
          columns: rowMajor.columnNames,
          rows: rowMajor.rows,
          rowCount: rowMajor.rowCount,
        ),
      );

      expect(typed.rowCount, equals(viaRows.rowCount));
      expect(typed.columnCount, equals(viaRows.columnCount));
      expect(
        typed.column<TypedColumnInt32>('id').values,
        orderedEquals(viaRows.column<TypedColumnInt32>('id').values),
      );
      expect(
        typed.column<TypedColumnObject<String>>('name').values,
        orderedEquals(viaRows.column<TypedColumnObject<String>>('name').values),
      );
      expect(
        typed.column<TypedColumnInt64>('count').values,
        orderedEquals(viaRows.column<TypedColumnInt64>('count').values),
      );
    });

    test('parseColumnarToTyped builds TypedColumnFloat64 for float wire', () {
      final data = _createColumnarV2Buffer(
        columns: const [
          (name: 'score', type: 15),
          (name: 'ratio', type: 14),
        ],
        rows: [
          ['1.5', '2.25'],
          [null, 'Infinity'],
        ],
      );

      final typed = BinaryProtocolParser.parseColumnarToTyped(data);
      final score = typed.column<TypedColumnFloat64>('score');
      expect(score.values[0], 1.5);
      expect(score.isNullAt(1), isTrue);
      final ratio = typed.column<TypedColumnFloat64>('ratio');
      expect(ratio.values[0], 2.25);
      expect(ratio.values[1], double.infinity);
    });

    test('parseColumnarToTyped coerces bool text cells', () {
      final data = _createColumnarV2Buffer(
        columns: const [
          (name: 'flag', type: 13),
        ],
        rows: [
          ['1'],
          ['false'],
          [null],
        ],
      );

      final typed = BinaryProtocolParser.parseColumnarToTyped(data);
      final flag = typed.column<TypedColumnObject<bool>>('flag');
      expect(flag.values[0], isTrue);
      expect(flag.values[1], isFalse);
      expect(flag.values[2], isNull);
    });

    test('columnar v2 binary cells decode as Uint8List', () {
      final data = _createColumnarV2Buffer(
        columns: const [
          (name: 'payload', type: 7),
        ],
        rows: [
          [
            [0x01, 0x02, 0x03],
          ],
          [null],
        ],
      );

      final parsed = BinaryProtocolParser.parse(data);

      expect(parsed.rows[0][0], isA<Uint8List>());
      expect(parsed.rows[0][0], equals([0x01, 0x02, 0x03]));
      expect(parsed.rows[1][0], isNull);
    });

    test('parseColumnarToTyped coerces UTF-8 timestamp cells to DateTime', () {
      final data = _createColumnarV2Buffer(
        columns: const [
          (name: 'created_at', type: 6),
          (name: 'day', type: 5),
        ],
        rows: [
          ['2024-06-15 14:30:00.123', '2024-06-15'],
          [null, '2020-01-01'],
        ],
      );

      final typed = BinaryProtocolParser.parseColumnarToTyped(data);
      final ts = typed.column<TypedColumnObject<DateTime>>('created_at');
      expect(ts.values[0], DateTime.parse('2024-06-15T14:30:00.123'));
      expect(ts.values[1], isNull);
      final day = typed.column<TypedColumnObject<DateTime>>('day');
      expect(day.values[0], DateTime.parse('2024-06-15'));
      expect(day.values[1], DateTime.parse('2020-01-01'));
    });

    test('should_preserve_precision_zone_and_nulls_in_repeated_timestamps', () {
      const local = '2024-11-03 01:30:00.000123';
      const utc = '2024-11-03T01:30:00.000123Z';
      const inputs = [
        local,
        null,
        local,
        utc,
        utc,
        '2024-11-03T01:30:00.000124Z',
        local,
      ];
      final data = _createColumnarV2Buffer(
        columns: const [(name: 'ts', type: 6)],
        rows: [
          for (final input in inputs) [input],
        ],
      );
      final values = BinaryProtocolParser.parseColumnarToTyped(data)
          .column<TypedColumnObject<DateTime>>('ts')
          .values;
      expect(values, [
        for (final input in inputs)
          if (input == null) null else DateTime.parse(input),
      ]);
      expect(values[2]!.isUtc, isFalse);
      expect(values[4]!.isUtc, isTrue);
      expect(identical(values[0], values[2]), isFalse);
    });

    test('should_reject_invalid_timestamp_after_repeated_valid_values', () {
      const valid = '2024-05-06 12:13:14.123456';
      final data = _createColumnarV2Buffer(
        columns: const [(name: 'ts', type: 6)],
        rows: const [
          [valid],
          [valid],
          ['2024-05-06 12:13:14.12345x'],
        ],
      );
      expect(
        () => BinaryProtocolParser.parseColumnarToTyped(data),
        throwsFormatException,
      );
    });

    test('parseColumnarToTyped skips row-major intermediate for int column',
        () {
      final data = _createColumnarV2Buffer(
        columns: const [
          (name: 'id', type: 2),
          (name: 'name', type: 1),
        ],
        rows: [
          [1, 'Alice'],
          [2, null],
        ],
      );

      final typed = BinaryProtocolParser.parseColumnarToTyped(data);

      expect(typed.rowCount, 2);
      expect(typed.columnCount, 2);
      final idCol = typed.column<TypedColumnInt32>('id');
      expect(idCol.values, Int32List.fromList([1, 2]));
      expect(idCol.isNullAt(1), isFalse);
      final nameCol = typed.column<TypedColumnObject<String>>('name');
      expect(nameCol.values[0], 'Alice');
      expect(nameCol.values[1], isNull);
    });

    test('should_preserve_utf8_and_nulls_when_text_decoding_is_lazy', () {
      const text = 'ação 東京 🙂';
      for (final type in [1, 8]) {
        final frame = _createColumnarV2Buffer(
          columns: [(name: 'label', type: type)],
          rows: [
            [utf8.encode(text)],
            [null],
            [
              Uint8List.fromList([0xff]),
            ],
          ],
        );
        for (final lazy in [true, false]) {
          final result = BinaryProtocolParser.parseColumnarToTyped(
            frame,
            lazyStrings: lazy,
          );
          final values =
              result.column<TypedColumnObject<Object>>('label').values;
          expect(values.first, lazy ? isA<LazyString>() : isA<String>());
          expect(values.first.toString(), text);
          expect(values[1], isNull);
          expect(values.last.toString(), '\uFFFD');
        }
      }
    });

    test('parseColumnarToTyped preserves LazyString when lazyStrings is true',
        () {
      final data = _createColumnarV2Buffer(
        columns: const [
          (name: 'name', type: 1),
        ],
        rows: [
          ['Bob'],
        ],
      );

      final typed = BinaryProtocolParser.parseColumnarToTyped(
        data,
        lazyStrings: true,
      );

      final nameCell =
          typed.column<TypedColumnObject<Object>>('name').values.single!;
      expect(nameCell, isA<LazyString>());
      final lazy = nameCell as LazyString;
      expect(lazy.isDecoded, isFalse);
      expect(lazy.value, 'Bob');
    });

    test('should parse multiple columns and rows', () {
      final buffer = _createTestBuffer(
        columns: [
          (name: 'id', type: 2),
          (name: 'name', type: 1),
        ],
        rows: [
          [1, 'Alice'],
          [2, 'Bob'],
        ],
      );

      final result = BinaryProtocolParser.parse(buffer);

      expect(result.columnCount, equals(2));
      expect(result.rowCount, equals(2));
      expect(result.rows[0][0], equals(1));
      expect(result.rows[0][1], equals('Alice'));
      expect(result.rows[1][0], equals(2));
      expect(result.rows[1][1], equals('Bob'));
    });
  });

  /// Regression coverage for issue #1 — Chinese (and CJK in general)
  /// character handling. The Rust engine reads text columns as
  /// `SQL_C_WCHAR` and emits UTF-8 bytes, so the Dart decoder must round-
  /// trip valid UTF-8 verbatim and **must not** silently re-interpret
  /// invalid bytes as Latin-1 (the historical bug).
  ///
  /// See `_decodeText` in `binary_protocol.dart` for the contract.
  group('BinaryProtocolParser CJK / encoding regression (#1)', () {
    test('round-trips valid UTF-8 Chinese characters (NVARCHAR path)', () {
      // "管理员" — the exact sequence cited in issue #1.
      const original = '管理员';
      final utf8Bytes = utf8.encode(original);
      // Sanity-check the corpus matches what SQL Server would deliver
      // through SQL_C_WCHAR transcoding (UTF-8 of "管理员").
      expect(
        utf8Bytes,
        equals([0xE7, 0xAE, 0xA1, 0xE7, 0x90, 0x86, 0xE5, 0x91, 0x98]),
      );

      final buffer = _createTestBuffer(
        columns: [(name: 'employee_name', type: 8)],
        rows: [
          [utf8Bytes],
        ],
      );

      final result = BinaryProtocolParser.parse(buffer);
      expect(result.rows[0][0], equals(original));
    });

    test('round-trips mixed CJK + ASCII JSON payloads', () {
      const original = '{"name":"管理员","role":"admin","emoji":"🚀"}';
      final buffer = _createTestBuffer(
        columns: [(name: 'payload', type: 16)],
        rows: [
          [utf8.encode(original)],
        ],
      );

      final result = BinaryProtocolParser.parse(buffer);
      expect(result.rows[0][0], equals(original));
      expect(
        jsonDecode(result.rows[0][0] as String),
        isA<Map<String, dynamic>>(),
      );
    });

    test(
      'replaces invalid UTF-8 with U+FFFD instead of falling back to Latin-1 '
      '(no more silent "¹ÜÀíÔ±" mojibake)',
      () {
        // Raw GBK bytes for "管理员", which is exactly the byte stream
        // reported in issue #1 when the upstream driver was misconfigured.
        // These bytes are NOT valid UTF-8 and the parser must surface
        // that — never silently cast them to Latin-1.
        final gbkBytes = <int>[0xB9, 0xDC, 0xC0, 0xED, 0xD4, 0xB1];
        final buffer = _createTestBuffer(
          columns: [(name: 'name', type: 8)],
          rows: [
            [gbkBytes],
          ],
        );

        final result = BinaryProtocolParser.parse(buffer);
        final decoded = result.rows[0][0]! as String;

        // The legacy Latin-1 fallback would have produced "¹ÜÀíÔ±".
        // The new contract is: bytes survive as the replacement
        // character so the breakage is loud and observable.
        expect(
          decoded,
          isNot(equals('¹ÜÀíÔ±')),
          reason: 'Latin-1 fallback regressed; '
              'this is exactly the bug from issue #1',
        );
        expect(
          decoded.contains('\uFFFD'),
          isTrue,
          reason: 'invalid UTF-8 must surface as the replacement character',
        );
        // Defensive: no codepoint should match a "plausible" Latin-1
        // glyph in the printable Western range (0xA0..0xFF), otherwise
        // the silent fallback regressed. U+FFFD (0xFFFD) is fine.
        expect(
          decoded.codeUnits
              .where((c) => c != 0xFFFD)
              .any((c) => c >= 0xA0 && c <= 0xFF),
          isFalse,
          reason: 'no Latin-1 mojibake codepoints must leak through',
        );
      },
    );

    test('survives partial UTF-8 truncation mid-codepoint', () {
      // Take "管" (E7 AE A1) and drop the trailing byte. The remaining
      // [E7, AE] is an incomplete UTF-8 sequence — must not throw.
      final partial = <int>[0xE7, 0xAE];
      final buffer = _createTestBuffer(
        columns: [(name: 'name', type: 1)],
        rows: [
          [partial],
        ],
      );

      expect(
        () => BinaryProtocolParser.parse(buffer),
        returnsNormally,
        reason: 'truncated UTF-8 must not crash the decoder',
      );
      final decoded = BinaryProtocolParser.parse(buffer).rows[0][0]! as String;
      expect(decoded, contains('\uFFFD'));
    });
  });

  group('BinaryProtocolParser DoS guard', () {
    test('should_reject_v1_buffer_with_oversized_rowCount', () {
      // Build a tiny v1 buffer header whose declared rowCount is huge.
      final buf = Uint8List(20);
      final bd = ByteData.sublistView(buf)
        ..setUint32(0, BinaryProtocolParser.magic, Endian.little)
        ..setUint16(
          4,
          BinaryProtocolParser.protocolVersionRowMajor,
          Endian.little,
        )
        ..setUint16(6, 1, Endian.little) // columnCount = 1
        ..setUint32(8, 1 << 30, Endian.little) // rowCount = 1G
        ..setUint32(12, 0, Endian.little);
      // Just assign to silence unused warning — bd is used by setters above.
      expect(bd, isNotNull);

      expect(
        () => BinaryProtocolParser.parse(buf),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            anyOf(contains('oversized'), contains('inconsistent')),
          ),
        ),
      );
    });

    test('should_reject_v1_buffer_with_oversized_columnCount', () {
      final buf = Uint8List(20);
      ByteData.sublistView(buf)
        ..setUint32(0, BinaryProtocolParser.magic, Endian.little)
        ..setUint16(
          4,
          BinaryProtocolParser.protocolVersionRowMajor,
          Endian.little,
        )
        ..setUint16(6, 0xFFFF, Endian.little) // columnCount = 65535
        ..setUint32(8, 0, Endian.little)
        ..setUint32(12, 0, Endian.little);

      expect(
        () => BinaryProtocolParser.parse(buf),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('BinaryProtocolParser lazyStrings flag', () {
    test('default is eager — text cells decode to plain String', () {
      final buffer = _createTestBuffer(
        columns: [(name: 'name', type: 1)],
        rows: [
          ['Alice'],
        ],
      );
      final result = BinaryProtocolParser.parse(buffer);
      expect(result.rows[0][0], isA<String>());
      expect(result.rows[0][0], equals('Alice'));
    });

    test('lazyStrings:true wraps text cells but they still equal Strings', () {
      final buffer = _createTestBuffer(
        columns: [(name: 'name', type: 1)],
        rows: [
          ['Bob'],
        ],
      );
      final result = BinaryProtocolParser.parse(buffer, lazyStrings: true);
      // LazyString implements value-equality with String.
      expect(result.rows[0][0] == 'Bob', isTrue);
      expect(result.rows[0][0].toString(), equals('Bob'));
    });

    test('lazyStrings flag is restored after parse, even on exception', () {
      // Two consecutive parses: the second one without lazyStrings must
      // get plain Strings back (no leakage from previous call).
      final buf1 = _createTestBuffer(
        columns: [(name: 'name', type: 1)],
        rows: [
          ['First'],
        ],
      );
      BinaryProtocolParser.parse(buf1, lazyStrings: true);

      final buf2 = _createTestBuffer(
        columns: [(name: 'name', type: 1)],
        rows: [
          ['Second'],
        ],
      );
      final r2 = BinaryProtocolParser.parse(buf2);
      expect(r2.rows[0][0], isA<String>());
    });
  });
}

Uint8List _createColumnarV2Buffer({
  required List<({String name, int type})> columns,
  required List<List<dynamic>> rows,
}) {
  final payload = <int>[];
  for (var c = 0; c < columns.length; c++) {
    final column = columns[c];
    payload
      ..addAll(column.type.toBytes(2))
      ..addAll(column.name.length.toBytes(2))
      ..addAll(column.name.codeUnits)
      ..add(0);

    final raw = <int>[];
    for (final row in rows) {
      final cell = row[c];
      if (cell == null) {
        raw.add(1);
        continue;
      }
      raw.add(0);
      if (column.type == 2) {
        raw.addAll((cell as int).toBytes(4));
      } else if (column.type == 3) {
        raw.addAll((cell as int).toBytes(8));
      } else {
        final bytes = _cellToBytes(cell);
        raw
          ..addAll(bytes.length.toBytes(4))
          ..addAll(bytes);
      }
    }
    payload
      ..addAll(raw.length.toBytes(4))
      ..addAll(raw);
  }

  final buffer = <int>[
    ...BinaryProtocolParser.magic.toBytes(4),
    ...BinaryProtocolParser.protocolVersionColumnarV2.toBytes(2),
    ...0.toBytes(2),
    ...columns.length.toBytes(2),
    ...rows.length.toBytes(4),
    0,
    ...payload.length.toBytes(4),
    ...payload,
  ];

  return Uint8List.fromList(buffer);
}

Uint8List _createTestBuffer({
  required List<({String name, int type})> columns,
  required List<List<dynamic>> rows,
}) {
  final buffer = <int>[];

  const magic = 0x4F444243;
  const version = 1;

  buffer
    ..addAll(magic.toBytes(4))
    ..addAll(version.toBytes(2))
    ..addAll(columns.length.toBytes(2))
    ..addAll(rows.length.toBytes(4));

  var payloadSize = 0;
  for (final col in columns) {
    payloadSize += 2 + 2 + col.name.length;
  }
  for (final row in rows) {
    for (final cell in row) {
      payloadSize += 1;
      if (cell != null) {
        final data = _cellToBytes(cell);
        payloadSize += 4 + data.length;
      }
    }
  }

  buffer.addAll(payloadSize.toBytes(4));

  for (final col in columns) {
    buffer
      ..addAll(col.type.toBytes(2))
      ..addAll(col.name.length.toBytes(2))
      ..addAll(col.name.codeUnits);
  }

  for (final row in rows) {
    for (final cell in row) {
      if (cell == null) {
        buffer.add(1);
      } else {
        buffer.add(0);
        final data = _cellToBytes(cell);
        buffer
          ..addAll(data.length.toBytes(4))
          ..addAll(data);
      }
    }
  }

  return Uint8List.fromList(buffer);
}

List<int> _cellToBytes(dynamic cell) {
  if (cell is int) {
    return cell.toBytes(4);
  } else if (cell is String) {
    return cell.codeUnits;
  } else if (cell is List<int>) {
    return cell;
  }
  return [];
}

extension IntBytes on int {
  List<int> toBytes(int length) {
    final bytes = <int>[];
    for (var i = 0; i < length; i++) {
      bytes.add((this >> (i * 8)) & 0xFF);
    }
    return bytes;
  }
}
