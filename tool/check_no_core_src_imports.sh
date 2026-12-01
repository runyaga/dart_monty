#!/usr/bin/env bash
# Reject private core imports from exported examples.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"
python3 - <<'PYSCAN'
from pathlib import Path
import re
pattern = re.compile(r"^\s*(?:import|export)\b[^;]*?['\"]package:dart_monty/src/", re.M | re.S)
violations = []
for path in sorted(Path('example').rglob('*.dart')):
    if pattern.search(path.read_text()): violations.append(str(path))
for path in violations: print(f'FAIL: {path}: private core import')
if violations: raise SystemExit(1)
print('PASS: examples use public core imports')
PYSCAN
