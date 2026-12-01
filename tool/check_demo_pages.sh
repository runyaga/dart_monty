#!/usr/bin/env bash
# Build once; smoke the exact artifact. Chrome is required for a passing smoke.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
WORKSPACE_ROOT="$ROOT"
cd "$ROOT"
MODE=${1:-all}
SITE=build/demo-site
mkdir -p build
LOCK=build/.demo-pages-lock
if ! mkdir "$LOCK" 2>/dev/null; then
  echo 'FAIL: another demo Pages check owns build/.demo-pages-lock'
  exit 1
fi
trap 'rmdir "$LOCK"' EXIT
build_docs() {
  local config=zensical-build.toml
  trap 'rm -f zensical-build.toml; rmdir "$LOCK"' EXIT
  python3 - "$SITE" <<'PYCONFIG'
from pathlib import Path
import sys

source = Path('zensical.toml').read_text()
import os, re
repository = os.environ.get('PUBLIC_SITE_REPOSITORY', 'runyaga/dart_monty')
if not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_.-]+', repository):
    raise SystemExit('PUBLIC_SITE_REPOSITORY must be OWNER/NAME')
owner, name = repository.split('/')
source = source.replace('https://runyaga.github.io/dart_monty/', f'https://{owner}.github.io/{name}/').replace('https://github.com/runyaga/dart_monty', 'https://github.com/' + repository)
marker = '[project]\n'
if not source.startswith(marker):
    raise SystemExit('zensical.toml: missing [project] table')
config = source.replace(marker, marker + f'site_dir = {sys.argv[1]!r}\n', 1)
Path('zensical-build.toml').write_text(config)
PYCONFIG
  rm -rf "$SITE"
  zensical build -f "$config"
  [ -f "$SITE/index.html" ] || { echo "FAIL: Zensical did not produce $SITE/index.html" >&2; exit 1; }
  python3 tool/docs_site_hook.py "$SITE"
  rm "$config"
  trap 'rmdir "$LOCK"' EXIT
}
if [ "$MODE" = --docs-only ]; then
  build_docs
  exit 0
fi
if [ "$MODE" = --docs-smoke-only ]; then
  python3 tool/check_site_tree.py "$SITE" --docs-only
  exit 0
fi
if [ "$MODE" != --smoke-only ]; then
  mkdir -p build
  (cd "$WORKSPACE_ROOT" && dart pub get --offline)
  (cd "$ROOT/example/web" && dart pub get --offline)
  python3 tool/build_page_metadata.py
  bash tool/check_page_versions.sh
  build_docs
  cp -R example/web/web/. "$SITE/"
  cp "$SITE/site.js" "$SITE/runtime-page.js"
  for entry in example/web/bin/*.dart; do
    base=$(basename "${entry%.dart}")
    dart compile js \
      "$entry" -o "$SITE/$base.dart.js" --no-source-maps
  done
  CORE=$(python3 tool/core_root.py "$WORKSPACE_ROOT/.dart_tool/package_config.json")
  [ -n "$CORE" ] || { echo "FAIL: dart_monty is not resolved in example/web" >&2; exit 1; }
  cp "$CORE"/lib/assets/dart_monty_worker.{js,wasm} "$SITE/"
  mkdir -p "$SITE/fixtures" "$SITE/assets"
  cp test/legacy/dart_monty/fixtures/python_ladder/tier_*.json "$SITE/fixtures/"
  cp -R docs/assets/. "$SITE/assets/"
  mkdir -p "$SITE/demos/fixtures" "$SITE/demos/assets"
  cp -R example/web/web/. "$SITE/demos/"
  cp "$SITE"/*.dart.js "$SITE"/dart_monty_worker.{js,wasm} "$SITE/demos/"
  cp test/legacy/dart_monty/fixtures/python_ladder/tier_*.json "$SITE/demos/fixtures/"
  cp -R docs/assets/. "$SITE/demos/assets/"
  python3 tool/docs_site_hook.py --retarget-only "$SITE"
  find "$SITE" -type f -name '*.deps' -delete
  python3 tool/check_site_tree.py "$SITE"
fi
[ "$MODE" != --build-only ] || exit 0
python3 tool/check_site_tree.py "$SITE"
CHROME=${CHROME_EXECUTABLE:-}
if [ -z "$CHROME" ] || [ ! -x "$CHROME" ]; then
  CHROME=""
  for c in google-chrome-stable google-chrome chromium chromium-browser \
      "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" \
      "/Applications/Chromium.app/Contents/MacOS/Chromium"; do
    if command -v "$c" >/dev/null 2>&1; then CHROME=$(command -v "$c"); break; fi
    if [ -x "$c" ]; then CHROME="$c"; break; fi
  done
fi
if [ -z "$CHROME" ] || [ ! -x "$CHROME" ]; then
  echo 'UNVERIFIED: Chrome unavailable; browser smoke did not run.'
  [ "${DEMO_PAGES_STRICT:-0}" != 1 ] || exit 1
  exit 77
fi
export CHROME_EXECUTABLE="$CHROME"
"$CHROME" --version
dart --version
for headers in 0 1; do
  DEMO_COI_HEADERS=$headers dart test test/legacy/dart_monty/integration/demo_page_boot_test.dart \
    -p vm --run-skipped --tags=demo --reporter=expanded
done
