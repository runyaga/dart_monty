#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/browser_environment.sh"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
mode="${1:-}"
case "$mode" in package|browser|all) ;; *) echo 'usage: public_ci.sh package|browser|all' >&2; exit 2 ;; esac
PATH="$(python3 - "$PATH" <<'PYTHON'
import os, sys
print(os.pathsep.join(part for part in sys.argv[1].split(os.pathsep)
                       if 'flutter' not in part.lower()))
PYTHON
)"
export PATH
if command -v flutter >/dev/null 2>&1; then
  echo 'FAIL: Flutter remains on the validation PATH' >&2
  exit 1
fi
require() { command -v "$1" >/dev/null 2>&1 || { echo "FAIL: required tool $1 is missing" >&2; exit 1; }; }
run_package() {
  bash tool/check_build_prerequisites.sh wasm
  require dart; require python3; require cargo; require rustc
  for package in . example example/core example/native example/web; do
    (cd "$package" && dart pub get)
  done
  bash tool/build_worker_wasm.sh
  for package in . example example/core example/native example/web; do
    (cd "$package" && dart analyze --fatal-infos)
  done
  dart format --output=none --set-exit-if-changed lib hook example test
  dart run tool/check_export_boundary.dart
  dart run tool/check_layer_imports.dart
  python3 tool/check_native_symbols.py --check
  bash tool/check_action_pins.sh
  bash tool/check_sdk_pin.sh
  bash tool/check_asset_freshness.sh
  python3 -B tool/public_ci_test.py
  bash tool/build_worker.sh
  bash tool/test_cell.sh vm-unit
  bash tool/test_cell.sh vm
  bash tool/test_cell.sh vm-example
  python3 tool/release/check_browser_worker_assets.py
  dart pub publish --dry-run
}
run_browser() {
  bash tool/check_build_prerequisites.sh wasm
  python3 tool/check_browser_versions.py
  require dart; require python3
  bash tool/build_worker_wasm.sh
  bash tool/check_asset_freshness.sh
  dart pub get
  (cd example/web && dart pub get)
  for cell in chrome-dart2js chrome-dart2wasm firefox-dart2js firefox-dart2wasm; do
    bash tool/test_cell.sh "$cell"
  done
  bash tool/check_demo_pages.sh --demo-build-only
  DEMO_PAGES_STRICT=1 bash tool/check_demo_pages.sh --demo-smoke-only
}
case "$mode" in
  package) run_package ;;
  browser) run_browser ;;
  all) run_package; run_browser ;;
esac
