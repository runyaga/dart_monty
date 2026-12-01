#!/usr/bin/env python3
"""Extract worker exports, or compare them with tool/native-symbols.txt."""

import argparse
import difflib
import re
import sys
from pathlib import Path


# Both spellings export a symbol. export_name has no parser here, so it fails loudly.
ATTRIBUTE = re.compile(r'#\s*\[\s*(?:unsafe\s*\(\s*no_mangle\s*\)|no_mangle|unsafe\s*\(\s*export_name\b[^\]]*\)|export_name\b[^\]]*)\s*\]')
FUNCTION = re.compile(
    r'\s*(?:#\[[^\]]*\]\s*)*(?:pub(?:\([^)]*\))?\s+)?'
    r'(?:unsafe\s+)?extern\s+"C"\s+fn\s+([A-Za-z_][A-Za-z_0-9]*)\s*\('
)
# Strings stay intact while comments become whitespace.
LEXEME = re.compile(r'"(?:\\.|[^"\\])*"|//[^\n]*|/\*|\*/', re.DOTALL)


def without_comments(source):
    depth = 0
    start = 0
    chunks = []
    for match in LEXEME.finditer(source):
        token = match.group()
        if depth:
            if token == '/*':
                depth += 1
            elif token == '*/':
                depth -= 1
                if depth == 0:
                    chunks.append(' ')
                    start = match.end()
        elif token == '/*':
            chunks.append(source[start:match.start()])
            depth = 1
        elif token.startswith('//'):
            chunks.extend((source[start:match.start()], '\n'))
            start = match.end()
    if depth:
        raise ValueError('unterminated block comment')
    chunks.append(source[start:])
    return ''.join(chunks)


def exported_names(root):
    # cfg_attr can attach no_mangle conditionally; the check refuses it rather than guess.
    for path in sorted(p for p in (root / 'native').rglob('*.rs') if 'target' not in p.relative_to(root).parts):
        if re.search(r'cfg_attr\s*\([^\]]*(no_mangle|export_name)', without_comments(path.read_text())):
            raise ValueError(f'{path}: no_mangle inside cfg_attr is not supported')
    # Every Rust source under native/, since modules can be pulled in from outside src/ by #[path].
    paths = sorted(p for p in (root / 'native').rglob('*.rs') if 'target' not in p.relative_to(root).parts)
    if not paths:
        raise ValueError('no Rust worker sources found')
    names = []
    for path in paths:
        source = without_comments(path.read_text())
        for attribute in ATTRIBUTE.finditer(source):
            function = FUNCTION.match(source, attribute.end())
            if function is None or 'export_name' in attribute.group():
                raise ValueError(f'{path}: unsupported no_mangle declaration')
            names.append(function.group(1))
    if not names:
        raise ValueError('no native exports found')
    if len(names) != len(set(names)):
        raise ValueError('duplicate native export names')
    return ''.join(name + '\n' for name in sorted(names))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--check', action='store_true', help='fail on a symbol list mismatch')
    parser.add_argument('--root', type=Path, default=Path(__file__).resolve().parents[1],
                        help='package root (defaults to this script\'s package)')
    args = parser.parse_args()
    try:
        actual = exported_names(args.root)
        if not args.check:
            print(actual, end='')
            return 0
        record = args.root / 'tool/native-symbols.txt'
        expected = record.read_text()
        if expected != actual:
            print('FAIL: native symbols differ from the recorded list')
            print(''.join(difflib.unified_diff(
                expected.splitlines(keepends=True), actual.splitlines(keepends=True),
                fromfile='tool/native-symbols.txt', tofile='Rust exports',
            )), end='')
            return 1
        print(f'PASS: {len(actual.splitlines())} native symbols match')
        return 0
    except (OSError, ValueError) as error:
        print(f'FAIL: {error}', file=sys.stderr)
        return 1


if __name__ == '__main__':
    sys.exit(main())
