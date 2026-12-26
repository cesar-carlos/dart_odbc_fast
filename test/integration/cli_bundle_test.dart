import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:odbc_fast/infrastructure/native/bindings/library_loader.dart';
import 'package:odbc_fast/src/native_assets/native_library_resolver.dart'
    show extractVersion;
import 'package:test/test.dart';

const _probe = '''
import 'dart:io';
import 'package:odbc_fast/infrastructure/native/bindings/library_loader.dart';
void main() {
  if (!loadOdbcLibrary().providesSymbol('odbc_init')) {
    throw StateError('Missing engine symbol');
  }
  stdout.writeln('odbc_init');
}
''';

void main() {
  final enabled = Platform.environment['ODBC_TEST_CLI_BUNDLE'] == '1';
  late Directory root;
  late File engine;
  late File executable;

  Future<ProcessResult> run({String? program, String? override}) => Process.run(
        program ?? executable.path,
        const <String>[],
        workingDirectory: root.path,
        includeParentEnvironment: false,
        environment: {
          if (Platform.isWindows)
            'SystemRoot': Platform.environment['SystemRoot']!,
          'PATH': '',
          'HOME': root.path,
          'USERPROFILE': root.path,
          if (override != null) 'ODBC_FAST_NATIVE_LIBRARY': override,
        },
      );

  void checkLoaded(ProcessResult result) {
    expect(result.exitCode, 0, reason: result.stderr.toString());
    expect(result.stdout.toString().trim(), 'odbc_init');
  }

  test(
    'should_load_package_cache_when_dart_run_app_has_another_version',
    () async {
      final home = await Directory.systemTemp.createTemp('odbc consumer ');
      addTearDown(() => home.delete(recursive: true));
      final source = Directory.current.uri;
      final package = home.uri.resolve('dependency/');
      final app = await Directory.fromUri(home.uri.resolve('app/')).create();
      // Reproduce the published layout without a local native build.
      for (final folder in ['lib/', 'hook/']) {
        final dir = Directory.fromUri(source.resolve(folder));
        await for (final file
            in dir.list(recursive: true, followLinks: false)) {
          if (file is! File || !file.path.endsWith('.dart')) continue;
          final relative = file.uri.path.substring(source.path.length);
          final target = File.fromUri(package.resolve(relative));
          await target.parent.create(recursive: true);
          await file.copy(target.path);
        }
      }
      final manifest = await File('pubspec.yaml').copy(
        package.resolve('pubspec.yaml').toFilePath(),
      );
      final version = await extractVersion(manifest) ?? fail('Missing version');
      final name = odbcEngineLibraryFileName();
      final platform = Platform.isWindows ? 'windows_x64' : 'linux_x64';
      final cache = File.fromUri(
        home.uri.resolve('.cache/odbc_fast/$version/$platform/$name'),
      );
      await cache.parent.create(recursive: true);
      await File('native/target/release/$name').copy(cache.path);
      await File.fromUri(app.uri.resolve('pubspec.yaml')).writeAsString('''
name: cache_probe
version: 1.0.0
environment:
  sdk: ^3.11.0
dependencies:
  odbc_fast:
    path: ../dependency
''');
      await File.fromUri(app.uri.resolve('main.dart')).writeAsString(_probe);
      final get = await Process.run(
        Platform.resolvedExecutable,
        ['pub', 'get', '--offline'],
        workingDirectory: app.path,
      );
      expect(get.exitCode, 0, reason: '${get.stdout}\n${get.stderr}');
      final result = await Process.run(
        Platform.resolvedExecutable,
        ['run', 'main.dart'],
        workingDirectory: app.path,
        environment: {
          'HOME': home.path,
          'USERPROFILE': home.path,
          'ODBC_FAST_NATIVE_LIBRARY': '',
          'ODBC_FAST_SKIP_DOWNLOAD': 'true',
        },
      );
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      expect(result.stdout.toString().trim().split('\n').last, 'odbc_init');
    },
    timeout: const Timeout(Duration(minutes: 3)),
    skip: enabled ? false : 'Set ODBC_TEST_CLI_BUNDLE=1 with a release build',
  );

  group(
    'CLI deployment',
    () {
      setUpAll(() async {
        final name = odbcEngineLibraryFileName();
        root = await Directory.systemTemp.createTemp('odbc cli ');
        addTearDown(() => root.delete(recursive: true));
        final package = Directory.current.uri;
        final project =
            await Directory.fromUri(root.uri.resolve('app/')).create();
        await Directory.fromUri(project.uri.resolve('bin/')).create();
        await File.fromUri(project.uri.resolve('pubspec.yaml'))
            .writeAsString('''
name: bundle_probe
hooks:
  user_defines:
    odbc_fast:
      native_library_directory: '${package.resolve('native/target/release/').toFilePath().replaceAll("'", "''")}'
environment:
  sdk: ^3.11.0
dependencies:
  odbc_fast:
    path: '${package.toFilePath().replaceAll("'", "''")}'
''');
        await File.fromUri(project.uri.resolve('bin/demo.dart'))
            .writeAsString(_probe);
        for (final args in [
          ['pub', 'get', '--offline'],
          [
            'build',
            'cli',
            '--target=bin/demo.dart',
            '--packages=.dart_tool/package_config.json',
          ],
        ]) {
          final result = await Process.run(
            Platform.resolvedExecutable,
            args,
            workingDirectory: project.path,
            environment: {
              'ODBC_FAST_SKIP_DOWNLOAD': 'true',
              'ODBC_FAST_PREFER_LOCAL_BUILD': 'true',
              'ODBC_FAST_NATIVE_LIBRARY': '',
            },
          );
          expect(
            result.exitCode,
            0,
            reason: '${result.stdout}\n${result.stderr}',
          );
        }
        final bundle = Directory.fromUri(project.uri.resolve('build/cli/'))
            .listSync(recursive: true)
            .whereType<Directory>()
            .singleWhere((d) => d.uri.path.endsWith('/bundle/'));
        final moved =
            await bundle.rename(root.uri.resolve('moved bundle').toFilePath());
        executable = File.fromUri(
          moved.uri.resolve(Platform.isWindows ? 'bin/demo.exe' : 'bin/demo'),
        );
        engine = File.fromUri(moved.uri.resolve('lib/$name'));
        expect(executable.existsSync(), isTrue);
        final built =
            File.fromUri(package.resolve('native/target/release/$name'));
        expect(
          await sha256.bind(engine.openRead()).first,
          await sha256.bind(built.openRead()).first,
        );
      });

      test('should_load_bundled_engine_when_working_directory_changes',
          () async {
        checkLoaded(await run());
      });
      if (Platform.isWindows) {
        test('should_load_bundled_dll_when_launch_path_case_differs', () async {
          final alternate = root.uri.resolve('MOVED BUNDLE/BIN/DEMO.EXE');
          checkLoaded(await run(program: alternate.toFilePath()));
        });
      }
      test('should_honor_explicit_library_when_bundle_is_available', () async {
        checkLoaded(await run(override: engine.path));
        final invalid = await run(override: '${engine.path}.missing');
        expect(invalid.exitCode, isNot(0));
        expect(invalid.stderr, contains('ODBC_FAST_NATIVE_LIBRARY'));
      });
      test('should_report_missing_engine_when_bundle_is_incomplete', () async {
        final saved = await engine.rename('${engine.path}.saved');
        try {
          final missing = await run();
          expect(missing.exitCode, isNot(0));
          expect(missing.stderr, contains('ODBC engine library not found'));
        } finally {
          await saved.rename(engine.path);
        }
      });
    },
    timeout: const Timeout(Duration(minutes: 5)),
    skip: enabled ? false : 'Set ODBC_TEST_CLI_BUNDLE=1 with a release build',
  );
}
