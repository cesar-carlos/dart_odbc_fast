import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:crypto/crypto.dart';
import 'package:odbc_fast/src/native_assets/native_library_resolver.dart';
import 'package:test/test.dart';

class _LocalClient implements HttpClient {
  _LocalClient(this.client, this.port, this.offline);
  final HttpClient client;
  final int port;
  final bool offline;
  @override
  Future<HttpClientRequest> getUrl(Uri url) {
    if (offline) throw const SocketException('offline');
    return client.getUrl(Uri.http('127.0.0.1:$port', url.path));
  }

  @override
  set connectionTimeout(Duration? value) => client.connectionTimeout = value;
  @override
  set idleTimeout(Duration value) => client.idleTimeout = value;
  @override
  void close({bool force = false}) => client.close(force: force);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const bytes = [0, 1, 255, 4];
  final digest = sha256.convert(bytes).toString();
  for (final (scenario, statuses, checksum, success) in [
    ('valid', [200, 200], digest, true),
    ('legacy', [200, 404], '', true),
    ('corrupt', [200, 200], '0' * 64, false),
    ('malformed', [200, 200], 'invalid', false),
    ('checksum_unavailable', [200, 503], '', false),
    ('missing', [404], '', false),
    ('transient', [503, 200, 200], digest, true),
    ('exhausted', [503, 503, 503], '', false),
    ('offline', <int>[], '', false),
  ]) {
    test('should_handle_${scenario}_asset_without_contacting_github', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final home = await Directory.systemTemp.createTemp('odbc-asset-');
      addTearDown(() => home.delete(recursive: true));
      // An absolute URI resolves under this private directory on both OSes.
      final version = home.uri.toString();
      expect(cacheDirectory(version).toFilePath(), startsWith(home.path));
      final paths = <String>[];
      server.listen((request) async {
        final index = paths.length;
        paths.add(request.uri.path);
        final response = request.response
          ..statusCode = index < statuses.length ? statuses[index] : 500;
        if (response.statusCode == 200) {
          if (request.uri.path.endsWith('.sha256')) {
            response.write('$checksum  fake.dll');
          } else {
            response.add(bytes);
          }
        }
        await response.close();
      });
      final clients =
          List.generate(3, (_) => HttpClient()..findProxy = (_) => 'DIRECT');
      addTearDown(() {
        for (final c in clients) {
          c.close(force: true);
        }
      });
      var attempts = 0;
      final result = await HttpOverrides.runZoned(
        () => downloadFromGitHub(
          os: OS.windows,
          arch: Architecture.x64,
          libName: 'fake.dll',
          version: version,
        ),
        createHttpClient: (_) => _LocalClient(
          clients[attempts++],
          server.port,
          scenario == 'offline',
        ),
      );
      expect(paths, hasLength(statuses.length));
      if (scenario == 'offline') expect(attempts, 3);
      if (success) {
        expect(File.fromUri(result!).readAsBytesSync(), bytes);
        expect(paths.last, endsWith('/fake.dll.sha256'));
      } else {
        expect(result, isNull);
        expect(home.listSync(recursive: true).whereType<File>(), isEmpty);
      }
    });
  }
  test('should_avoid_network_for_missing_version_or_unsupported_architecture',
      () async {
    for (final (version, arch) in [
      ('', Architecture.x64),
      ('1.0.0', Architecture.arm64),
    ]) {
      expect(
        await downloadFromGitHub(
          os: OS.linux,
          arch: arch,
          libName: 'engine.so',
          version: version,
        ),
        isNull,
      );
    }
  });
}
