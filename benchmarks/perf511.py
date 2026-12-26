"""Compare v5.1.0 to this tree. Use an isolated SQL Server ODBC_TEST_DSN.

Run dart pub get --enforce-lockfile and cargo build --release --locked
in each checkout (Cargo from native/). Use separate target directories.
Then run python benchmarks/perf511.py OLD NEW OLD_LIBRARY NEW_LIBRARY OUT.
"""
import json
import math
import os
import shutil
from pathlib import Path
from statistics import median
import subprocess
import sys
from tempfile import TemporaryDirectory


def build(old, new, work):
    dart = shutil.which('dart')
    if not dart:
        raise RuntimeError('Dart SDK required on PATH')
    bench = new / 'benchmarks'
    subprocess.run([sys.executable, bench / 'perf510_cells.py', old,
                    work / 'paired'], check=True)
    for tree, source, name in [
        (old, bench / 'perf510_fetch.dart', 'a'),
        (new, bench / 'perf510_fetch.dart', 'b'),
        (new, work / 'paired' / 'paired.dart', 'paired'),
    ]:
        config = tree / '.dart_tool' / 'package_config.json'
        subprocess.run([dart, 'compile', 'exe', f'--packages={config}', source,
                        '-o', work / (name + '.exe')], cwd=work, check=True)


def summarize(a, b):
    n = len(a)
    if n != len(b) or n not in (30, 42, 70):
        raise ValueError('Incomplete pairs')
    changes = [100 * (y / x - 1) for x, y in zip(a, b)]
    ordered = sorted(changes)
    # Nominal 95% interval for the paired median via binomial order statistics.
    k = max(i for i in range(n)
            if sum(math.comb(n, j) for j in range(i)) / 2**n <= 0.025)
    p95 = math.ceil(n * 0.95) - 1
    return dict(pairs=n, median_us=[median(a), median(b)],
                p95_us=[sorted(a)[p95], sorted(b)[p95]],
                change_pct=round(median(changes), 2),
                ci95=[round(ordered[k], 2), round(ordered[-1-k], 2)],
                by_order=[round(median(part), 2) for part in
                          (changes[:n//2], changes[n//2:])])


def measure(new, old_lib, new_lib, out, work):
    env = dict(os.environ, ODBC_BENCH_511='1')
    for mode, command in [
        ('cells', [work / 'paired.exe']),
        ('sql', [sys.executable, new / 'benchmarks' / 'perf510_fetch.py',
                 work / 'a.exe', old_lib, work / 'b.exe', new_lib]),
    ]:
        pairs = {}
        for order, args in [('forward', []), ('reverse', ['--reverse'])]:
            print(mode, order, flush=True)
            raw = subprocess.check_output(command + args, env=env)
            (out / f'{mode}-{order}.json').write_bytes(raw)
            values = json.loads(raw)
            if mode == 'sql':
                a, b = values
                values = {key: [a[key], b[key]] for key in a}
            for key, (a, b) in values.items():
                x, y = pairs.setdefault(key, ([], []))
                x.extend(a)
                y.extend(b)
        result = {key: summarize(*samples) for key, samples in pairs.items()}
        (out / f'{mode}.json').write_text(json.dumps(result, indent=2) + '\n')


if __name__ == '__main__':
    if len(sys.argv) not in (6, 7):
        sys.exit('Expected OLD NEW OLD_LIBRARY NEW_LIBRARY OUT [PREBUILT_DIR]')
    old, new, old_lib, new_lib, out = [Path(p).resolve() for p in sys.argv[1:6]]
    if not os.environ.get('ODBC_TEST_DSN'):
        sys.exit('Set ODBC_TEST_DSN for a disposable SQL Server database')
    out.mkdir(parents=True, exist_ok=True)
    if len(sys.argv) == 7:
        measure(new, old_lib, new_lib, out, Path(sys.argv[6]).resolve())
    else:
        with TemporaryDirectory() as tmp:
            build(old, new, Path(tmp))
            measure(new, old_lib, new_lib, out, Path(tmp))
