#!/usr/bin/env bash
# Build documentation and interactive browser demos separately or together,
# then smoke the assembled /demos/ subtree across Chrome and Firefox with
# both dart2js and dart2wasm.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
WORKSPACE_ROOT="$ROOT"
cd "$ROOT"

MODE=all
TARBALL_OUT=""
COMBINE_TARBALL=""
COMBINE_SHA=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --docs-only|--docs-smoke-only|--demo-build-only|--demo-smoke-only|--smoke-only|--build-only|all)
      MODE="$1"
      shift
      ;;
    --demo-tarball)
      [ "$#" -ge 2 ] || { echo 'FAIL: --demo-tarball requires a path' >&2; exit 2; }
      TARBALL_OUT="$2"
      shift 2
      ;;
    --combine-demos)
      [ "$#" -ge 3 ] || { echo 'FAIL: --combine-demos requires <tarball> <sha256-file>' >&2; exit 2; }
      MODE=--combine-demos
      COMBINE_TARBALL="$2"
      COMBINE_SHA="$3"
      shift 3
      ;;
    *)
      echo "FAIL: unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

SITE=build/demo-site
mkdir -p build
LOCK=build/.demo-pages-lock
if ! mkdir "$LOCK" 2>/dev/null; then
  echo 'FAIL: another demo Pages check owns build/.demo-pages-lock'
  exit 1
fi
trap 'rmdir "$LOCK"' EXIT

write_demo_placeholder() {
  mkdir -p "$SITE/demos"
  cat > "$SITE/demos/index.html" <<'HTML'
<!doctype html>
<html lang="en"><head><meta charset="utf-8"><title>Browser demos</title></head>
<body>
<h1>Browser demos</h1>
<p>Interactive browser demos ship with the next release.</p>
<p><a href="../documentation.html">Return to documentation</a></p>
</body></html>
HTML
}

build_docs() {
  local config=zensical-build.toml
  trap 'rm -f zensical-build.toml; rmdir "$LOCK"' EXIT
  python3 - "$SITE" <<'PYCONFIG'
from pathlib import Path
import os, re, sys

source = Path('zensical.toml').read_text()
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
  write_demo_placeholder
  rm "$config"
  trap 'rmdir "$LOCK"' EXIT
}

