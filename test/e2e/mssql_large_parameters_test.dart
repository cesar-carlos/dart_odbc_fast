import 'dart:convert';
import 'dart:typed_data';

import 'package:odbc_fast/domain/entities/directed_param.dart';
import 'package:odbc_fast/domain/types/param_direction.dart';
import 'package:odbc_fast/infrastructure/native/protocol/param_value.dart';
import 'package:test/test.dart';

import '../helpers/live_query_fixture.dart';

const _text = 'SELECT CAST(? AS NVARCHAR(MAX)) AS v';
const _binary = 'SELECT CAST(? AS VARBINARY(MAX)) AS v';

Uint8List _bytes(int size) =>
    Uint8List.fromList(List.generate(size, (i) => i % 251));

void _check(Object? value, Object? expected) {
  if (expected is Uint8List) {
    expect(value, isA<Uint8List>());
    final bytes = value! as Uint8List;
    expect(bytes.length, expected.length);
    for (var i = 0; i < bytes.length; i++) {
      if (bytes[i] != expected[i]) fail('Incorrect byte at offset $i');
    }
  } else {
    if (expected is String) expect(value, hasLength(expected.length));
    expect(value, expected);
  }
}

void main() {
  final db = LiveQueryFixture.sqlServer();

  Future<void> checkText(String text) async {
    for (final params in [
      [ParamValueString(text)],
      paramValuesFromObjects([typedParam(SqlDataType.text, text)]),
    ]) {
      _check((await db.query(_text, params)).single, text);
    }
  }

  db.register('SQL Server MAX inputs', () {
    test('should_store_full_values_when_inserting_into_max_columns', () async {
      const sql = '''
DECLARE @probe TABLE (txt NVARCHAR(MAX), payload VARBINARY(MAX));
INSERT INTO @probe (txt, payload)
OUTPUT inserted.txt, inserted.payload,
       DATALENGTH(inserted.txt), DATALENGTH(inserted.payload)
VALUES (?, ?);
''';
      final mixed = ('ñáéíóú€' * 534).substring(0, 3734);
      expect(utf8.encode(mixed), hasLength(8001));
      for (final (text, size) in [(mixed, 8001), ('á' * 200000, 1048576)]) {
        final bytes = _bytes(size);
        for (final input in [text, typedParam(SqlDataType.text, text)]) {
          final row =
              await db.query(sql, paramValuesFromObjects([input, bytes]));
          _check(row[0], text);
          _check(row[1], bytes);
          expect(row[2], text.length * 2);
          expect(row[3], size);
        }
      }
    });

    test('should_preserve_max_inputs_when_using_directed_params', () async {
      const sql = '{CALL sys.sp_executesql(?, ?, ?, ?, ?)}';
      final text = 'ñ' * 4001;
      final bytes = _bytes(8001);
      final result = await db.directed(sql, [
        const DirectedParam(
          value: 'SET @n = DATALENGTH(@txt); SELECT @txt, @payload',
        ),
        const DirectedParam(
          value: '@txt nvarchar(max), @payload varbinary(max), @n int OUTPUT',
        ),
        DirectedParam(value: text),
        DirectedParam(value: bytes),
        const DirectedParam(value: 0, direction: ParamDirection.output),
      ]);
      final row = result.rows.single;
      _check(row[0], text);
      _check(row[1], bytes);
      final length = result.outputParamValues.single! as ParamValueInt32;
      expect(length.value, text.length * 2);
    });

    test('should_preserve_max_inputs_when_streaming_multiple_results',
        () async {
      const sql = 'SELECT CAST(? AS NVARCHAR(MAX)) AS txt; '
          'SELECT CAST(? AS VARBINARY(MAX)) AS payload';
      for (final size in [1, 8001, 2]) {
        final text = 'ñ' * size;
        final bytes = _bytes(size);
        final rows = await db.streamMulti(
          sql,
          [ParamValueString(text), ParamValueBinary(bytes)],
        );
        expect(rows, hasLength(2));
        _check(rows.first.single, text);
        _check(rows.last.single, bytes);
      }
    });

    test('should_read_large_binary_after_a_block_fetched_result', () async {
      // SQLGetData for the second result needs a single-row cursor (HY109).
      const sql =
          'SELECT CAST(? AS INT) AS optional_value, CAST(? AS INT) AS n; '
          'SELECT CAST(? AS VARBINARY(MAX)) AS payload';
      final bytes = _bytes(8001);
      // Mixed input types prevent inferring the NULL marker from a sibling.
      for (final execute in [db.queryMulti, db.streamMulti]) {
        final rows =
            await execute(sql, paramValuesFromObjects([null, 1, bytes]));
        expect(rows, hasLength(2));
        expect(rows.first, [null, 1]);
        _check(rows.last.single, bytes);
      }
    });

    test('should_preserve_text_when_input_crosses_8000_bytes', () async {
      for (final size in [7999, 8000, 8001]) {
        await checkText('x' * size);
      }
    });

    test('should_preserve_utf8_when_byte_count_exceeds_character_count',
        () async {
      const pattern = '\u00f1\u00e1\u00e9\u00ed\u00f3\u00fa\u20ac';
      for (final (length, bytes) in [(3733, 7999), (3734, 8001)]) {
        final text = (pattern * 534).substring(0, length);
        expect(utf8.encode(text), hasLength(bytes));
        await checkText(text);
      }
      for (final length in [4000, 4001, 200000]) {
        await checkText(
          (pattern * (length ~/ pattern.length + 1)).substring(0, length),
        );
      }
      for (final size in [4000, 4001]) {
        await checkText('\u00f1' * size);
      }
    });

    test('should_preserve_binary_when_input_exceeds_8000_bytes', () async {
      for (final size in [7999, 8000, 8001, 1048576]) {
        final bytes = _bytes(size);
        _check(
          (await db.query(_binary, [ParamValueBinary(bytes)])).single,
          bytes,
        );
      }
    });

    test('should_rebind_when_prepared_parameter_size_changes', () async {
      for (final sql in [_text, _binary]) {
        await db.prepared(sql, (execute) async {
          for (final size in [1, 7999, 8000, 8001, 1, 0, null, 2]) {
            final value = size == null
                ? null
                : sql == _text
                    ? 'x' * size
                    : _bytes(size);
            _check(
              (await execute(paramValuesFromObjects([value]))).single,
              value,
            );
          }
        });
      }
    });
  });
}
