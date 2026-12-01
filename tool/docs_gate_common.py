"""Run documentation checks against exact, shrinking finding baselines."""

from collections import Counter
import argparse
import csv
import io
import json
from pathlib import Path
import os
import subprocess


def baseline_entries(text):
    """Read a sorted list of finding occurrences."""
    entries = json.loads(text)
    if not isinstance(entries, list) or any(not isinstance(x, str) for x in entries):
        raise ValueError('baseline must be a JSON list of strings')
    if entries != sorted(entries):
        raise ValueError('baseline must be sorted')
    return Counter(entries)


def compare(findings, baseline):
    """Return new findings and resolved entries that require baseline removal."""
    current = Counter(findings)
    return ([f'NEW: {entry}' for entry in sorted((current - baseline).elements())]
            + [f'STALE baseline: {entry}' for entry in sorted((baseline - current).elements())])


def run_check(check):
    """Run a check in strict mode or compare it with a supplied baseline."""
    parser = argparse.ArgumentParser()
    parser.add_argument('--baseline', type=Path)
    args = parser.parse_args()
    try:
        findings = check(Path.cwd())
        if args.baseline is None:
            print(*findings, sep='\n')
            return int(bool(findings))
        baseline = baseline_entries(args.baseline.read_text())
        errors = compare(findings, baseline)
        ref = os.environ.get('DOCS_BASE_REF', '')
        if ref:
            relative = args.baseline.resolve().relative_to(Path.cwd().resolve())
            prefix = subprocess.run(['git', 'rev-parse', '--show-prefix'],
                                    capture_output=True, text=True, check=True).stdout.strip()
            exists = subprocess.run(['git', 'cat-file', '-e', ref], capture_output=True)
            if exists.returncode:
                raise ValueError(f'baseline comparison ref is unavailable: {ref}')
            old = subprocess.run(['git', 'show', f'{ref}:{prefix}{relative.as_posix()}'],
                                 capture_output=True, text=True)
            if old.returncode == 0:
                errors += [f'BASELINE GROWTH: {entry}' for entry in sorted(
                    (baseline - baseline_entries(old.stdout)).elements())]
        print(*[f'REPORT: {entry}' for entry in sorted(findings)], sep='\n')
        print(*errors, sep='\n')
        print(f'{args.baseline}: {sum(baseline.values())} recorded findings')
        return int(bool(errors))
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        print(f'ERROR: {error}')
        return 1


def read_table(path, header):
    """Read a required TSV with an exact header and complete rows."""
    rows = list(csv.reader(io.StringIO(path.read_text()), delimiter='\t'))
    if not rows or rows[0] != header:
        raise ValueError(f'{path.name}: expected header {header}')
    if any(len(row) != len(header) for row in rows[1:]):
        raise ValueError(f'{path.name}: wrong number of columns')
    return [dict(zip(header, row)) for row in rows[1:]]
