#!/usr/bin/env bash
# Runs one or more manifest groups for a public test cell.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/browser_environment.sh"
cell="${1:-}"
[ -n "$cell" ] || { echo 'usage: tool/test_cell.sh CELL [--parts unit,acceptance,demo]' >&2; exit 2; }
shift
parts=''
if [ "${1:-}" = --parts ]; then
  [ "$#" -ge 2 ] && [ -n "$2" ] || { echo 'FAIL: --parts needs a list' >&2; exit 2; }
  parts="$2"; shift 2
  case "$cell" in chrome-*|firefox-*) ;; *) echo 'FAIL: --parts requires a browser cell' >&2; exit 2 ;; esac
  [[ "$parts" != ,* && "$parts" != *, && "$parts" != *,,* ]] || { echo 'FAIL: empty part' >&2; exit 2; }
  IFS=, read -r -a groups <<< "$parts"
  seen=,
  for group in "${groups[@]}"; do
    case "$group" in unit|acceptance|demo) ;; *) echo "FAIL: unknown part $group" >&2; exit 2 ;; esac
    case "$seen" in *,"$group",*) echo "FAIL: duplicate part $group" >&2; exit 2 ;; esac
    seen+="$group,"
  done
fi
case "$cell" in
  vm-unit) platform=(-p vm); default_groups=(unit) ;;
  vm) platform=(-p vm); default_groups=(acceptance demo) ;;
  vm-example) platform=(-p vm); default_groups=(example) ;;
  chrome-dart2js) platform=(-p chrome -c dart2js); default_groups=(unit acceptance demo) ;;
  chrome-dart2wasm) platform=(-p chrome -c dart2wasm); default_groups=(unit acceptance demo) ;;
  firefox-dart2js) platform=(-p firefox -c dart2js); default_groups=(unit acceptance demo) ;;
  firefox-dart2wasm) platform=(-p firefox -c dart2wasm); default_groups=(unit acceptance demo) ;;
  *) echo "FAIL: unknown cell '$cell'" >&2; exit 2 ;;
esac
case "$cell" in
  chrome-*) command -v "${CHROME_EXECUTABLE:-google-chrome}" >/dev/null 2>&1 || [ -x "${CHROME_EXECUTABLE:-}" ] || { echo "FAIL: Chrome unavailable for $cell" >&2; exit 1; } ;;
  firefox-*) command -v "${FIREFOX_EXECUTABLE:-firefox}" >/dev/null 2>&1 || [ -x "${FIREFOX_EXECUTABLE:-}" ] || { echo "FAIL: Firefox unavailable for $cell" >&2; exit 1; } ;;
esac
root="$(cd "$(dirname "$0")/.." && pwd)"
manifest="$root/tool/public-test-manifest.json"
floors="$root/tool/public_test_floors.tsv"
[ -s "$manifest" ] || { echo 'FAIL: missing public manifest' >&2; exit 1; }
[ -s "$floors" ] || { echo 'FAIL: missing measured public floors' >&2; exit 1; }
if [ -z "$parts" ]; then groups=("${default_groups[@]}"); fi
cpus="$(getconf _NPROCESSORS_ONLN 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 2)"
[[ "$cpus" =~ ^[1-9][0-9]*$ ]] || cpus=2
[ "$cpus" -le 8 ] || cpus=8
out="$(mktemp -d)"; trap 'rm -rf "$out"' EXIT
status=0
for group in "${groups[@]}"; do
  row="$(awk -F '\t' -v c="$cell" -v g="$group" '$1==c && $2==g {if (found++) exit 2; print; next} END {if (!found) exit 1}' "$floors")" || { echo "FAIL: missing or duplicate floor $cell/$group" >&2; exit 1; }
  IFS=$'\t' read -r got_cell got_group floor allow minimum <<< "$row"
  for count in "$floor" "$allow" "$minimum"; do [[ "$count" =~ ^[0-9]+$ ]] || { echo "FAIL: malformed floor $cell/$group" >&2; exit 1; }; done
  [ "$floor" -gt 0 ] && [ "$minimum" -gt 0 ] || { echo "FAIL: unmeasured floor $cell/$group" >&2; exit 1; }
  paths=()
  while IFS= read -r path; do [ -n "$path" ] && paths+=("$path"); done < <(python3 - "$manifest" "$cell" "$group" <<'PY'
import json,sys
m=json.load(open(sys.argv[1]))
rows=[x for x in m.get('cells',[]) if x.get('name')==sys.argv[2] and x.get('group')==sys.argv[3]]
if len(rows)!=1: raise SystemExit('invalid manifest cell/group')
print('\n'.join(rows[0].get('tests',[])))
PY
)
  [ "${#paths[@]}" -gt 0 ] || { echo "FAIL: empty public selection $cell/$group" >&2; exit 1; }
  flags=("${platform[@]}" "--concurrency=$cpus")
  exclusions=(wasm-host)
  case "$cell" in chrome-*|firefox-*) flags+=(--run-skipped) ;; esac
  case "$group" in
    unit) exclusions+=(integration ladder example worker demo) ;;
    acceptance) flags+=(--run-skipped --tags=acceptance) ;;
    example) flags+=(--run-skipped --tags=example) ;;
    demo) flags+=(--run-skipped --tags=demo); [ "$cell" = vm ] || flags+=(--tags='demo && browser') ;;
  esac
  exclude_tags="$(IFS=,; printf '%s' "${exclusions[*]}")"
  flags+=("--exclude-tags=$exclude_tags")
  args=(); for path in "${paths[@]}"; do args+=(--path "$path"); done
  if [ "$group" = demo ]; then bash "$root/tool/demo_tests.sh" "$cell" || status=1; continue; fi
  python3 -I "$root/tool/dart_test.py" --log "$out/$group.jsonl" --manifest "$manifest" \
    --cell "$cell" --group "$group" --floor "$floor" --allow "$allow" \
    --min-suites "$minimum" --label "$cell/$group" "${args[@]}" -- "${flags[@]}" || status=1
done
exit "$status"
