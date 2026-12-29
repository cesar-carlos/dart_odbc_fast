import 'dart:typed_data';

import 'package:odbc_fast/domain/entities/typed_columnar_result.dart';
import 'package:odbc_fast/domain/helpers/param_value_conversion.dart' as domain;
import 'package:odbc_fast/domain/helpers/typed_columnar_converter.dart';
import 'package:odbc_fast/infrastructure/native/protocol/param_value.dart';
import 'package:test/test.dart';

void main() {
  test('should_preserve_type_and_direction_for_every_wire_tag', () {
    const values = <ParamValue>[
      ParamValueNull(),
      ParamValueInt32(-1),
      ParamValueInt64(-0x80000001),
      ParamValueDecimal('1.00'),
      ParamValueDecimal('１２.５'),
      ParamValueString('東京'),
      ParamValueString('A'),
      ParamValueBinary([0, 255]),
      ParamValueRefCursorOut(),
    ];
    final directions = List.generate(values.length, (i) => i % 3);
    final data = serializeDirectedParamList(directions, values);
    expect(data.take(8), [68, 82, 84, 49, 9, 0, 0, 0]);
    var offset = 8;
    for (var i = 0; i < values.length; i++) {
      expect(data[offset++], directions[i]);
      final item = deserializeParamValue(data, offset: offset);
      expect(item.value.runtimeType, values[i].runtimeType);
      expect(serializeParams([item.value]), serializeParams([values[i]]));
      offset += item.consumed;
    }
    expect(offset, data.length);
    expect(serializeDirectedParamList([], []), [68, 82, 84, 49, 0, 0, 0, 0]);
    expect(() => serializeDirectedParamList([], values), throwsArgumentError);
  });
  test('should_keep_the_domain_and_native_parameter_converters_compatible', () {
    final inputs = <Object?>[
      null,
      true,
      false,
      -0x80000001,
      0x7fffffff,
      0x80000000,
      1.75,
      DateTime.utc(2024, 2, 29),
      'Olá',
      Uint8List.fromList([0, 1]),
      const ParamValueInt32(3),
    ];
    expect(
      serializeParams(domain.paramValuesFromObjects(inputs)),
      serializeParams(inputs.map(toParamValue).toList()),
    );
    expect(domain.paramValuesFromObjects([]), isEmpty);
    const value = ParamValueInt64(1);
    final typed = domain.paramValuesFromObjects([value, null]);
    expect(typed.first, same(value));
    expect(typed.last, isA<ParamValueNull>());
    for (final invalid in [
      double.nan,
      double.infinity,
      double.negativeInfinity,
      DateTime.utc(0),
      DateTime.utc(10000),
      Object(),
    ]) {
      expect(() => domain.toParamValue(invalid), throwsArgumentError);
    }
  });
  test('should_keep_null_positions_and_types_across_bitmap_boundaries', () {
    final date = DateTime.utc(2024);
    final row = <Object?>[
      1,
      1 << 35,
      [255],
      true,
      1.25,
      2.5,
      '3.14',
      '4.56',
      date,
      date,
      date,
      date,
      date,
      'a',
      'x',
      12,
      2.2,
    ];
    final result = toTypedColumnarFromWire(
      columnNames: List.generate(row.length, (i) => 'c$i'),
      odbcDiscriminants: const [
        2,
        3,
        7,
        13,
        14,
        15,
        4,
        18,
        5,
        6,
        9,
        10,
        11,
        1,
        8,
        99,
      ],
      rows: List.generate(
        10,
        (i) => i == 0 || i == 9 ? row : List<Object?>.filled(row.length, null),
      ),
    );
    expect(result.columnCount, row.length);
    for (final column in result.columns) {
      expect(column.length, 10);
      for (var i = 0; i < 10; i++) {
        expect(column.isNullAt(i), i > 0 && i < 9, reason: column.name);
      }
    }
    expect(result.column<TypedColumnInt64>('c1').values.last, 1 << 35);
    expect(result.column<TypedColumnObject<DateTime>>('c8').values.first, date);
    expect(result.column<TypedColumnFloat64>('c16').values.first, 2.2);
  });
}
