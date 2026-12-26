import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:meta/meta.dart';
import 'package:odbc_fast/src/native_assets/native_library_override.dart';

/// Gets the platform-specific ODBC engine library name.
///
/// Returns 'odbc_engine.dll' on Windows or 'libodbc_engine.so' on Linux.
String _libraryName() {
  if (Platform.isWindows) {
    return 'odbc_engine.dll';
  }
  if (Platform.isLinux) {
    return 'libodbc_engine.so';
  }
  throw UnsupportedError('Platform not supported: ${Platform.operatingSystem}');
}

/// When true, a local release artifact wins over cache even if older.
bool preferLocalOdbcEngineBuild([Map<String, String>? environment]) {
  final env = environment ?? Platform.environment;
  return env['ODBC_FAST_PREFER_LOCAL_BUILD'] == 'true';
}

// The hook keys its cache by the resolved dependency, not the application.
// AOT deployments can lack a file-backed package configuration.
String? _resolvedOdbcRoot() {
  final library = Isolate.resolvePackageUriSync(
    Uri.parse('package:odbc_fast/odbc_fast.dart'),
  );
  if (library == null || !library.isScheme('file')) return null;
  return File.fromUri(library).parent.parent.path;
}

/// Finds the workspace for local builds, independently of the hook cache.
String? _findPackageRoot(String cwd) {
  var dir = Directory(cwd).absolute;
  while (true) {
    if (File('${dir.path}${Platform.pathSeparator}pubspec.yaml').existsSync()) {
      return dir.path;
    }
    final parent = dir.parent;
    if (parent.path == dir.path) {
      return null;
    }
    dir = parent;
  }
}

String? _existingPathUnderRoot(String root, String name, String sep) {
  final workspace = '$root${sep}native${sep}target${sep}release$sep$name';
  if (File(workspace).existsSync()) {
    return File(workspace).absolute.path;
  }
  final local =
      '$root${sep}native${sep}odbc_engine${sep}target${sep}release$sep$name';
  if (File(local).existsSync()) {
    return File(local).absolute.path;
  }
  return null;
}

DynamicLibrary? _tryLoadFromRoot(String root, String name, String sep) {
  final path = _existingPathUnderRoot(root, name, sep);
  if (path == null) {
    return null;
  }
  return DynamicLibrary.open(path);
}

String? _versionFromPubspec(String packageRoot) {
  final sep = Platform.pathSeparator;
  final pubspec = File('$packageRoot${sep}pubspec.yaml');
  if (!pubspec.existsSync()) {
    return null;
  }
  try {
    for (final line in pubspec.readAsLinesSync()) {
      final trimmed = line.trimLeft();
      if (trimmed.startsWith('#')) {
        continue;
      }
      if (trimmed.startsWith('version:')) {
        final raw = trimmed.substring('version:'.length).trim();
        final version = raw.split(RegExp(r'\s+#')).first.trim();
        return version.isEmpty ? null : version;
      }
    }
  } on FileSystemException {
    return null;
  }
  return null;
}

/// Hook cache path for the current host (x64 Windows/Linux only).
@visibleForTesting
String? odbcEngineCachedLibraryPath({
  required String libName,
  String? packageRoot,
  Map<String, String>? environment,
}) {
  final env = environment ?? Platform.environment;
  final home = env['HOME'] ?? env['USERPROFILE'];
  if (home == null) {
    return null;
  }

  final version = packageRoot == null ? null : _versionFromPubspec(packageRoot);
  final cacheBase = version == null || version.isEmpty
      ? '$home${Platform.pathSeparator}.cache${Platform.pathSeparator}'
          'odbc_fast'
      : '$home${Platform.pathSeparator}.cache${Platform.pathSeparator}'
          'odbc_fast${Platform.pathSeparator}$version';

  final platformDir = Platform.isWindows
      ? 'windows_x64'
      : Platform.isLinux
          ? 'linux_x64'
          : null;
  if (platformDir == null) {
    return null;
  }

  final cached = File(
    '$cacheBase${Platform.pathSeparator}$platformDir'
    '${Platform.pathSeparator}$libName',
  );
  if (!cached.existsSync()) {
    return null;
  }
  return cached.absolute.path;
}

/// Picks between local and cached paths using the same policy as
/// `lib/src/native_assets/native_library_resolver.dart` `chooseLocalOrCached`.
@visibleForTesting
String? chooseLocalOrCachedLibraryPath({
  required String? localPath,
  required String? cachedPath,
  bool preferLocal = false,
  DateTime Function(String path)? modifiedAt,
}) {
  DateTime mtime(String path) {
    if (modifiedAt != null) {
      return modifiedAt(path);
    }
    return File(path).lastModifiedSync();
  }

  if (preferLocal && localPath != null) {
    return localPath;
  }

  if (localPath != null && cachedPath != null) {
    final localTime = mtime(localPath);
    final cachedTime = mtime(cachedPath);
    if (!localTime.isBefore(cachedTime)) {
      return localPath;
    }
    return cachedPath;
  }

  return cachedPath ?? localPath;
}

/// Resolves a local build or the cache for the installed odbc_fast version.
/// An explicit [packageRoot] identifies the odbc_fast source tree.
String? resolvePreferredOdbcEngineFilePath({
  required String cwd,
  String? packageRoot,
  Map<String, String>? environment,
  DateTime Function(String path)? modifiedAt,
}) {
  final name = _libraryName();
  final localPath = findFirstExistingOdbcEnginePath(
    cwd: cwd,
    packageRoot: packageRoot ?? _findPackageRoot(cwd),
  );
  final cachedPath = odbcEngineCachedLibraryPath(
    libName: name,
    packageRoot: packageRoot ?? _resolvedOdbcRoot(),
    environment: environment,
  );
  return chooseLocalOrCachedLibraryPath(
    localPath: localPath,
    cachedPath: cachedPath,
    preferLocal: preferLocalOdbcEngineBuild(environment),
    modifiedAt: modifiedAt,
  );
}

