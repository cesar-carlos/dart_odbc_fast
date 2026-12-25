"""Build a paired, standalone UTF-16 benchmark from the two engine sources."""
from pathlib import Path
import sys


def fragment(root, file, start, end):
    text = (Path(root) / 'native/odbc_engine/src/engine' / file).read_text(encoding='utf8')
    return text[text.index(start):text.index(end, text.index(start))]


before, after, output = sys.argv[1:]
parts = []
for tree, name in [(before, 'append_utf8'), (after, 'alternative')]:
    check = fragment(tree, 'wide_text.rs', '#[inline]\npub(crate) fn is_ascii_wide', '#[cfg(test)]')
    body = fragment(tree, 'core/columnar_fetch/packed.rs', 'fn append_utf8', 'pub(crate) fn fetch_encoded')
    if 'is_ascii_wide(' not in body:
        check = ''
    parts.append(f'mod {name} {{\n' + check +
                 body.replace('crate::engine::wide_text::', '').replace('fn append_utf8', 'pub fn run') +
                 f'}}\nuse {name}::run as {name};\n')
parts.append(Path(__file__).with_suffix('.rs').read_text(encoding='utf8'))
Path(output).write_text('\n'.join(parts), encoding='utf8')
