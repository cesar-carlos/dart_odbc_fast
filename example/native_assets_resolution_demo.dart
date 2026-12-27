// Probe the development/cache candidate used by the runtime loader.
import 'dart:io';

import 'package:odbc_fast/odbc_fast.dart';
import 'package:odbc_fast/odbc_fast_native.dart';

import 'common.dart';

void main() {
  final env = Platform.environment;
  reportExampleProgress(
    'Native library resolution (first match wins)\n'
    '1. ODBC_FAST_NATIVE_LIBRARY override\n'
    '2. Deployed dart build cli bundle (lib/)\n'
    '3. Local release or installed package version cache\n'
    '4. System loader (PATH or LD_LIBRARY_PATH)\n'
    'ODBC_FAST_PREFER_LOCAL_BUILD=${preferLocalOdbcEngineBuild()}\n'
    'ODBC_FAST_SKIP_DOWNLOAD=${env['ODBC_FAST_SKIP_DOWNLOAD'] == 'true'}',
  );
  final preferred =
      resolvePreferredOdbcEngineFilePath(cwd: Directory.current.path);
  reportExampleProgress(
    'Preferred on-disk path (step 3 only): ${preferred ?? "(none)"}',
  );

  try {
    final native = OdbcNative();
    try {
      if (!native.init()) throw StateError('Native initialization failed.');
      reportExampleProgress(
        'Native engine loaded: ${native.getVersion() ?? "unknown"}',
      );
    } finally {
      native.dispose();
    }
  } on Object catch (error, stack) {
    reportExampleError(error, 'load native engine (see doc/BUILD.md)');
    AppLogger.fine('Native probe failure stack: $stack');
  }
}