// Platform.script can retain the launch spelling on Windows while
// Platform.resolvedExecutable uses the on-disk spelling. Ask the filesystem
// so a distinct file in a case-sensitive directory cannot qualify.
bool _isWindowsExecutable(File program, Uri script) {
  if (!Platform.isWindows ||
      !script.isScheme('file') ||
      script.hasQuery ||
      script.hasFragment ||
      !script.path.toLowerCase().endsWith('.exe')) {
    return false;
  }
  final launched = File.fromUri(script);
  return program.existsSync() &&
      launched.existsSync() &&
      FileSystemEntity.identicalSync(program.path, launched.path);
}

/// A CLI bundle stores native assets in lib/ alongside bin/, independently
/// of the working directory. Only look inside that specific layout.
@visibleForTesting
String? bundledOdbcEnginePath(String executable, Uri script) {
  final program = File(executable);
  final bin = program.parent;
  final folder = bin.uri.pathSegments.where((s) => s.isNotEmpty).lastOrNull;
  if ((Platform.isWindows ? folder?.toLowerCase() : folder) != 'bin') {
    return null;
  }
  final lib = bin.parent.uri.resolve('lib/');
  // Linux CLI bundles run an AOT shared object. A source run through
  // the SDK's bin/dart must never search the SDK's sibling lib/ folder.
  final name = program.uri.pathSegments.last;
  final linuxAot = Platform.isLinux &&
      script == lib.resolveUri(Uri(pathSegments: ['libdartaot$name.so']));
  if (script != program.uri &&
      !linuxAot &&
      !_isWindowsExecutable(program, script)) {
    return null;
  }
  final library = File.fromUri(lib.resolve(_libraryName()));
  return library.existsSync() ? library.path : null;
}

/// Explicit override, deployed CLI, development/cache, then system loader.
DynamicLibrary loadOdbcLibrary() {
  final explicit = explicitNativeLibraryUri();
  if (explicit != null) return DynamicLibrary.open(explicit.toFilePath());
  final bundled = bundledOdbcEnginePath(
    Platform.resolvedExecutable,
    Platform.script,
  );
  if (bundled != null) return DynamicLibrary.open(bundled);
  final name = _libraryName();
  final preferred = resolvePreferredOdbcEngineFilePath(
    cwd: Directory.current.path,
  );
  if (preferred != null) {
    return DynamicLibrary.open(preferred);
  }

  // DynamicLibrary.open expects a filesystem path, not a CodeAsset ID.
  // System - PATH/LD_LIBRARY_PATH
  try {
    return DynamicLibrary.open(name);
  } catch (e) {
    throw StateError(
      'ODBC engine library not found.\n\n'
      'Options:\n'
      '1. For development: Build Rust library first\n'
      '   cd native && cargo build --release\n\n'
      '2. Automatic download: Run "dart pub get" again\n'
      '   (Binary will be downloaded from GitHub Releases)\n\n'
      '3. Manual download: Get binary from GitHub Releases\n'
      '   https://github.com/cesar-carlos/dart_odbc_fast/releases\n\n'
      'Error: $e',
    );
  }
}

/// Loads the ODBC engine library from a specific file path.
///
/// The [path] must be a valid absolute or relative path to the library file.
///
/// Returns the loaded [DynamicLibrary] instance.
DynamicLibrary loadOdbcLibraryFromPath(String path) {
  return DynamicLibrary.open(path);
}

/// Attempts to load the ODBC engine library from application assets.
///
/// Native Assets are handled by `hook/build.dart` and resolved through
/// [loadOdbcLibrary]. Kept for API compatibility.
///
/// Returns the loaded [DynamicLibrary] if found, null otherwise.
DynamicLibrary? loadOdbcLibraryFromAssets() {
  return null;
}

/// Platform-specific ODBC engine file name (`odbc_engine.dll` / `libodbc_engine.so`).
@visibleForTesting
String odbcEngineLibraryFileName() => _libraryName();

/// Walks upward from [Directory.current] until `pubspec.yaml` is found.
@visibleForTesting
String? findOdbcPackageRoot() => _findPackageRoot(Directory.current.path);

/// Workspace then crate-local release paths under [root].
@visibleForTesting
List<String> odbcEngineLocalReleasePaths(String root) {
  final name = _libraryName();
  final sep = Platform.pathSeparator;
  return [
    '$root${sep}native${sep}target${sep}release$sep$name',
    '$root${sep}native${sep}odbc_engine${sep}target${sep}release$sep$name',
  ];
}

/// First existing local release path: [cwd] before [packageRoot], workspace
/// before crate-local. Does not consult Native Assets or PATH.
@visibleForTesting
String? findFirstExistingOdbcEnginePath({
  required String cwd,
  String? packageRoot,
}) {
  final name = _libraryName();
  final sep = Platform.pathSeparator;
  final fromCwd = _existingPathUnderRoot(cwd, name, sep);
  if (fromCwd != null) {
    return fromCwd;
  }
  if (packageRoot != null && packageRoot != cwd) {
    return _existingPathUnderRoot(packageRoot, name, sep);
  }
  return null;
}

/// Tries dev release paths under [root] without falling back to system PATH.
@visibleForTesting
DynamicLibrary? tryLoadOdbcEngineFromProjectRoot(String root) {
  return _tryLoadFromRoot(root, _libraryName(), Platform.pathSeparator);
}