build_demos() {
  local demos_dir="$SITE/demos"
  mkdir -p build
  (cd "$WORKSPACE_ROOT" && dart pub get --offline)
  (cd "$ROOT/example/web" && dart pub get --offline)
  python3 tool/build_page_metadata.py
  bash tool/check_page_versions.sh
  rm -rf "$demos_dir"
  mkdir -p "$demos_dir/fixtures" "$demos_dir/assets"
  cp -R example/web/web/. "$demos_dir/"
  cp "$demos_dir/site.js" "$demos_dir/runtime-page.js"
  for entry in example/web/bin/*.dart; do
    base=$(basename "${entry%.dart}")
    dart compile js \
      "$entry" -o "$demos_dir/$base.dart.js" --no-source-maps
    dart compile wasm \
      "$entry" -o "$demos_dir/$base.dart.wasm" --no-source-maps
  done
  CORE=$(python3 tool/core_root.py "$WORKSPACE_ROOT/.dart_tool/package_config.json")
  [ -n "$CORE" ] || { echo "FAIL: dart_monty is not resolved in example/web" >&2; exit 1; }
  cp "$CORE"/lib/assets/dart_monty_worker.{js,wasm} "$demos_dir/"
  cp test/legacy/dart_monty/fixtures/python_ladder/tier_*.json "$demos_dir/fixtures/"
  cp -R docs/assets/. "$demos_dir/assets/"
  python3 tool/docs_site_hook.py --retarget-only "$demos_dir"
  find "$demos_dir" -type f -name '*.deps' -delete
}

pack_demo_tarball() {
  local out_tar="$1"
  python3 - "$SITE/demos" "$out_tar" <<'PYPACK'
import gzip
import hashlib
import tarfile
import sys
from pathlib import Path

demos_dir = Path(sys.argv[1]).resolve()
out_tar = Path(sys.argv[2]).resolve()
out_tar.parent.mkdir(parents=True, exist_ok=True)
files = sorted(p for p in demos_dir.rglob('*') if p.is_file())
assert files, f'No demo files found in {demos_dir}'
with out_tar.open('wb') as raw:
    with gzip.GzipFile(filename='', mode='wb', fileobj=raw, mtime=0) as gz:
        with tarfile.open(fileobj=gz, mode='w', format=tarfile.GNU_FORMAT) as archive:
            for path in files:
                rel = path.relative_to(demos_dir).as_posix()
                info = tarfile.TarInfo(name=rel)
                data = path.read_bytes()
                info.size = len(data)
                info.mode = 0o644
                info.mtime = 0
                info.uid = 0
                info.gid = 0
                info.uname = ''
                info.gname = ''
                with path.open('rb') as stream:
                    archive.addfile(info, stream)
digest = hashlib.sha256(out_tar.read_bytes()).hexdigest()
sha_path = Path(str(out_tar) + '.sha256')
sha_path.write_text(f'{digest}  {out_tar.name}\n', encoding='utf-8')
print(f'PASS: packed {len(files)} demo files into {out_tar} ({digest})')
PYPACK
}

combine_demo_tarball() {
  local tarball="$1"
  local sha_file="$2"
  python3 - "$SITE" "$tarball" "$sha_file" <<'PYCOMBINE'
import hashlib
import re
import shutil
import sys
import tarfile
from pathlib import Path

site = Path(sys.argv[1]).resolve()
tarball = Path(sys.argv[2]).resolve()
sha_file = Path(sys.argv[3]).resolve()
assert site.is_dir(), f'Site directory missing: {site}'
assert tarball.is_file(), f'Demo tarball missing: {tarball}'
assert sha_file.is_file(), f'Demo sha256 file missing: {sha_file}'

lines = [line.strip() for line in sha_file.read_text(encoding='utf-8').splitlines() if line.strip()]
if len(lines) != 1:
    raise SystemExit('FAIL: demo sha256 file must contain exactly one entry')
match = re.fullmatch(r'([0-9a-f]{64})  ([^\s/]+)', lines[0])
if not match or match[2] != tarball.name:
    raise SystemExit(f'FAIL: malformed demo sha256 entry for {tarball.name}')
actual = hashlib.sha256(tarball.read_bytes()).hexdigest()
if actual != match[1]:
    raise SystemExit(f'FAIL: demo tarball sha256 mismatch ({actual} != {match[1]})')

demos_dir = site / 'demos'
if demos_dir.exists():
    shutil.rmtree(demos_dir)
demos_dir.mkdir(parents=True)

seen = set()
with tarfile.open(tarball, 'r:gz') as archive:
    for member in archive.getmembers():
        raw = member.name
        if '\\' in raw:
            raise SystemExit(f'FAIL: unsafe member in demo tarball: {raw}')
        if member.isdir() and raw in ('.', './'):
            continue
        stripped = raw.removeprefix('./').rstrip('/') if member.isdir() else raw.removeprefix('./')
        parts = stripped.split('/')
        if not stripped or raw.startswith('/') or any(part in ('', '.', '..') for part in parts):
            raise SystemExit(f'FAIL: unsafe or non-canonical member in demo tarball: {raw}')
        rel = '/'.join(parts)
        if rel in seen:
            raise SystemExit(f'FAIL: duplicate member in demo tarball: {rel}')
        seen.add(rel)
        target = (demos_dir / rel).resolve()
        if not target.is_relative_to(demos_dir):
            raise SystemExit(f'FAIL: member escapes demos/: {raw}')
        if member.isdir():
            target.mkdir(parents=True, exist_ok=True)
        elif member.isfile():
            target.parent.mkdir(parents=True, exist_ok=True)
            stream = archive.extractfile(member)
            if stream is None:
                raise SystemExit(f'FAIL: unreadable member: {raw}')
            target.write_bytes(stream.read())
        else:
            raise SystemExit(f'FAIL: non-regular member in demo tarball: {raw}')
print(f'PASS: verified and unpacked {len(seen)} demo entries into {demos_dir}')
PYCOMBINE
  python3 tool/docs_site_hook.py --retarget-only "$SITE/demos"
  python3 tool/check_site_tree.py "$SITE"
}

if [ "$MODE" = --docs-only ]; then
  build_docs
  python3 tool/check_site_tree.py "$SITE" --docs-only
  exit 0
fi
if [ "$MODE" = --docs-smoke-only ]; then
  python3 tool/check_site_tree.py "$SITE" --docs-only
  exit 0
fi
if [ "$MODE" = --combine-demos ]; then
  combine_demo_tarball "$COMBINE_TARBALL" "$COMBINE_SHA"
  exit 0
fi
if [ "$MODE" = --demo-build-only ]; then
  rm -rf "$SITE"
  mkdir -p "$SITE"
  build_demos
  python3 tool/check_site_tree.py "$SITE" --demos-only
  if [ -n "$TARBALL_OUT" ]; then
    pack_demo_tarball "$TARBALL_OUT"
  fi
  exit 0
fi
if [ "$MODE" = --build-only ] || [ "$MODE" = all ]; then
  build_docs
  build_demos
  python3 tool/check_site_tree.py "$SITE" --match-version
  if [ -n "$TARBALL_OUT" ]; then
    pack_demo_tarball "$TARBALL_OUT"
  fi
fi
[ "$MODE" != --build-only ] || exit 0

if [ "$MODE" = --demo-smoke-only ]; then
  python3 tool/check_site_tree.py "$SITE" --demos-only
else
  if [ -f "$SITE/documentation.html" ]; then
    python3 tool/check_site_tree.py "$SITE"
  else
    python3 tool/check_site_tree.py "$SITE" --demos-only
  fi
fi

locate_chrome() {
  local c="${CHROME_EXECUTABLE:-}"
  if [ -n "$c" ] && [ -x "$c" ]; then echo "$c"; return 0; fi
  for c in google-chrome-stable google-chrome chromium chromium-browser \
      "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" \
      "/Applications/Chromium.app/Contents/MacOS/Chromium"; do
    if command -v "$c" >/dev/null 2>&1; then command -v "$c"; return 0; fi
    if [ -x "$c" ]; then echo "$c"; return 0; fi
  done
  return 1
}
locate_firefox() {
  local f="${FIREFOX_EXECUTABLE:-}"
  if [ -n "$f" ] && [ -x "$f" ]; then echo "$f"; return 0; fi
  for f in firefox "/Applications/Firefox.app/Contents/MacOS/firefox"; do
    if command -v "$f" >/dev/null 2>&1; then command -v "$f"; return 0; fi
    if [ -x "$f" ]; then echo "$f"; return 0; fi
  done
  return 1
}

DEMO_CELLS=${DEMO_CELLS:-"chrome-dart2js chrome-dart2wasm firefox-dart2js firefox-dart2wasm"}
DEMO_COI_HEADERS_LIST=${DEMO_COI_HEADERS_LIST:-"0 1"}
DEMO_SMOKE_SCOPE=${DEMO_SMOKE_SCOPE:-demos}
DEMO_BOOT_FLOOR=${DEMO_BOOT_FLOOR:-28}
dart --version
for cell in $DEMO_CELLS; do
  browser="${cell%%-*}"
  compiler="${cell#*-}"
  case "$browser" in
    chrome)
      CHROME=$(locate_chrome || true)
      if [ -z "$CHROME" ] || [ ! -x "$CHROME" ]; then
        echo "UNVERIFIED: Chrome unavailable for $cell; browser smoke did not run."
        [ "${DEMO_PAGES_STRICT:-0}" != 1 ] || exit 1
        exit 77
      fi
      export CHROME_EXECUTABLE="$CHROME"
      "$CHROME" --version
      ;;
    firefox)
      FIREFOX=$(locate_firefox || true)
      if [ -z "$FIREFOX" ] || [ ! -x "$FIREFOX" ]; then
        echo "UNVERIFIED: Firefox unavailable for $cell; browser smoke did not run."
        [ "${DEMO_PAGES_STRICT:-0}" != 1 ] || exit 1
        exit 77
      fi
      export FIREFOX_EXECUTABLE="$FIREFOX"
      "$FIREFOX" --version
      ;;
    *)
      echo "FAIL: unsupported demo cell $cell" >&2
      exit 2
      ;;
  esac
  mkdir -p build/demo-smoke-evidence
  for headers in $DEMO_COI_HEADERS_LIST; do
    echo "=== Demo boot cell: $cell (DEMO_COI_HEADERS=$headers, scope=$DEMO_SMOKE_SCOPE, prefix=${PUBLIC_SITE_REPOSITORY:-runyaga/dart_monty}) ==="
    LOG="build/demo-smoke-evidence/${cell}-coi${headers}.jsonl"
    rm -f "$LOG"
    DEMO_BROWSER="$browser" DEMO_COMPILER="$compiler" DEMO_COI_HEADERS="$headers" \
      DEMO_SMOKE_SCOPE="$DEMO_SMOKE_SCOPE" \
      dart test test/legacy/dart_monty/integration/demo_page_boot_test.dart \
      -p vm --run-skipped --tags=demo --reporter=expanded --file-reporter="json:$LOG"
    python3 - "$LOG" "$DEMO_BOOT_FLOOR" "demo-pages/$cell (coi=$headers)" <<'PYFLOOR'
import json
import sys
from pathlib import Path

log_path, floor_arg, label = Path(sys.argv[1]), int(sys.argv[2]), sys.argv[3]
passed = skipped = failed = 0
done_ok = False
for line in log_path.read_text().splitlines():
    if not line.strip():
        continue
    event = json.loads(line)
    kind = event.get('type')
    if kind == 'testDone' and not event.get('hidden'):
        if event.get('skipped'):
            skipped += 1
        elif event.get('result') == 'success':
            passed += 1
        else:
            failed += 1
    elif kind == 'done':
        done_ok = event.get('success') is True
print(f'{label}: {passed} passed, {skipped} skipped, {failed} failed (floor {floor_arg})')
if not done_ok or failed > 0 or skipped > 0 or passed < floor_arg:
    raise SystemExit(
        f'FAIL: {label} failed floor check (passed={passed}, skipped={skipped}, failed={failed}, done={done_ok}, floor={floor_arg})'
    )
PYFLOOR
  done
done
