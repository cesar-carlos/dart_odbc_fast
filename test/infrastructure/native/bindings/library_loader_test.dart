import 'dart:io';

import 'package:odbc_fast/infrastructure/native/bindings/library_loader.dart';
import 'package:odbc_fast/src/native_assets/native_library_resolver.dart'
    show extractVersion;
import 'package:test/test.dart';

void main() {
  group('library_loader', () {
    group('dependency cache', () {
      late Directory home;
      late Directory app;
      late String version;
      File cached(String key) {
        final platform = Platform.isWindows ? 'windows_x64' : 'linux_x64';
        final name = odbcEngineLibraryFileName();
        return File.fromUri(
          home.uri.resolve('.cache/odbc_fast/$key/$platform/$name'),
        )..createSync(recursive: true);
      }

      String? resolve() => resolvePreferredOdbcEngineFilePath(
            cwd: app.path,
            environment: {'USERPROFILE': home.path, 'HOME': home.path},
          );

      setUp(() async {
        home = await Directory.systemTemp.createTemp('engine cache ');
        addTearDown(() => home.delete(recursive: true));
        app = await Directory.fromUri(home.uri.resolve('app/')).create();
        version = await extractVersion(File('pubspec.yaml')) ??
            fail('Expected a version in the package manifest');
      });

      test('should_use_dependency_version_when_app_is_unversioned', () {
        File.fromUri(app.uri.resolve('pubspec.yaml'))
            .writeAsStringSync('name: consumer\n');
        final engine = cached(version);
        expect(resolve(), engine.path);
      });

      test('should_ignore_other_versions_when_dependency_cache_is_missing', () {
        File.fromUri(app.uri.resolve('pubspec.yaml'))
            .writeAsStringSync('name: consumer\nversion: 1.0.0\n');
        cached('1.0.0');
        cached('99.0.0');
        expect(resolve(), isNull);
      });
    });

    test('should_resolve_only_the_same_executable_when_path_case_differs', () {
      final root = Directory.systemTemp.createTempSync('CLI paths ');
      addTearDown(() => root.deleteSync(recursive: true));
      final program = File.fromUri(root.uri.resolve('Bundle/bin/demo.exe'))
        ..createSync(recursive: true);
      final engine = File.fromUri(
        root.uri.resolve('Bundle/lib/${odbcEngineLibraryFileName()}'),
      )..createSync(recursive: true);
      final alternate = root.uri.resolve('bundle/BIN/DEMO.EXE');
      final other = File.fromUri(root.uri.resolve('Other/bin/demo.exe'))
        ..createSync(recursive: true);

      expect(
        bundledOdbcEnginePath(program.path, alternate),
        Platform.isWindows ? engine.path : isNull,
      );
      final reverse =
          bundledOdbcEnginePath(alternate.toFilePath(), program.uri);
      if (Platform.isWindows) {
        final resolved = reverse ?? fail('Expected the bundled DLL');
        expect(FileSystemEntity.identicalSync(resolved, engine.path), isTrue);
      } else {
        expect(reverse, isNull);
      }
      expect(bundledOdbcEnginePath(program.path, other.uri), isNull);
      expect(
        bundledOdbcEnginePath(program.path, Uri.parse('dart:main')),
        isNull,
      );
      expect(
        bundledOdbcEnginePath(program.path, root.uri.resolve('missing.exe')),
        isNull,
      );
    });

    test('should_resolve_only_sibling_lib_when_executable_is_in_bin', () {
      final root = Directory.systemTemp.createTempSync('cli path ');
      addTearDown(() => root.deleteSync(recursive: true));
      final exe = root.uri.resolve('bin/app').toFilePath();
      final script = File(exe).uri;
      expect(bundledOdbcEnginePath(exe, script), isNull);
      final name = odbcEngineLibraryFileName();
      final lib = File.fromUri(root.uri.resolve('lib/$name'))
        ..createSync(recursive: true);
      expect(bundledOdbcEnginePath(exe, script), lib.path);
      final other = root.uri.resolve('other/app');
      expect(bundledOdbcEnginePath(other.toFilePath(), other), isNull);
      expect(bundledOdbcEnginePath(exe, root.uri.resolve('main.dart')), isNull);
      expect(
        bundledOdbcEnginePath(exe, root.uri.resolve('lib/libdartaotother.so')),
        isNull,
      );
      expect(
        bundledOdbcEnginePath(exe, root.uri.resolve('lib/libdartaotapp.so')),
        Platform.isLinux ? lib.path : isNull,
      );
    });
    test('loadOdbcLibraryFromAssets returns null', () {
      expect(loadOdbcLibraryFromAssets(), isNull);
    });

    test('loadOdbcLibraryFromPath throws when path does not exist', () {
      expect(
        () => loadOdbcLibraryFromPath(
          'nonexistent_odbc_engine_library_for_test.dll',
        ),
        throwsA(anything),
      );
    });

    test('odbcEngineLibraryFileName matches platform', () {
      if (Platform.isWindows) {
        expect(odbcEngineLibraryFileName(), 'odbc_engine.dll');
      } else if (Platform.isLinux) {
        expect(odbcEngineLibraryFileName(), 'libodbc_engine.so');
      } else {
        expect(
          odbcEngineLibraryFileName,
          throwsA(isA<UnsupportedError>()),
        );
      }
    });

    test('findOdbcPackageRoot locates pubspec from test runner cwd', () {
      final root = findOdbcPackageRoot();
      expect(root, isNotNull);
      final sep = Platform.pathSeparator;
      expect(
        File('$root${sep}pubspec.yaml').existsSync(),
        isTrue,
        reason: 'package root should contain pubspec.yaml',
      );
    });

    test('tryLoadOdbcEngineFromProjectRoot returns null when no release build',
        () {
      final temp = Directory.systemTemp.createTempSync('odbc_loader_test_');
      addTearDown(temp.deleteSync);
      expect(tryLoadOdbcEngineFromProjectRoot(temp.path), isNull);
    });

    test(
      'tryLoadOdbcEngineFromProjectRoot opens workspace release when present',
      () {
        final root = findOdbcPackageRoot();
        expect(root, isNotNull);
        final name = odbcEngineLibraryFileName();
        final sep = Platform.pathSeparator;
        final releasePath =
            '$root${sep}native${sep}target${sep}release$sep$name';
        if (!File(releasePath).existsSync()) {
          markTestSkipped('No dev build at $releasePath');
          return;
        }
        final lib = tryLoadOdbcEngineFromProjectRoot(root!);
        expect(lib, isNotNull);
      },
    );

    test('odbcEngineLocalReleasePaths_lists_workspace_before_crate_local', () {
      const root = r'D:\proj';
      final paths = odbcEngineLocalReleasePaths(root);
      final name = odbcEngineLibraryFileName();
      final sep = Platform.pathSeparator;
      final crateLocal =
          '$root${sep}native${sep}odbc_engine${sep}target${sep}release'
          '$sep$name';
      expect(
        paths,
        [
          '$root${sep}native${sep}target${sep}release$sep$name',
          crateLocal,
        ],
      );
    });

    test(
      'findFirstExistingOdbcEnginePath_prefers_cwd_over_package_root',
      () {
        final temp = Directory.systemTemp.createTempSync('odbc_loader_prio_');
        addTearDown(() => temp.deleteSync(recursive: true));

        final cwdRoot = Directory('${temp.path}/cwd')..createSync();
        final pkgRoot = Directory('${temp.path}/pkg')..createSync();
        final name = odbcEngineLibraryFileName();

        final cwdLib = File(
          '${cwdRoot.path}/native/target/release/$name',
        )
          ..createSync(recursive: true)
          ..writeAsBytesSync(const [0]);
        final pkgLib = File(
          '${pkgRoot.path}/native/target/release/$name',
        )
          ..createSync(recursive: true)
          ..writeAsBytesSync(const [1]);

        final found = findFirstExistingOdbcEnginePath(
          cwd: cwdRoot.path,
          packageRoot: pkgRoot.path,
        );
        expect(found, isNotNull);
        expect(
          FileSystemEntity.identicalSync(found!, cwdLib.path),
          isTrue,
          reason: 'cwd local release must win over package-root release',
        );
        expect(
          FileSystemEntity.identicalSync(found, pkgLib.path),
          isFalse,
        );
      },
    );

    test(
      'findFirstExistingOdbcEnginePath_uses_package_root_when_cwd_empty',
      () {
        final temp = Directory.systemTemp.createTempSync('odbc_loader_pkg_');
        addTearDown(() => temp.deleteSync(recursive: true));

        final cwdRoot = Directory('${temp.path}/cwd')..createSync();
        final pkgRoot = Directory('${temp.path}/pkg')..createSync();
        final name = odbcEngineLibraryFileName();

        final pkgLib = File(
          '${pkgRoot.path}/native/target/release/$name',
        )
          ..createSync(recursive: true)
          ..writeAsBytesSync(const [1]);

        final found = findFirstExistingOdbcEnginePath(
          cwd: cwdRoot.path,
          packageRoot: pkgRoot.path,
        );
        expect(found, isNotNull);
        expect(
          FileSystemEntity.identicalSync(found!, pkgLib.path),
          isTrue,
        );
      },
    );

    test(
      'findFirstExistingOdbcEnginePath_prefers_workspace_over_crate_local',
      () {
        final temp = Directory.systemTemp.createTempSync('odbc_loader_ws_');
        addTearDown(() => temp.deleteSync(recursive: true));
        final name = odbcEngineLibraryFileName();

        final workspace = File(
          '${temp.path}/native/target/release/$name',
        )
          ..createSync(recursive: true)
          ..writeAsBytesSync(const [0]);
        File('${temp.path}/native/odbc_engine/target/release/$name')
          ..createSync(recursive: true)
          ..writeAsBytesSync(const [1]);

        final found = findFirstExistingOdbcEnginePath(
          cwd: temp.path,
          packageRoot: temp.path,
        );
        expect(found, isNotNull);
        expect(
          FileSystemEntity.identicalSync(found!, workspace.path),
          isTrue,
        );
      },
    );

    test(
      'findFirstExistingOdbcEnginePath_returns_null_when_no_local_build',
      () {
        final temp = Directory.systemTemp.createTempSync('odbc_loader_none_');
        addTearDown(() => temp.deleteSync(recursive: true));
        expect(
          findFirstExistingOdbcEnginePath(
            cwd: temp.path,
            packageRoot: temp.path,
          ),
          isNull,
        );
      },
    );

    test(
      'loadOdbcLibrary_uses_local_path_before_falling_through',
      () {
        final root = findOdbcPackageRoot();
        expect(root, isNotNull);
        final local = findFirstExistingOdbcEnginePath(
          cwd: Directory.current.path,
          packageRoot: root,
        );
        if (local == null) {
          markTestSkipped('No local release build available');
          return;
        }
        // Contract: when a local release exists, loadOdbcLibrary must succeed
        // without depending solely on package: Native Assets / PATH.
        expect(loadOdbcLibrary, returnsNormally);
        expect(
          File(local).existsSync(),
          isTrue,
          reason: 'local candidate used by loadOdbcLibrary step 1',
        );
      },
    );

    test('preferLocalOdbcEngineBuild_reads_env', () {
      expect(
        preferLocalOdbcEngineBuild(
          const {'ODBC_FAST_PREFER_LOCAL_BUILD': 'true'},
        ),
        isTrue,
      );
      expect(
        preferLocalOdbcEngineBuild(const {'ODBC_FAST_PREFER_LOCAL_BUILD': '1'}),
        isFalse,
      );
      expect(preferLocalOdbcEngineBuild(const {}), isFalse);
    });

    test('chooseLocalOrCachedLibraryPath_prefers_local_when_flag_set', () {
      final chosen = chooseLocalOrCachedLibraryPath(
        localPath: r'D:\local\odbc_engine.dll',
        cachedPath: r'D:\cache\odbc_engine.dll',
        preferLocal: true,
        modifiedAt: (_) => DateTime.utc(2020),
      );
      expect(chosen, r'D:\local\odbc_engine.dll');
    });

    test('chooseLocalOrCachedLibraryPath_prefers_newer_cache', () {
      final chosen = chooseLocalOrCachedLibraryPath(
        localPath: r'D:\local\odbc_engine.dll',
        cachedPath: r'D:\cache\odbc_engine.dll',
        modifiedAt: (path) {
          if (path.contains('cache')) {
            return DateTime.utc(2024);
          }
          return DateTime.utc(2020);
        },
      );
      expect(chosen, r'D:\cache\odbc_engine.dll');
    });

    test('chooseLocalOrCachedLibraryPath_prefers_local_on_tie', () {
      final chosen = chooseLocalOrCachedLibraryPath(
        localPath: r'D:\local\odbc_engine.dll',
        cachedPath: r'D:\cache\odbc_engine.dll',
        modifiedAt: (_) => DateTime.utc(2024),
      );
      expect(chosen, r'D:\local\odbc_engine.dll');
    });

    test(
      'resolvePreferredOdbcEngineFilePath_uses_prefer_local_over_newer_cache',
      () {
        final temp = Directory.systemTemp.createTempSync('odbc_loader_pref_');
        addTearDown(() => temp.deleteSync(recursive: true));
        final name = odbcEngineLibraryFileName();

        final local = File('${temp.path}/native/target/release/$name')
          ..createSync(recursive: true)
          ..writeAsBytesSync(const [0])
          ..setLastModifiedSync(DateTime.utc(2020));

        final home = Directory('${temp.path}/home')..createSync();
        final platformDir = Platform.isWindows ? 'windows_x64' : 'linux_x64';
        final cacheFile = File(
          '${home.path}/.cache/odbc_fast/$platformDir/$name',
        )
          ..createSync(recursive: true)
          ..writeAsBytesSync(const [1])
          ..setLastModifiedSync(DateTime.utc(2025));

        final preferred = resolvePreferredOdbcEngineFilePath(
          cwd: temp.path,
          packageRoot: temp.path,
          environment: {
            'HOME': home.path,
            'USERPROFILE': home.path,
            'ODBC_FAST_PREFER_LOCAL_BUILD': 'true',
          },
        );
        expect(preferred, isNotNull);
        expect(
          FileSystemEntity.identicalSync(preferred!, local.path),
          isTrue,
        );
        // Newer cache must not win when prefer-local is set.
        expect(
          FileSystemEntity.identicalSync(preferred, cacheFile.path),
          isFalse,
        );
      },
    );
  });
}
