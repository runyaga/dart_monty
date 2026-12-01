#!/usr/bin/env bash
# Checks demo imports and runs the exact measured manifest selection.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/browser_environment.sh"
cell="${1:-vm}"
case "$cell" in vm|chrome-dart2js|chrome-dart2wasm|firefox-dart2js|firefox-dart2wasm) ;; *) echo "FAIL: unknown demo cell $cell" >&2; exit 2 ;; esac
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
python3 - <<'PY'
from pathlib import Path
import re,sys
allowed={'package:test/test.dart','package:dart_monty/dart_monty.dart','package:dart_monty/dart_monty.dart'}
errors=[]
for path in sorted(Path('test/demo').rglob('*.dart')):
 text=path.read_text()
 for uri in re.findall(r'''(?:import|export|part)\s+(?:[^;]*?\s+)?['\"]([^'\"]+)['\"]''',text,re.S):
  if uri not in allowed and not uri.startswith('dart:'):
   errors.append(f'{path}: disallowed URI {uri}')
for error in errors: print('FAIL:',error)
raise SystemExit(bool(errors))
PY
manifest=tool/public-test-manifest.json
floor_row="$(awk -F '\t' -v c="$cell" '$1==c && $2=="demo" {if (found++) exit 2; print; next} END {if (!found) exit 1}' tool/public_test_floors.tsv)"
IFS=$'\t' read -r _ _ floor allow minimum <<< "$floor_row"
for count in "$floor" "$allow" "$minimum"; do [[ "$count" =~ ^[0-9]+$ ]] || { echo 'FAIL: malformed public demo floor' >&2; exit 1; }; done
[ "$floor" -gt 0 ] && [ "$minimum" -gt 0 ] || { echo 'FAIL: unmeasured public demo floor' >&2; exit 1; }
paths=()
while IFS= read -r path; do [ -n "$path" ] && paths+=("$path"); done < <(python3 - "$manifest" "$cell" <<'PY'
import json,sys
m=json.load(open(sys.argv[1])); rows=[x for x in m['cells'] if x['name']==sys.argv[2] and x['group']=='demo']
if len(rows)!=1: raise SystemExit('invalid demo selection')
print('\n'.join(rows[0]['tests']))
PY
)
[ "${#paths[@]}" -gt 0 ] || { echo 'FAIL: empty public demo selection' >&2; exit 1; }
case "$cell" in
 vm) platform=(-p vm); tags=(--tags=demo) ;;
 *) platform=(-p "${cell%%-*}" -c "${cell##*-}"); tags=(--tags='demo && browser') ;;
esac
args=(); for path in "${paths[@]}"; do args+=(--path "$path"); done
log="$(mktemp)"; trap 'rm -f "$log"' EXIT
python3 -I tool/dart_test.py --log "$log" --manifest "$manifest" --cell "$cell" --group demo \
  --floor "$floor" --allow "$allow" --min-suites "$minimum" --label "$cell/demo" \
  --include-demo "${args[@]}" -- --run-skipped --exclude-tags=wasm-host "${platform[@]}" "${tags[@]}"
