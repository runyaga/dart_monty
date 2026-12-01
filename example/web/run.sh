#!/usr/bin/env bash
# Resolves package assets, compiles web examples and serves them on loopback.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
EXAMPLE="$ROOT/example/web"
WEB_DIR="$EXAMPLE/web"
FIXTURES_SRC="$ROOT/test/legacy/dart_monty/fixtures/python_ladder"
PORT="${PORT:-8088}"
NO_OPEN="${NO_OPEN:-0}"
[[ "$PORT" =~ ^[0-9]{1,5}$ ]] && [ "$PORT" -ge 1 ] && [ "$PORT" -le 65535 ] || { echo 'FAIL: PORT must be an integer from 1 through 65535' >&2; exit 2; }
case "$NO_OPEN" in 0|1) ;; *) echo 'FAIL: NO_OPEN must be 0 or 1' >&2; exit 2 ;; esac
SERVER_PID=''
created=()
created_dirs=()
cleanup() {
  result=$?
  trap - EXIT INT TERM
  if [ -n "$SERVER_PID" ]; then
    kill -TERM "$SERVER_PID" 2>/dev/null || true
    if ! wait "$SERVER_PID" 2>/dev/null; then :; fi
    SERVER_PID=''
  fi
  for path in "${created[@]}"; do rm -f -- "$path"; done
  for path in "${created_dirs[@]}"; do rmdir -- "$path" 2>/dev/null || true; done
  exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
# Refuse pre-existing output so cleanup only removes files created here.
outputs=(dart_monty_worker.js dart_monty_worker.wasm ladder_showcase.dart.js ladder_showcase.dart.js.deps ladder_showcase.dart.js.map visualizer.dart.js visualizer.dart.js.deps visualizer.dart.js.map vfs_demo.dart.js vfs_demo.dart.js.deps vfs_demo.dart.js.map)
for name in "${outputs[@]}"; do [ ! -e "$WEB_DIR/$name" ] || { echo "FAIL: output already exists: $WEB_DIR/$name" >&2; exit 1; }; done
[ ! -e "$WEB_DIR/fixtures" ] || { echo 'FAIL: fixture output already exists' >&2; exit 1; }
for name in "${outputs[@]}"; do created+=("$WEB_DIR/$name"); done
cd "$EXAMPLE"
dart pub get >/dev/null
# Resolve the package root from the example's independent package configuration.
dart pub get >/dev/null
if [ -n "${DART_MONTY_CORE_DIR:-}" ]; then
  [ -d "$DART_MONTY_CORE_DIR/lib/assets" ] || { echo 'FAIL: DART_MONTY_CORE_DIR has no lib/assets' >&2; exit 1; }
  CORE_ASSETS="$DART_MONTY_CORE_DIR/lib/assets"
else
  CORE_ROOT="$(python3 "$ROOT/tool/core_root.py" "$EXAMPLE/.dart_tool/package_config.json")"
  CORE_ASSETS="${CORE_ROOT%/}/lib/assets"
  [ -d "$CORE_ASSETS" ] || { echo "FAIL: could not locate assets at $CORE_ASSETS" >&2; exit 1; }
fi
for name in dart_monty_worker.js dart_monty_worker.wasm; do cp "$CORE_ASSETS/$name" "$WEB_DIR/$name"; done
mkdir "$WEB_DIR/fixtures"; created_dirs+=("$WEB_DIR/fixtures")
fixtures=("$FIXTURES_SRC"/tier_*.json)
for fixture in "${fixtures[@]}"; do created+=("$WEB_DIR/fixtures/${fixture##*/}"); done
for fixture in "${fixtures[@]}"; do cp "$fixture" "$WEB_DIR/fixtures/"; done
cd "$EXAMPLE"
dart compile js bin/ladder_showcase.dart -o "$WEB_DIR/ladder_showcase.dart.js"
dart compile js bin/visualizer.dart -o "$WEB_DIR/visualizer.dart.js"
dart compile js bin/vfs_demo.dart -o "$WEB_DIR/vfs_demo.dart.js"
python3 - "$WEB_DIR" "$PORT" <<'PY' &
import functools,http.server,sys
root,port=sys.argv[1],int(sys.argv[2])
class Handler(http.server.SimpleHTTPRequestHandler):
    def end_headers(self):
        self.send_header('Cross-Origin-Opener-Policy','same-origin')
        self.send_header('Cross-Origin-Embedder-Policy','require-corp')
        self.send_header('Cache-Control','no-store')
        super().end_headers()
    def guess_type(self,path):
        if path.endswith('.mjs'): return 'application/javascript'
        if path.endswith('.wasm'): return 'application/wasm'
        return super().guess_type(path)
http.server.HTTPServer(('127.0.0.1',port),functools.partial(Handler,directory=root)).serve_forever()
PY
SERVER_PID=$!
ready=0
for _ in $(seq 1 50); do
  kill -0 "$SERVER_PID" 2>/dev/null || { wait "$SERVER_PID" || true; echo 'FAIL: server startup failed' >&2; exit 1; }
  if python3 - "$PORT" <<'PY'
import socket,sys
try:
 s=socket.create_connection(('127.0.0.1',int(sys.argv[1])),.15); s.close()
except OSError: raise SystemExit(1)
PY
  then ready=1; break; fi
  sleep .1
done
[ "$ready" = 1 ] || { echo 'FAIL: server did not become ready' >&2; exit 1; }
url="http://127.0.0.1:$PORT/"
echo "Serving $url"
if [ "$NO_OPEN" = 0 ] && command -v open >/dev/null 2>&1; then open "$url"; fi
wait "$SERVER_PID"
