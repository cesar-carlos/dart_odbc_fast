import 'dart:io';

import 'package:test/test.dart';

String _readRepoFile(String relativePath) {
  final path = relativePath.split('/').join(Platform.pathSeparator);
  return File(path).readAsStringSync();
}

Iterable<String> _localMarkdownLinkTargets(String content) sync* {
  final links = RegExp(r'\]\(([^)#]+)(?:#[^)]*)?\)');
  for (final match in links.allMatches(content)) {
    final target = match.group(1)!.trim();
    if (target.startsWith('http:') ||
        target.startsWith('https:') ||
        target.startsWith('mailto:') ||
        target.startsWith('<')) {
      continue;
    }
    yield target;
  }
}

Iterable<File> _repositoryMarkdownFiles(Directory root) sync* {
  for (final entity in root.listSync(followLinks: false)) {
    final name = entity.uri.pathSegments.where((part) => part.isNotEmpty).last;
    if (entity is Directory) {
      // Tooling caches and build outputs are not project documentation.
      if (name.startsWith('.') || name == 'build' || name == 'target') continue;
      yield* _repositoryMarkdownFiles(entity);
    } else if (entity is File && name.endsWith('.md')) {
      yield entity;
    }
  }
}

void main() {
  group('documentation contract', () {
    test('should_ignore_generated_docs_when_scanning_repository', () {
      final root = Directory.systemTemp.createTempSync('odbc-docs-');
      addTearDown(() => root.deleteSync(recursive: true));
      for (final relative in [
        'README.md',
        'doc/guide.md',
        'native/doc/guide.md',
        '.dart_tool/skills/example.md',
        '.tmp/example.md',
        'native/target/generated.md',
        'build/generated.md',
      ]) {
        final file = File.fromUri(root.uri.resolve(relative));
        file.parent.createSync(recursive: true);
        file.writeAsStringSync('[missing](missing.md)');
      }

      expect(
        _repositoryMarkdownFiles(root).map((file) => file.uri),
        unorderedEquals([
          root.uri.resolve('README.md'),
          root.uri.resolve('doc/guide.md'),
          root.uri.resolve('native/doc/guide.md'),
        ]),
      );
    });

    test('should_make_each_feature_guide_reachable_from_the_agent_index', () {
      const index = 'doc/Features/README.md';
      final entry = _localMarkdownLinkTargets(_readRepoFile('AGENTS.md'));
      expect(entry, contains(index));
      final targets = _localMarkdownLinkTargets(_readRepoFile(index)).toSet();
      final guides = Directory('doc/Features')
          .listSync()
          .whereType<File>()
          .map((file) => file.uri.pathSegments.last)
          .where((name) => name.endsWith('.md') && name != 'README.md');
      expect(guides, isNotEmpty);
      for (final guide in guides) {
        expect(targets, contains(guide),
            reason: '$guide is missing from $index');
      }
    });

    test('should_index_scoped_rules_and_keep_only_shared_rules_global', () {
      const index = 'rules_index.mdc';
      final rules = Directory('.cursor/rules')
          .listSync()
          .whereType<File>()
          .where((file) => file.path.endsWith('.mdc'));
      final selection = _readRepoFile('.cursor/rules/$index');
      final global = <String>[];
      for (final rule in rules) {
        final name = rule.uri.pathSegments.last;
        if (name != index) {
          expect(selection, contains('`$name`'), reason: 'Unindexed $name');
        }
        final scope = RegExp(
          r'^alwaysApply: (true|false)\r?$',
          multiLine: true,
        ).firstMatch(rule.readAsStringSync());
        expect(scope, isNotNull, reason: 'Missing scope for $name');
        if (scope?[1] == 'true') global.add(name);
      }
      expect(
        global,
        unorderedEquals([index, 'general_rules.mdc', 'error_handling.mdc']),
      );
    });

    test('should_keep_capability_docs_aligned_with_current_surface', () {
      final capabilities = _readRepoFile('doc/CAPABILITIES_v3.md');
      final typeMapping = _readRepoFile('doc/notes/TYPE_MAPPING.md');
      final pending = _readRepoFile('doc/Features/PENDING_IMPLEMENTATIONS.md');

      expect(capabilities, contains('`SqlDataType` input options'));
      expect(capabilities, contains('ResultEncoding.columnar'));
      expect(capabilities, contains('ResultEncoding.columnarCompressed'));
      expect(capabilities, contains('3.1.2'));

      expect(typeMapping, contains('### 3.1.2 Directional capability matrix'));
      expect(
        typeMapping,
        contains('DIRECTED_PARAM|binary_out_inout_not_implemented'),
      );
      expect(typeMapping, contains('ParamValueRefCursorOut'));
      expect(typeMapping, contains('TVP_DESIGN_GATE.md'));

      expect(pending, contains('## 1. Recursos implementados'));
      expect(
          pending, contains('## 2. Validação operacional e testes opcionais'));
      expect(pending, contains('## 3. Itens adiados por decisão de produto'));
      expect(pending, contains('Certificação com drivers reais'));
    });

    test('should_list_each_public_sql_type_once_in_the_input_tables', () {
      final types = _readRepoFile('lib/domain/types/sql_data_type.dart');
      final publicTypes = RegExp(
        r'(?:factory SqlDataType\.|static const SqlDataType )(\w+)',
      ).allMatches(types).map((match) => match[1]);
      final mapping = _readRepoFile('doc/notes/TYPE_MAPPING.md');
      final documented = RegExp(
        r'^\| `SqlDataType\.(\w+)',
        multiLine: true,
      ).allMatches(mapping).map((match) => match[1]);

      expect(publicTypes, isNotEmpty);
      expect(documented, unorderedEquals(publicTypes));
    });

    test('should_document_manual_live_flags_without_making_them_default', () {
      final pending = _readRepoFile('doc/Features/PENDING_IMPLEMENTATIONS.md');
      final testing = _readRepoFile('doc/TESTING.md');

      expect(testing, contains('## Canonical opt-in environment variables'));
      expect(testing, contains('E2E_PG_DIRECTED_OUT'));
      expect(testing, contains('E2E_MSSQL_DIRECTED_OUT'));
      expect(testing, contains('E2E_MSSQL_DIRECTED_OUT_MULTI'));
      expect(testing, contains('E2E_ORACLE_REFCURSOR'));
      expect(testing, contains('ENABLE_MSDTC_XA_TESTS'));
      expect(testing, contains('ENABLE_E2E_TESTS'));
      expect(testing, contains('ODBC_EXAMPLE_DISABLE_DSN'));

      expect(pending, contains('doc/TESTING.md'));
      expect(
        pending,
        contains('../TESTING.md#canonical-opt-in-environment-variables'),
      );
    });

    test('should_keep_example_readme_links_pointing_to_existing_files', () {
      final exampleReadme = _readRepoFile('example/README.md');
      final dartLinks = RegExp(r'\]\(([^)]+\.dart)\)')
          .allMatches(exampleReadme)
          .map((match) => match.group(1)!)
          .toSet();

      expect(dartLinks, isNotEmpty);
      for (final link in dartLinks) {
        final path = link.split('/').join(Platform.pathSeparator);
        expect(
          File('example${Platform.pathSeparator}$path').existsSync(),
          isTrue,
          reason: 'example/README.md links to missing file "$link"',
        );
      }
    });

    test('should_catalogue_every_example_entrypoint', () {
      final catalogue = _readRepoFile('example/README.md');
      final examples = Directory('example').listSync().whereType<File>().where(
            (file) => file.path.endsWith('.dart'),
          );
      for (final example in examples) {
        final name = example.uri.pathSegments.last;
        expect(catalogue, contains(']($name)'), reason: '$name is not indexed');
      }
    });

    test('should_keep_documented_example_commands_resolvable', () {
      final command = RegExp(r'dart run (example/[a-z0-9_]+\.dart)');
      for (final path in [
        'README.md',
        'example/README.md',
        'doc/PERFORMANCE.md',
      ]) {
        for (final match in command.allMatches(_readRepoFile(path))) {
          expect(File(match.group(1)!).existsSync(), isTrue, reason: path);
        }
      }
    });

    test('should_keep_local_markdown_links_resolvable', () {
      final markdownFiles = _repositoryMarkdownFiles(Directory.current);

      for (final markdownFile in markdownFiles) {
        final sourceDirectory = markdownFile.parent.path;
        for (final target in _localMarkdownLinkTargets(
          markdownFile.readAsStringSync(),
        )) {
          final targetPath = target.split('/').join(Platform.pathSeparator);
          final resolved = File(
            '$sourceDirectory${Platform.pathSeparator}$targetPath',
          );
          expect(
            resolved.existsSync() || Directory(resolved.path).existsSync(),
            isTrue,
            reason: '${markdownFile.path} links to missing target "$target"',
          );
        }
      }
    });

    test('should_keep_dsn_free_docs_and_example_tests_in_ci', () {
      final ci = _readRepoFile('.github/workflows/ci.yml');

      expect(ci, contains('ODBC_EXAMPLE_DISABLE_DSN: "1"'));
      expect(ci, contains('dart test test/documentation test/example'));
    });

    test('should_keep_readme_on_current_package_line', () {
      final readme = _readRepoFile('README.md');
      final manifest = _readRepoFile('pubspec.yaml');
      final version = RegExp(r'^version: (\S+)', multiLine: true)
          .firstMatch(manifest)!
          .group(1)!;
      expect(readme, contains('**$version**'));
      expect(readme, contains('odbc_fast: ^$version'));
      expect(readme, contains('odbc_fast_native.dart'));
      expect(readme, contains('doc/README.md'));
      expect(readme, isNot(contains("What's New in 3.10.x")));
      expect(readme, isNot(contains('odbc_fast: ^3.10.1')));
      expect(readme, isNot(contains('odbc_fast: ^4.4.0')));
      expect(readme, isNot(contains('odbc_fast: ^4.5.0')));
      expect(readme, isNot(contains('odbc_fast: ^4.5.1')));
      expect(readme, isNot(contains('92 functions')));
      expect(readme, isNot(contains('executeQueryMultiParams,')));
      expect(
        readme,
        isNot(contains('executeQueryParams` (deprecated untyped)')),
      );
      expect(readme, contains('executeQueryMultiParamValues'));
      expect(readme, contains('runInXaTransaction'));
    });

    test('should_validate_pub_changelog_without_changing_history', () {
      final before = _readRepoFile('CHANGELOG.md');
      final result = Process.runSync(
        Platform.isWindows ? 'python' : 'python3',
        ['scripts/prepare_pub_changelog.py', '--require-ready'],
      );
      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(result.stdout, contains('pub.dev changelog:'));
      expect(_readRepoFile('CHANGELOG.md'), before);
      final publish = _readRepoFile('.github/workflows/publish.yml');
      expect(publish, contains('python3 scripts/prepare_pub_changelog.py'));
      expect(
        _readRepoFile('.github/workflows/release.yml'),
        contains('python3 scripts/prepare_pub_changelog.py --require-ready'),
      );
    });

    test('should_ship_dart_layer_architecture_doc', () {
      // Phase 4 PR4.4: doc/ARCHITECTURE.md mirrors the native engine's
      // architecture doc but documents only the Dart side. Verify the
      // file exists, is referenced from the README, and contains the
      // essential structural anchors so future renames don't silently
      // break the contract.
      final architecture = _readRepoFile('doc/ARCHITECTURE.md');
      expect(architecture, contains('Dart Layer Architecture'));
      expect(architecture, contains('Sealed `OdbcBackend`'));
      expect(architecture, contains('Sub-interfaces of `IOdbcService`'));
      expect(architecture, contains('Repository runners'));
      expect(architecture, contains('Event bus pipeline'));

      final readme = _readRepoFile('README.md');
      expect(readme, contains('doc/ARCHITECTURE.md'));
    });

    test('should_ship_codecov_threshold_and_ci_coverage_configs', () {
      // PR4.1: ensure the CI hardening configs ship alongside their docs so
      // future edits don't drop one of them silently.
      final codecov = _readRepoFile('.codecov.yml');
      expect(codecov, contains('target: 80%'));
      expect(codecov, contains('project'));
      expect(codecov, contains('patch'));
      expect(codecov, contains('if_not_found: failure'));

      final ci = _readRepoFile('.github/workflows/ci.yml');
      expect(ci, contains('secrets.CODECOV_TOKEN'));
      expect(ci, contains('disable_search: true'));
    });

    test('should_not_reintroduce_known_stale_feature_phrases', () {
      final paths = [
        'README.md',
        'doc/CAPABILITIES_v3.md',
        'doc/Features/PENDING_IMPLEMENTATIONS.md',
        'doc/notes/TYPE_MAPPING.md',
        'doc/notes/columnar_protocol_sketch.md',
        'doc/TESTING.md',
        'doc/PERFORMANCE.md',
        'doc/API_SURFACE.md',
      ];
      final stalePhrases = [
        'Phase 1 pending',
        'Phase 2 pending',
        'Phase 2 wiring',
        'still being rolled in',
        'production results remain row-major only',
        '27-kind',
        '27 total',
        'ABI estável (1.0)',
        'odbc_engine v3.5.x',
        '**92** funções',
        'Atualizado para v3.10.0',
        'maps that require atomic cross-category transitions',
        'tracked for v3.1',
      ];

      for (final path in paths) {
        final content = _readRepoFile(path);
        for (final phrase in stalePhrases) {
          expect(
            content,
            isNot(contains(phrase)),
            reason: '$path still contains stale phrase "$phrase"',
          );
        }
      }
    });

    test('should_index_each_exported_symbol_once_in_the_ffi_tables', () {
      final exports = _readRepoFile('native/odbc_engine/odbc_exports.def')
          .split('\n')
          .map((line) => line.trim())
          .where((line) => line.isNotEmpty && line != 'EXPORTS')
          .toList();
      final surface = _readRepoFile('doc/API_SURFACE.md');
      final ffi = surface.substring(
        surface.indexOf('## 1. FFI'),
        surface.indexOf('## 2. API Rust'),
      );
      final documented = RegExp(
        r'^\| `((?:odbc|otel)_\w+)',
        multiLine: true,
      ).allMatches(ffi).map((match) => match[1]);
      expect(exports, isNotEmpty);
      expect(documented, unorderedEquals(exports));
      expect(ffi, contains('**${exports.length} símbolos exportados**'));
    });

    test('should_document_abi_and_dart_buffer_contracts', () {
      final apiSurface = _readRepoFile('doc/API_SURFACE.md');

      expect(apiSurface, contains('ABI **1.1**'));
      expect(apiSurface, contains('odbc_release_buffer'));
      expect(apiSurface, contains('streamQueryBuffer'));
      expect(apiSurface, contains('recommendedResultEncoding'));
      expect(apiSurface, contains('zeroCopyResultThresholdBytes'));
      expect(apiSurface, contains('odbc_stream_start_batched'));
      expect(apiSurface, contains('odbc_stream_start_batched_options'));
      expect(apiSurface, contains('**32 KiB**'));
      expect(apiSurface, isNot(contains('**64 KiB**')));
    });

    test('should_document_current_mult_and_zero_copy_contracts', () {
      final apiSurface = _readRepoFile('doc/API_SURFACE.md');
      final performance = _readRepoFile('doc/PERFORMANCE.md');
      final zeroCopy = _readRepoFile('native/doc/zero_copy_ffi_evaluation.md');

      expect(apiSurface, contains('streamQueryMultiBatches'));
      expect(performance, contains('streamQueryMultiBatches'));
      expect(performance, contains('malloc.nativeFree'));
      expect(
        performance,
        isNot(contains('when `odbc_release_buffer` resolves')),
      );
      expect(zeroCopy, contains('Dart does not require it'));
      expect(
        zeroCopy,
        isNot(contains('and `odbc_release_buffer` available')),
      );
    });

    test('should_document_dual_barrels_in_architecture', () {
      final architecture = _readRepoFile('doc/ARCHITECTURE.md');
      expect(architecture, contains('odbc_fast_native.dart'));
      expect(architecture, contains('runInXaTransaction'));
      expect(
        architecture,
        isNot(contains('only entry point package consumers should')),
      );
      expect(
        architecture,
        isNot(contains('future emission point')),
      );
    });
  });
}
