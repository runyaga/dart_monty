#!/usr/bin/env python3
"""Analyze Dart snippets found in checked Markdown pages."""

from __future__ import annotations

from pathlib import Path
import re
import shutil
import subprocess

from docs_check_common import display, pages
from docs_gate_common import run_check


FENCE = re.compile(r'^\s*(`{3,}|~{3,})\s*([^\s]+(?:\s+[^\s]+)?)\s*$')
DART_TOKEN = re.compile(
    r'//[^\n]*|/\*.*?\*/|'
    r"(?P<raw>r?)(?P<quote>'''|\"\"\")(?:\\[\s\S]|(?!\2)[\s\S])*?\2|"
    r"r'(?:[^']*)'|r\"(?:[^\"]*)\"|'(?:\\.|[^'\\])*'|\"(?:\\.|[^\"\\])*\"",
    re.S,
)
PYTHON_ARGUMENT = re.compile(
    r'(?:\b(?:feedRun|feedStart|feed|run|typeCheck)\s*\(\s*|'
    r'\b(?:stubs|typeCheckStubs|source|code)\s*[:=]\s*)$'
)
DART_NEWLINE = re.compile(r'(?<!\\)(?:\\\\)*\\n')


def python_literals(source: str, location: str, start: int = 1) -> list[str]:
    """Check Python written directly in a call or in a recognised source assignment."""
    findings = []
    for match in DART_TOKEN.finditer(source):
        if not PYTHON_ARGUMENT.search(source[:match.start()]):
            continue
        quote = match.group('quote')
        if quote is None:
            token = match.group()
            if token.startswith(("'", '"')) and DART_NEWLINE.search(token):
                line = start + source.count('\n', 0, match.start())
                findings.append(f'{location}:{line}: Python literal must use triple quotes for multiple lines')
            continue
        raw = bool(match.group('raw'))
        body = match.group()[len(quote) + int(raw):-len(quote)]
        if '\n' not in body and (raw or not DART_NEWLINE.search(body)):
            continue
        line = start + source.count('\n', 0, match.start())
        prefix = f'{location}:{line}: Python literal '
        if not body.startswith('\n'):
            findings.append(prefix + 'must start on the line after the opening quotes')
        lines = body.split('\n')
        first = next((line for line in lines if line.strip()), '')
        if first[:1].isspace():
            findings.append(prefix + 'first Python line must start at column 0')
        if lines[-1] != '':
            findings.append(prefix + 'closing quotes must start at column 0 on their own line')
        if not raw and re.search(r'(?<!\\)(?:\\\\)*\$(?:\{|[A-Za-z_])', body):
            findings.append(prefix + 'must use inputs instead of Dart interpolation')
        if raw != ('\\' in body or '$' in body):
            findings.append(prefix + 'needs r exactly when Python contains a backslash or $')
    return findings


def snippets(root: Path) -> tuple[list[tuple[Path, int, str]], list[str]]:
    """Extract dart snippets and validate skip comments."""
    found: list[tuple[Path, int, str]] = []
    findings = []
    documentation = {path for path in (root / 'docs').rglob('*.md')
                     if not path.is_relative_to(root / 'docs/history')}
    for page in sorted(set(pages(root)) | documentation):
        lines = page.read_text(encoding='utf-8').splitlines()
        index = 0
        while index < len(lines):
            match = FENCE.match(lines[index])
            if not match or match.group(2) not in {'dart', 'dart skip'}:
                index += 1
                continue
            marker, info = match.group(1)[0], match.group(2)
            start = index + 1
            index += 1
            body = []
            while index < len(lines) and not re.match(rf'^\s*{re.escape(marker)}{{3,}}\s*$', lines[index]):
                body.append(lines[index])
                index += 1
            if index == len(lines):
                findings.append(f'{display(root, page)}:{start}: unterminated dart block')
                break
            findings.extend(python_literals('\n'.join(body), display(root, page), start + 1))
            if info == 'dart skip':
                reason = (re.fullmatch(r'\s*<!--(.*?)-->\s*', lines[start - 2])
                          if start >= 2 else None)
                if reason is None or not reason.group(1).strip():
                    findings.append(f'{display(root, page)}:{start}: dart skip needs a reason comment above it')
            else:
                found.append((page, start + 1, '\n'.join(body) + '\n'))
            index += 1
    return found, findings


def wrapped(source: str) -> str:
    """Wrap a statement-only snippet in a valid Dart async function."""
    if re.search(r'^\s*import\s|\bvoid\s+main\b|\bFuture<void>\s+main\b', source, re.M):
        return source
    return (
        "import 'package:dart_monty/dart_monty.dart';\n"
        "import 'dart:typed_data';\n\n"
        'Future<void> _snippet(Monty monty, MontySession session, MontyValue value, '
        'MontySnapshot snapshot) async {\n'
        + source
        + '}\n'
    )


def check(root: Path) -> list[str]:
    """Write snippets, run the Dart analyzer, and return findings."""
    source, findings = snippets(root)
    for example in sorted((root / 'example').rglob('*.dart')):
        findings.extend(python_literals(example.read_text(encoding='utf-8'),
                                        display(root, example)))
    directory = root / '.dart_tool/doc_snippets'
    shutil.rmtree(directory, ignore_errors=True)
    directory.mkdir(parents=True)
    locations = {}
    for number, (page, line, text) in enumerate(source, 1):
        filename = directory / f'snippet_{number}.dart'
        filename.write_text(wrapped(text), encoding='utf-8')
        locations[filename.name] = (display(root, page), line)
    try:
        run = subprocess.run(
            ['dart', 'analyze', '.dart_tool/doc_snippets'], cwd=root,
            capture_output=True, text=True, check=False,
        )
    except OSError as error:
        return findings + [f'tool/check_doc_snippets.py:1: dart analyze could not run: {error}']
    output = run.stdout + run.stderr
    output_lines = output.splitlines()
    errors = [line for line in output_lines if ' error - ' in line]
    for error in errors:
        match = re.search(r'(snippet_\d+\.dart)', error)
        page, line = locations.get(match.group(1) if match else '', ('tool/check_doc_snippets.py', 1))
        message = error.split(' error - ', 1)[1]
        message = re.sub(r'^.*?snippet_\d+\.dart:\d+:\d+ - ', '', message)
        findings.append(f'{page}:{line}: Dart snippet error: {message}')
    if run.returncode not in {0, 1, 2, 3}:
        excerpt = '\n'.join(output_lines[:3]) or '(no output)'
        findings.append(
            'tool/check_doc_snippets.py:1: '
            f'dart analyze exited with status {run.returncode}: {excerpt}'
        )
    if run.returncode == 3 and not errors:
        findings.append('tool/check_doc_snippets.py:1: dart analyze reported errors that this check could not read')
    has_analysis = re.search(r'^Analyzing\b', output, re.M)
    has_summary = re.search(r'\b(?:No issues found!|\d+ issues? found\.)', output)
    if not has_analysis and not has_summary:
        findings.append('tool/check_doc_snippets.py:1: dart analyze produced no analyzer output')
    return findings


def main() -> int:
    return run_check(check)


if __name__ == '__main__':
    raise SystemExit(main())
