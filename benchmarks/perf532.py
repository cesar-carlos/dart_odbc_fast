"""From the candidate, after pub get in both trees and cargo build --release
--locked -p odbc_engine under native/, run:

python benchmarks/perf532.py OLD_ROOT OUT
python benchmarks/perf532.py OLD_ROOT OUT OLD_NATIVE_LIBRARY NEW_NATIVE_LIBRARY

Use 9a72fd9 for OLD_ROOT. The second form also requires ODBC_TEST_DSN for
one disposable database and ODBC_BENCH_DB in postgres,mssql,mysql,oracle,sqlite.
SQL Server additionally uses a separate session-local procedure per client.
Use ODBC_BENCH_ROTATE=1 with a separate OUT to reopen and warm a new
connection every three SELECT pairs before timing the query.
Use ODBC_BENCH_CONTROL=1 in a separate OUT for same-version controls and
a crossover comparison matched by client launch position and sample number.
"""
import csv
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

from perf511 import summarize

root = Path(__file__).resolve().parents[1]
bench = root / 'benchmarks'


def compile_client(tree, source, target):
    config = tree / '.dart_tool/package_config.json'
    subprocess.run([shutil.which('dart'), 'compile', 'exe', f'--packages={config}',
                    source, '-o', target], cwd=out, check=True)


def build():
    # Same AOT process, different row readers and bulk builders. Use shared
    # metadata types, lazy mode and the unchanged generic cell parser.
    protocol = old / 'lib/infrastructure/native/protocol'
    prefix = 'package:odbc_fast/infrastructure/native/protocol/'
    for path in [*protocol.glob('bulk_insert_builder*.dart'),
                 protocol / 'binary_protocol_row_major.dart',
                 protocol / 'binary_protocol_reader.dart']:
        s = path.read_text(encoding='utf8').replace(
            prefix + 'binary_protocol_reader.dart', 'binary_protocol_reader.dart')
        (out / path.name).write_text(s, encoding='utf8')
    source = (bench / 'perf532.dart').read_text(encoding='utf8')
    for file in ('binary_protocol_row_major.dart', 'bulk_insert_builder.dart'):
        source = source.replace(prefix + file, file)
    (out / 'baseline.dart').write_text(source, encoding='utf8')
    (out / 'client.dart').write_text(f"""import '{(bench / 'perf532.dart').as_uri()}';
import 'baseline.dart' as old;
import 'binary_protocol_row_major.dart' as rows;
void main() => measure(rows.parseRowMajorV1, old.prepare);
""", encoding='utf8')
    compile_client(root, out / 'client.dart', out / 'cells.exe')
    release = Path(os.getenv('CARGO_TARGET_DIR', root / 'native/target')) / 'release'
    subprocess.run(['rustc', '--edition=2021', '-C', 'opt-level=3',
                    '-L', f'dependency={release / "deps"}',
                    '--extern', f'odbc_engine={release / "libodbc_engine.rlib"}',
                    bench / 'perf532_mult.rs', '-o', out / 'mult.exe'], check=True)


def micro():
    build()
    for name in ('cells', 'mult'):
        data = {}
        raw = subprocess.check_output([out / (name + '.exe')], text=True)
        (out / (name + '.csv')).write_text(raw, encoding='utf8')
        for key, _, a, b in csv.reader(raw.splitlines()):
            left, right = data.setdefault(key, ([], []))
            left.append(float(a))
            right.append(float(b))
        save(name, data)


def save(name, data):
    result = {key: summarize(*pair) for key, pair in data.items()}
    (out / (name + '.json')).write_text(json.dumps(result, indent=2) + '\n')


def live():
    if not os.getenv('ODBC_TEST_DSN'):
        raise RuntimeError('Missing disposable ODBC_TEST_DSN')
    name = os.environ['ODBC_BENCH_DB']
    if name not in ('postgres', 'mssql', 'mysql', 'oracle', 'sqlite'):
        raise ValueError('Unsupported database')
    cmd = [sys.executable, bench / 'perf510_fetch.py']
    for label, tree, library in zip(('old', 'new'), (old, root), sys.argv[3:]):
        target = out / (label + '.exe')
        source = bench / 'perf532_live.dart'
        # All five databases can share an AOT build within this comparison.
        inputs = [source, tree / '.dart_tool/package_config.json',
                  *(tree / 'lib').rglob('*.dart')]
        if not target.exists() or any(p.stat().st_mtime_ns > target.stat().st_mtime_ns
                                      for p in inputs):
            compile_client(tree, source, target)
        cmd.extend([target, Path(library).resolve()])
    runner, old_client, new_client = cmd[:2], cmd[2:4], cmd[4:]
    if os.getenv('ODBC_BENCH_CONTROL') == '1':
        paired('aa', runner + old_client + old_client)
        ba = paired('ba', runner + new_client + old_client)
        ab = paired('ab', cmd)
        paired('bb', runner + new_client + new_client)
        crossover(ab, ba)
    else:
        paired(name, cmd)


def paired(name, cmd):
    pairs = {}
    observations = []
    for order in ([], ['--reverse']):
        raw = subprocess.check_output(cmd + order)
        (out / f'{name}-{len(order)}.json').write_bytes(raw)
        a, b = json.loads(raw)
        observations.append((a, b))
        for key in a:
            x, y = pairs.setdefault(key, ([], []))
            x.extend(a[key])
            y.extend(b[key])
    save(name, pairs)
    return observations


def crossover(ab, ba):
    # Independent connections can have very different fetch speeds even with
    # identical clients. Match the same launch slot across two opposite runs.
    for order, ((old_first, new_second), (new_first, old_second)) in enumerate(
            zip(ab, ba)):
        pairs = {key: (old_first[key] + old_second[key],
                       new_first[key] + new_second[key]) for key in old_first}
        save(f'cross_{order}', pairs)


if __name__ == '__main__':
    if len(sys.argv) not in (3, 5):
        sys.exit(__doc__)
    old, out = [Path(p).resolve() for p in sys.argv[1:3]]
    out.mkdir(parents=True, exist_ok=True)
    if len(sys.argv) == 3:
        micro()
    else:
        live()
