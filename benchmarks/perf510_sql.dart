import 'dart:convert';
import 'dart:io';

import 'package:odbc_fast/infrastructure/native/bindings/odbc_native.dart';
import 'package:odbc_fast/odbc_fast.dart';

/// Read-only SQL Server benchmark. Compile this same file against both trees.
Future<void> main(List<String> args) async {
  final dsn = Platform.environment['ODBC_TEST_DSN'] ??
      (throw StateError('Disposable SQL Server DSN required'));
  final paired = args.contains('--paired');
  final typed = paired || args.contains('--native');
  final samples = <String, List<int>>{};
  // Linux exposes process-wide user + system time, including native threads.
  int cpuTicks() {
    final stat = File('/proc/self/stat').readAsStringSync();
    final fields = stat.substring(stat.lastIndexOf(')') + 2).split(' ');
    return int.parse(fields[11]) + int.parse(fields[12]);
  }

  Future<void> measure<T>(
      String name, Future<T> Function() run, void Function(T) check) async {
    final us = <int>[];
    final cpu = <int>[];
    for (var i = -5; i < 21; i++) {
      final start = Platform.isLinux ? cpuTicks() : 0;
      final t = Stopwatch()..start();
      final value = await run();
      t.stop();
      if (i >= 0 && Platform.isLinux) cpu.add(cpuTicks() - start);
      check(value);
      if (i >= 0) us.add(t.elapsedMicroseconds);
    }
    samples[name] = us;
    if (cpu.isNotEmpty) samples['ticks_$name'] = cpu;
  }

  final locator = ServiceLocator()
    ..initialize(profile: OdbcUsageProfile.balancedServer);
  final service = locator.service;
  final native = OdbcNative();
  if (!native.init()) throw StateError('init');
  final id = native.connect(dsn);
  if (id <= 0) throw StateError('connect');
  try {
    (await service.initialize()).getOrThrow();
    final options = typed
        ? Function.apply(ConnectionOptions.new, [], {#nativeTypes: true})
            as ConnectionOptions
        : const ConnectionOptions();
    final conn = (await service.connect(dsn, options: options)).getOrThrow();
    try {
      Future<QueryResult> query(String sql) async =>
          (await service.executeQuery(sql, connectionId: conn.id)).getOrThrow();
      if (paired) {
        final legacy = (await service.connect(dsn)).getOrThrow();
        try {
          for (final n in [1, 512, 8192]) {
            final sql = 'SELECT TOP ($n) CAST(1.25 AS float) AS f, '
                'CAST(1 AS bit) AS b FROM sys.all_objects a '
                'CROSS JOIN sys.all_objects b';
            for (var i = -10; i < 60; i++) {
              for (final binary in [i.isEven, i.isOdd]) {
                final id = binary ? conn.id : legacy.id;
                final t = Stopwatch()..start();
                final rows = (await service.executeQuery(sql, connectionId: id))
                    .getOrThrow()
                    .rows;
                var sum = 0.0;
                for (final row in rows) {
                  if (binary ? row.last == true : row.last == 1) {
                    sum += binary
                        ? row.first as double
                        : double.parse(row.first as String);
                  }
                }
                t.stop();
                if (rows.length != n || sum != n * 1.25) {
                  throw StateError('paired numeric result');
                }
                final key = '${n}_${binary ? "native" : "default"}';
                if (i >= 0) (samples[key] ??= []).add(t.elapsedMicroseconds);
              }
            }
          }
        } finally {
          (await service.disconnect(legacy.id)).getOrThrow();
        }
        stdout.writeln(jsonEncode(samples));
        return;
      }
      for (final n in [1, 512, 8192]) {
        final sql =
            'SELECT TOP ($n) CAST(42 AS int) AS v FROM sys.all_objects a CROSS JOIN sys.all_objects b';
        if (!typed)
          await measure('async_$n', () => query(sql), (result) {
            if (result.rows.length != n ||
                result.rows.any((r) => r.single != 42))
              throw StateError('integer');
          });
        final nums =
            'SELECT TOP ($n) CAST(1.25 AS float) AS f,CAST(1 AS bit) AS b FROM sys.all_objects a CROSS JOIN sys.all_objects b';
        await measure('numbers_$n', () async {
          final rows = (await query(nums)).rows;
          var sum = 0.0;
          for (final row in rows) {
            final value = row.first;
            if (typed ? row.last == true : row.last == 1)
              sum += typed ? value as double : double.parse(value as String);
          }
          return sum;
        }, (sum) {
          if (sum != n * 1.25) throw StateError('numeric');
        });
      }
      if (!typed) {
        final second = (await service.connect(dsn)).getOrThrow();
        try {
          for (final wait in [false, true]) {
            final sql = wait
                ? "WAITFOR DELAY '00:00:00.020'; SELECT 42 AS v"
                : 'SELECT 42 AS v';
            await measure(
              wait ? 'pair_delay' : 'pair_short',
              () => Future.wait([
                query(sql),
                service
                    .executeQuery(sql, connectionId: second.id)
                    .then((r) => r.getOrThrow()),
              ]),
              (pair) {
                if (pair.any((r) => r.rows.single.single != 42)) {
                  throw StateError('concurrent result');
                }
              },
            );
          }
        } finally {
          (await service.disconnect(second.id)).getOrThrow();
        }
        for (final width in [1, 4]) {
          final sql = "SELECT TOP (8192) " +
              List.filled(width,
                      "CAST(N'ação 🙂 1234567890' AS nvarchar(32)), CAST(0x010203 AS varbinary(10))")
                  .join(',') +
              " FROM sys.all_objects a CROSS JOIN sys.all_objects b";
          for (final enc in [
            ResultEncoding.columnar,
            ResultEncoding.columnarCompressed
          ]) {
            await measure(
                'ffi_${enc.name}_$width',
                () async =>
                    native.execQueryParams(id, sql, null,
                        resultEncoding: enc) ??
                    (throw StateError('ffi')), (frame) {
              final result = BinaryProtocolParser.parseColumnarToTyped(frame);
              if (result.rowCount != 8192) throw StateError('row count');
              for (final row in fromTypedColumnar(result).rows) {
                for (var j = 0; j < width; j++) {
                  if (row[2 * j] != 'ação 🙂 1234567890' ||
                      row[2 * j + 1].toString() != '[1, 2, 3]')
                    throw StateError('text/binary');
                }
              }
            });
          }
        }
      }
    } finally {
      (await service.disconnect(conn.id)).getOrThrow();
    }
  } finally {
    native.disconnect(id);
    locator.shutdown();
  }
  stdout.writeln(jsonEncode(samples));
}
