"""Run two parser revisions inside one Dart AOT process, sharing domain types."""
from pathlib import Path
import sys


baseline, destination = map(Path, sys.argv[1:])
destination.mkdir(parents=True, exist_ok=True)
prefix = 'package:odbc_fast/infrastructure/native/protocol/'
files = ['binary_protocol_columnar.dart', 'binary_protocol_cell_decode.dart',
         'protocol_ascii_parse.dart']
for name in files:
    source = (baseline / 'lib/infrastructure/native/protocol' / name).read_text(encoding='utf8')
    for dep in files:
        source = source.replace(prefix + dep, dep)
    (destination / name).write_text(source, encoding='utf8')

(destination / 'cells.dart').write_bytes(Path(__file__).with_suffix('.dart').read_bytes())
(destination / 'paired.dart').write_text('''import 'package:odbc_fast/infrastructure/native/protocol/binary_protocol_columnar.dart';
import 'binary_protocol_columnar.dart' as old;
import 'cells.dart' show measureCells;

void main(List<String> args) => measureCells(
  [old.parseColumnarV2ToTyped, parseColumnarV2ToTyped],
  reverse: args.contains('--reverse'),
);
''', encoding='utf8')
