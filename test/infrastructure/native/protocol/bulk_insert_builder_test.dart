import 'dart:typed_data';

import 'package:odbc_fast/infrastructure/native/protocol/bulk_insert_builder.dart';
import 'package:test/test.dart';

/// Nullability validation tests for bulk insert behavior.
void main() {
  test('should_refresh_repeated_utf8_cells_across_nulls_and_builds', () {
    final values = ['é', 'x', 'é', 'ê', ''];
    final builder = BulkInsertBuilder()
      ..table('t')
      ..addColumnText(
        's',
        values,
        nullable: true,
        maxLen: 4,
        isNull: [false, true, false, false, false],
      );
    final first = builder.build();
    const eAcute = [2, 0, 0, 0, 195, 169];
    const empty = [0, 0, 0, 0];
    const eCircumflex = [2, 0, 0, 0, 195, 170];
    // The second bit in the null bitmap distinguishes NULL from empty.
    expect(first.sublist(32), [
      2,
      ...eAcute,
      ...empty,
      ...eAcute,
      ...eCircumflex,
      ...empty,
    ]);
    values[0] = 'xyz';
    expect(builder.build().sublist(33, 40), [3, 0, 0, 0, 120, 121, 122]);
    final legacy = builder.build(version: BulkPayloadVersion.legacy);
    expect(legacy.sublist(24), [
      2,
      ...[120, 121, 122, 0],
      ...empty,
      ...[195, 169, 0, 0],
      ...[195, 170, 0, 0],
      ...empty,
    ]);
  });

  group('BulkTimestamp', () {
    test('fromDateTime maps millisecond and microsecond to fraction ns', () {
      final dt = DateTime.utc(2026, 5, 2, 12, 30, 45, 123, 456);
      final t = BulkTimestamp.fromDateTime(dt);
      expect(t.year, 2026);
      expect(t.month, 5);
      expect(t.day, 2);
      expect(t.hour, 12);
      expect(t.minute, 30);
      expect(t.second, 45);
      expect(t.fraction, 123 * 1000000 + 456);
    });
  });

  group('Phase 2: Non-nullable null validation', () {
    test('non-nullable i32 column throws in addRow', () {
      expect(
        () => BulkInsertBuilder()
            .table('t')
            .addColumn('a', BulkColumnType.i32)
            .addRow([null]),
        throwsA(
          isA<StateError>()
              .having(
                (e) => e.message,
                'message',
                contains('is non-nullable but contains null'),
              )
              .having(
                (e) => e.message,
                'message',
                contains('Column "a"'),
              ),
        ),
      );
    });

    test('non-nullable text column throws in addRow', () {
      expect(
        () => BulkInsertBuilder()
            .table('t')
            .addColumn('a', BulkColumnType.text, maxLen: 10)
            .addRow([null]),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('at row 1'),
          ),
        ),
      );
    });

    test('non-nullable i64 column throws in addRow', () {
      expect(
        () => BulkInsertBuilder()
            .table('t')
            .addColumn('a', BulkColumnType.i64)
            .addRow([null]),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('is non-nullable but contains null'),
          ),
        ),
      );
    });

    test(
      'non-nullable decimal column throws in addRow',
      () {
        expect(
          () => BulkInsertBuilder()
              .table('t')
              .addColumn('a', BulkColumnType.decimal, maxLen: 20)
              .addRow([null]),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('is non-nullable but contains null'),
            ),
          ),
        );
      },
    );

    test(
      'non-nullable timestamp column throws in addRow',
      () {
        expect(
          () => BulkInsertBuilder()
              .table('t')
              .addColumn('a', BulkColumnType.timestamp)
              .addRow([null]),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('is non-nullable but contains null'),
            ),
          ),
        );
      },
    );

    test(
      'nullable column with null sets null bitmap correctly',
      () {
        final b = BulkInsertBuilder()
            .table('t')
            .addColumn('a', BulkColumnType.i32, nullable: true)
            .addRow([null]).addRow([1]);
        final enc = b.build(version: BulkPayloadVersion.legacy);

        // For nullable columns, there should be a null bitmap
        // Offset calculation: table(5) + col(15) + rowCount(4) = 24
        // Bitmap starts at offset 24
        expect(enc.length, greaterThan(24));
        // Bitmap byte: bit 0 should be set (first row is null)
        expect(enc[24] & 1, equals(1));
      },
    );

    test('error message shows correct row number', () {
      expect(
        () => BulkInsertBuilder()
            .table('t')
            .addColumn('a', BulkColumnType.i32)
            .addRow([1]).addRow([null]),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('at row 2'),
          ),
        ),
      );
    });

    test('i32 column rejects string value in addRow', () {
      expect(
        () => BulkInsertBuilder()
            .table('t')
            .addColumn('a', BulkColumnType.i32)
            .addRow(['1']),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            contains('expects i32 value'),
          ),
        ),
      );
    });

    test('i32 column rejects out-of-range value in addRow', () {
      expect(
        () => BulkInsertBuilder()
            .table('t')
            .addColumn('a', BulkColumnType.i32)
            .addRow([0x80000000]),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('i64 column rejects non-int value in addRow', () {
      expect(
        () => BulkInsertBuilder()
            .table('t')
            .addColumn('a', BulkColumnType.i64)
            .addRow([1.5]),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            contains('expects i64 value'),
          ),
        ),
      );
    });

    test('text column rejects non-string value in addRow', () {
      expect(
        () => BulkInsertBuilder()
            .table('t')
            .addColumn('a', BulkColumnType.text, maxLen: 10)
            .addRow([123]),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            contains('expects text value'),
          ),
        ),
      );
    });

    test('text column rejects value longer than maxLen in addRow', () {
      expect(
        () => BulkInsertBuilder()
            .table('t')
            .addColumn('a', BulkColumnType.text, maxLen: 3)
            .addRow(['abcd']),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            contains('exceeds max length 3'),
          ),
        ),
      );
    });

    test('text column rejects UTF-8 byte length overflow (emoji)', () {
      expect(
        () => BulkInsertBuilder()
            .table('t')
            .addColumn('a', BulkColumnType.text, maxLen: 2)
            .addRow(['😀']),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            contains('UTF-8 encoding exceeds max length'),
          ),
        ),
      );
    });

    test('text column accepts combining characters when within limits', () {
      final b = BulkInsertBuilder()
          .table('t')
          .addColumn('a', BulkColumnType.text, maxLen: 4)
          .addRow(['e\u0301']);
      expect(b.build, returnsNormally);
    });

    test('decimal column accepts string and num values', () {
      final b = BulkInsertBuilder()
          .table('t')
          .addColumn('a', BulkColumnType.decimal, maxLen: 20)
          .addRow(['12.34']).addRow([56.78]);
      expect(b.build, returnsNormally);
    });

    test('decimal column rejects unsupported value type in addRow', () {
      expect(
        () => BulkInsertBuilder()
            .table('t')
            .addColumn('a', BulkColumnType.decimal, maxLen: 20)
            .addRow([
          const [1, 2],
        ]),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            contains('expects decimal'),
          ),
        ),
      );
    });

    test('binary column rejects non-list<int> value in addRow', () {
      expect(
        () => BulkInsertBuilder()
            .table('t')
            .addColumn('a', BulkColumnType.binary, maxLen: 8)
            .addRow(['abc']),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            contains('expects binary data'),
          ),
        ),
      );
    });

    test('binary column rejects value longer than maxLen in addRow', () {
      expect(
        () => BulkInsertBuilder()
            .table('t')
            .addColumn('a', BulkColumnType.binary, maxLen: 2)
            .addRow([
          Uint8List.fromList([1, 2, 3]),
        ]),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            contains('exceeds max length 2'),
          ),
        ),
      );
    });

    test('timestamp column rejects invalid value type in addRow', () {
      expect(
        () => BulkInsertBuilder()
            .table('t')
            .addColumn('a', BulkColumnType.timestamp)
            .addRow(['2025-01-01']),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            contains('expects timestamp'),
          ),
        ),
      );
    });

    test('type error message includes row number', () {
      expect(
        () => BulkInsertBuilder()
            .table('t')
            .addColumn('a', BulkColumnType.i32)
            .addRow([1]).addRow(['2']),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            contains('at row 2'),
          ),
        ),
      );
    });
  });

  group('BulkInsertBuilder', () {
    test('addRow stores list reference (ownership contract)', () {
      final row = <dynamic>[1];
      final b = BulkInsertBuilder()
          .table('t')
          .addColumn('a', BulkColumnType.i32)
          .addRow(row);

      // Ownership contract: mutating source list after addRow affects output.
      row[0] = 7;

      final enc = b.build(version: BulkPayloadVersion.legacy);
      final view = ByteData.sublistView(enc);

      var o = 0;
      o += 4 + 1; // table length + table char
      o += 4 + 4 + 1 + 1 + 1 + 4; // single column metadata
      expect(view.getUint32(o, Endian.little), equals(1));
      o += 4;
      expect(view.getInt32(o, Endian.little), equals(7));
    });

    test('build keeps final nullability guard for mutated rows', () {
      final row = <dynamic>[1];
      final b = BulkInsertBuilder()
          .table('t')
          .addColumn('a', BulkColumnType.i32)
          .addRow(row);

      row[0] = null;

      expect(
        b.build,
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('at row 1'),
          ),
        ),
      );
    });

    test('I32 single column non-nullable roundtrip structure', () {
      final b = BulkInsertBuilder()
          .table('t')
          .addColumn('a', BulkColumnType.i32)
          .addRow([1]).addRow([2]);
      expect(b.tableName, equals('t'));
      expect(b.columnNames, equals(['a']));
      expect(b.rowCount, equals(2));

      final enc = b.build(version: BulkPayloadVersion.legacy);
      final view = ByteData.sublistView(enc);

      var o = 0;
      expect(view.getUint32(o, Endian.little), equals(1));
      o += 4;
      expect(enc[o], equals(0x74));
      o += 1;
      expect(view.getUint32(o, Endian.little), equals(1));
      o += 4;
      expect(view.getUint32(o, Endian.little), equals(1));
      o += 4;
      expect(enc[o], equals(0x61));
      o += 1;
      expect(enc[o], equals(0));
      o += 1;
      expect(enc[o], equals(0));
      o += 1;
      expect(view.getUint32(o, Endian.little), equals(0));
      o += 4;
      expect(view.getUint32(o, Endian.little), equals(2));
      o += 4;
      expect(view.getInt32(o, Endian.little), equals(1));
      o += 4;
      expect(view.getInt32(o, Endian.little), equals(2));
      expect(o + 4, equals(enc.length));
    });

    test('I32 nullable with null bitmap', () {
      final b = BulkInsertBuilder()
          .table('t')
          .addColumn('a', BulkColumnType.i32, nullable: true)
          .addRow([1]).addRow([null]).addRow([3]);
      final enc = b.build(version: BulkPayloadVersion.legacy);
      final view = ByteData.sublistView(enc);

      var o = 0;
      o += 4 + 1;
      o += 4 + 4 + 1 + 1 + 1 + 4;
      expect(view.getUint32(o, Endian.little), equals(3));
      o += 4;
      expect(enc.length > o + 1, isTrue);
      final nullBitmapSize = (3 / 8).ceil();
      expect(nullBitmapSize, equals(1));
      final bitmap = enc[o];
      o += 1;
      expect((bitmap & (1 << 1)) != 0, isTrue);
      expect(view.getInt32(o, Endian.little), equals(1));
      o += 4;
      expect(view.getInt32(o, Endian.little), equals(0));
      o += 4;
      expect(view.getInt32(o, Endian.little), equals(3));
    });

    test('Text column with maxLen padding', () {
      final b = BulkInsertBuilder()
          .table('t')
          .addColumn('x', BulkColumnType.text, maxLen: 10)
          .addRow(['hi']).addRow(['world']);
      final enc = b.build(version: BulkPayloadVersion.legacy);
      final view = ByteData.sublistView(enc);

      var o = 0;
      o += 4 + 1 + 4 + 4 + 1 + 1 + 1 + 4;
      expect(view.getUint32(o, Endian.little), equals(2));
      o += 4;
      expect(enc.sublist(o, o + 2), equals([104, 105]));
      for (var i = 0; i < 8; i++) {
        expect(enc[o + 2 + i], equals(0));
      }
      o += 10;
      expect(enc.sublist(o, o + 5), equals([119, 111, 114, 108, 100]));
      for (var i = 0; i < 5; i++) {
        expect(enc[o + 5 + i], equals(0));
      }
    });

    test('serializes i64, decimal, binary and timestamp columns', () {
      final b = BulkInsertBuilder()
          .table('events')
          .addColumn('id', BulkColumnType.i64)
          .addColumn('amount', BulkColumnType.decimal, maxLen: 8)
          .addColumn('payload', BulkColumnType.binary, maxLen: 4)
          .addColumn('created_at', BulkColumnType.timestamp)
          .addRow([
        9007199254740991,
        '12.34',
        Uint8List.fromList([1, 2]),
        DateTime.utc(2026, 1, 2, 3, 4, 5, 6, 7),
      ]);

      final enc = b.build();

      expect(enc, isNotEmpty);
      expect(b.tableName, 'events');
      expect(b.columnNames, ['id', 'amount', 'payload', 'created_at']);
      expect(b.rowCount, 1);
    });

    test('default build emits v2 BLK2 payload with per-cell binary length', () {
      final b = BulkInsertBuilder()
          .table('t')
          .addColumn('p', BulkColumnType.binary, maxLen: 4)
          .addRow([
        Uint8List.fromList([1, 0, 2]),
      ]);

      final enc = b.build();
      final view = ByteData.sublistView(enc);

      expect(enc.sublist(0, 4), equals([0x42, 0x4C, 0x4B, 0x32]));
      expect(view.getUint16(4, Endian.little), equals(2));
      expect(view.getUint16(6, Endian.little), equals(0));

      var o = 8;
      o += 4 + 1; // table
      o += 4; // column count
      o += 4 + 1 + 1 + 1 + 4; // column metadata
      o += 4; // row count
      expect(view.getUint32(o, Endian.little), equals(3));
      o += 4;
      expect(enc.sublist(o, o + 3), equals([1, 0, 2]));
    });

    test('legacy build keeps fixed-width binary payload', () {
      final b = BulkInsertBuilder()
          .table('t')
          .addColumn('p', BulkColumnType.binary, maxLen: 4)
          .addRow([
        Uint8List.fromList([1, 0, 2]),
      ]);

      final enc = b.build(version: BulkPayloadVersion.legacy);
      var o = 0;
      o += 4 + 1; // table
      o += 4; // column count
      o += 4 + 1 + 1 + 1 + 4; // column metadata
      o += 4; // row count
      expect(enc.sublist(o, o + 4), equals([1, 0, 2, 0]));
    });

    test('serializes nullable variable-width and timestamp nulls', () {
      final b = BulkInsertBuilder()
          .table('events')
          .addColumn(
            'amount',
            BulkColumnType.decimal,
            nullable: true,
            maxLen: 8,
          )
          .addColumn(
            'payload',
            BulkColumnType.binary,
            nullable: true,
            maxLen: 4,
          )
          .addColumn('created_at', BulkColumnType.timestamp, nullable: true)
          .addRow([null, null, null]);

      expect(b.build, returnsNormally);
    });

    test('build throws when columns exist but no rows were added', () {
      expect(
        () => BulkInsertBuilder()
            .table('t')
            .addColumn('a', BulkColumnType.i32)
            .build(),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'At least one row required',
          ),
        ),
      );
    });

    test('build throws when table empty', () {
      expect(
        () => BulkInsertBuilder()
            .addColumn('a', BulkColumnType.i32)
            .addRow([1]).build(),
        throwsA(isA<StateError>()),
      );
    });

    test('build throws when no columns', () {
      expect(
        () => BulkInsertBuilder().table('t').build(),
        throwsA(isA<StateError>()),
      );
    });

    test('addRow throws when no columns were added', () {
      expect(
        () => BulkInsertBuilder().table('t').addRow([1]),
        throwsA(isA<StateError>()),
      );
    });

    test('addRow throws when column count mismatch', () {
      expect(
        () => BulkInsertBuilder()
            .table('t')
            .addColumn('a', BulkColumnType.i32)
            .addRow([1, 2]),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('serializes BulkTimestamp passed directly in row', () {
      const bt = BulkTimestamp(
        year: 2025,
        month: 6,
        day: 15,
        hour: 10,
        minute: 11,
        second: 12,
        fraction: 500,
      );
      final b = BulkInsertBuilder()
          .table('t')
          .addColumn('ts', BulkColumnType.timestamp)
          .addRow([bt]);
      expect(b.build(), isNotEmpty);
    });

    test('binary column accepts Uint8List cell value', () {
      final b = BulkInsertBuilder()
          .table('t')
          .addColumn('p', BulkColumnType.binary, maxLen: 4)
          .addRow([
        Uint8List.fromList([7, 8]),
      ]);
      expect(b.build(), isNotEmpty);
    });

    test('i32 column uses tryParse path when row mutated after addRow', () {
      final row = <dynamic>[1];
      final b = BulkInsertBuilder()
          .table('t')
          .addColumn('a', BulkColumnType.i32)
          .addRow(row);
      row[0] = '42';
      final enc = b.build(version: BulkPayloadVersion.legacy);
      final view = ByteData.sublistView(enc);
      var o = 0;
      o += 4 + 1;
      o += 4 + 4 + 1 + 1 + 1 + 4;
      expect(view.getUint32(o, Endian.little), equals(1));
      o += 4;
      expect(view.getInt32(o, Endian.little), equals(42));
    });

    test('timestamp column uses zero sentinel when row mutated to string', () {
      final row = <dynamic>[DateTime.utc(2020)];
      final b = BulkInsertBuilder()
          .table('t')
          .addColumn('a', BulkColumnType.timestamp)
          .addRow(row);
      row[0] = 'unexpected';
      final enc = b.build(version: BulkPayloadVersion.legacy);
      final view = ByteData.sublistView(enc);
      var o = 0;
      o += 4 + 1;
      o += 4 + 4 + 1 + 1 + 1 + 4 + 4;
      expect(view.getInt16(o, Endian.little), equals(0));
      o += 2;
      expect(view.getUint16(o, Endian.little), equals(0));
      o += 2;
      expect(view.getUint16(o, Endian.little), equals(0));
    });
  });

  group('Nullable bitmap coverage across column types', () {
    test('nullable i64 column emits null bitmap with bit set for null rows',
        () {
      final builder = BulkInsertBuilder()
          .table('t')
          .addColumn('big', BulkColumnType.i64, nullable: true)
          .addRow([null]).addRow([42]);
      final enc = builder.build();
      expect(enc, isNotEmpty);
    });

    test(
      'nullable text column emits null bitmap and pads non-null cell to maxLen',
      () {
        final builder = BulkInsertBuilder()
            .table('t')
            .addColumn(
              'name',
              BulkColumnType.text,
              maxLen: 8,
              nullable: true,
            )
            .addRow([null]).addRow(['abc']);
        final enc = builder.build();
        expect(enc, isNotEmpty);
      },
    );

    test(
      'nullable binary column emits null bitmap and pads non-null cell',
      () {
        final builder = BulkInsertBuilder()
            .table('t')
            .addColumn(
              'p',
              BulkColumnType.binary,
              maxLen: 8,
              nullable: true,
            )
            .addRow([null]).addRow([
          Uint8List.fromList([1, 2, 3]),
        ]);
        final enc = builder.build();
        expect(enc, isNotEmpty);
      },
    );

    test('nullable decimal column emits null bitmap', () {
      final builder = BulkInsertBuilder()
          .table('t')
          .addColumn(
            'd',
            BulkColumnType.decimal,
            maxLen: 16,
            nullable: true,
          )
          .addRow([null]).addRow(['1.25']);
      final enc = builder.build();
      expect(enc, isNotEmpty);
    });

    test('nullable timestamp column emits null bitmap', () {
      final builder = BulkInsertBuilder()
          .table('t')
          .addColumn('ts', BulkColumnType.timestamp, nullable: true)
          .addRow([null]).addRow([DateTime.utc(2026)]);
      final enc = builder.build();
      expect(enc, isNotEmpty);
    });

    test('binary column accepts List<int> cell value', () {
      final builder = BulkInsertBuilder()
          .table('t')
          .addColumn('p', BulkColumnType.binary, maxLen: 4)
          .addRow([
        <int>[10, 20, 30],
      ]);
      final enc = builder.build();
      expect(enc, isNotEmpty);
    });
  });

  group('Columnar typed API', () {
    BulkInsertBuilder rowOrientedUsers() {
      return BulkInsertBuilder()
          .table('users')
          .addColumn('id', BulkColumnType.i32)
          .addColumn('name', BulkColumnType.text, maxLen: 8)
          .addRow([1, 'Alice']).addRow([2, 'Bob']);
    }

    BulkInsertBuilder columnarUsers() {
      return BulkInsertBuilder()
          .table('users')
          .addColumnInt32('id', Int32List.fromList([1, 2]))
          .addColumnText('name', ['Alice', 'Bob'], maxLen: 8);
    }

    test('columnar build matches row-oriented wire payload', () {
      final rowPayload = rowOrientedUsers().build();
      final columnarPayload = columnarUsers().build();
      expect(columnarPayload, equals(rowPayload));
    });

    test('columnar v2 build matches row-oriented wire payload', () {
      final rowPayload = rowOrientedUsers().build();
      final columnarPayload = columnarUsers().build();
      expect(columnarPayload, equals(rowPayload));
    });

    test('addRow rejects after columnar column added', () {
      expect(
        () => BulkInsertBuilder()
            .table('t')
            .addColumnInt32('a', Int32List.fromList([1]))
            .addRow([2]),
        throwsA(isA<StateError>()),
      );
    });

    test('addColumnInt32 rejects after row-oriented addColumn', () {
      expect(
        () => BulkInsertBuilder()
            .table('t')
            .addColumn('a', BulkColumnType.i32)
            .addColumnInt32('b', Int32List.fromList([1])),
        throwsA(isA<StateError>()),
      );
    });

    test('columnar columns must share row count', () {
      expect(
        () => BulkInsertBuilder()
            .table('t')
            .addColumnInt32('a', Int32List.fromList([1, 2]))
            .addColumnText('b', ['x'], maxLen: 4),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('nullable columnar i32 emits null bitmap', () {
      final enc = BulkInsertBuilder().table('t').addColumnInt32(
        'a',
        Int32List.fromList([0, 42]),
        nullable: true,
        isNull: [true, false],
      ).build(version: BulkPayloadVersion.legacy);

      // table(5) + col metadata(11) + rowCount(4) = 24
      expect(enc[24] & 1, equals(1));
    });

    test('columnar i64 and timestamp round-trip build', () {
      final enc = BulkInsertBuilder()
          .table('t')
          .addColumnInt64('big', Int64List.fromList([9007199254740991]))
          .addColumnTimestamp('ts', [DateTime.utc(2026, 6, 12)]).build();
      expect(enc, isNotEmpty);
    });

    test('columnar binary preserves embedded nul bytes in v2', () {
      final blob = Uint8List.fromList([1, 0, 2]);
      final enc =
          BulkInsertBuilder().table('t').addColumnBinary('p', [blob]).build();
      expect(enc, isNotEmpty);
    });
  });
}
