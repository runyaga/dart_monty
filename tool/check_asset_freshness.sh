#!/usr/bin/env bash
# =============================================================================
# Is the worker wasm current relative to its sources?
# =============================================================================
# lib/assets/dart_monty_worker.wasm is a build artefact and is not tracked in
# git. CI and contributors build it with tool/build_worker_wasm.sh.
# The build is reproducible: an unchanged tree yields the same bytes.
# tool/wasm-provenance.json pins the expected module (sha256 and byte length)
# and the hash of the build inputs.
# Hashing the OUTPUT is therefore useless. Hashing the INPUT is not:
# native/worker/ (minus target/ and deny.toml), the shared toolchain file and
# the build recipes are ordinary files and hash deterministically.
# It also fails if any lib/assets/*.wasm embeds a build-machine absolute path
# (see leaked_paths below). The recipes remap those away
# (tool/rust_remap.sh). A module built some other way would carry the
# builder's home directory into every published copy of the package.
#
# Usage:
#   bash tool/check_asset_freshness.sh                   # verify
#   bash tool/check_asset_freshness.sh --input-hash      # print the input hash
#   bash tool/check_asset_freshness.sh --update [worker] # re-record;
#       tool/prebuild.sh does this.
# =============================================================================
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

RECORD=tool/wasm-provenance.json

# The digest command accepts bytes on stdin on every host.
sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum
  else
    shasum -a 256
  fi
}

# Hashes the files named on stdin (NUL-separated). Order is fixed by
# `LC_ALL=C sort` so the hash is stable across machines: macOS and GNU sort
# collate differently.
hash_files() {
  tr '\0' '\n' | LC_ALL=C sort | while read -r f; do
    [ -f "$f" ] && printf '%s ' "$(sha256 < "$f" | awk '{print $1}')"
  done | sha256 | awk '{print $1}'
}

# Everything lib/assets/dart_monty_worker.wasm is built FROM: every
# file under native/worker/ (sources, the verbatim upstream copy, manifest,
# lock, build.rs), the toolchain file it shares, and the build recipes (cargo
# profile, wasm-opt flags, path remapping, archive timestamps). target/ is
# build output. native/worker/deny.toml is excluded too: it configures cargo
# deny, not the build, so it cannot change the wasm.
# The files the worker wasm is built from, NUL-separated.
worker_source_list() {
  find native/worker -path native/worker/target -prune \
    -o -path native/worker/deny.toml -prune \
    -o -type f -print0 \
    2>/dev/null
  printf '%s\0' native/rust-toolchain.toml tool/build_worker_wasm.sh \
    tool/rust_remap.sh tool/zip_epoch.py
}

worker_source_hash() {
  worker_source_list | hash_files
}

# Where build machines keep home directories: macOS, Linux, and Linux root
# (the usual user in a container).
HOME_ROOTS=(Users home root)

# Any wasm in lib/assets that embeds a build-machine absolute path. Byte-level,
# so it sees panic-location and log strings inside data segments. Three rules:
#
#   denylist   no HOME_ROOTS directory anywhere, in / or \ form.
#   allowlist  every absolute path naming a Rust source file (.rs, optionally
#              :line) starts with a prefix the recipe remaps to
#              (tool/rust_remap.sh: /cargo/, /rustup/, /src/) or rustc's own
#              (/rustc/<hash>/, /rust/deps/). Catches a toolchain outside any
#              home, such as CARGO_HOME=/opt/rust/cargo, and Windows paths
#              (drive letter with either slash, or UNC). Checked twice: split
#              at every delimiter, and with spaces allowed inside a name.
#   layout     every cargo-home layout marker (registry/src/, git/checkouts/,
#              either slash) sits under a /cargo/ that is itself a path root:
#              after whitespace, a control byte or a quote, or after a Rust
#              module path (tracing metadata concatenates `a::b::c` and the
#              file name with no delimiter). Catches /opt/rust/cargo/ inside
#              such a string, and a toolchain directory whose name contains a
#              space (even a trailing one), parenthesis or bracket.
#
# A path starts at /, a drive letter or \\ after a delimiter (NUL, space,
# quote, bracket ...) and runs to the next one; bytes >= 0x80 are path bytes,
# so a non-ASCII directory name does not split a path in two.

leaked_paths() {
  python3 -I - "${HOME_ROOTS[@]}" <<'PY'
import glob, re, sys
deny = [s for r in sys.argv[1:] for s in (f"/{r}/".encode(), f"\\{r}\\".encode())]
allowed = (b"/cargo/", b"/rustup/", b"/src/", b"/rustc/", b"/rust/deps/")
stop = rb"\x00-\x20\x7f\"'`()\[\]<>{},;="
path = re.compile(rb"(?<![^" + stop + rb"])(?:/|[A-Za-z]:[/\\]|\\\\)[^" + stop + rb"]+")
rust_src = re.compile(rb"\.rs(?::|$)")
# The same, but a directory name may contain spaces: from a path start up to
# the first .rs that ends a file name.
spaced_src = re.compile(rb"(?<![^" + stop + rb"])(?:/|[A-Za-z]:[/\\]|\\\\)"
                        rb"[^\x00-\x1f\x7f\"'`<>]*?\.rs(?![A-Za-z0-9_])")
marker = re.compile(rb"(?:registry|git)[/\\](?:src|checkouts)[/\\]")
# Stricter than `stop`: a bracket or parenthesis can be part of a directory
# name, such as "/opt/Toolchain (stable)/cargo/".
root_boundary = re.compile(rb"[\x00-\x20\x7f\"'`]")
# A space is a root only if no directory component runs into it: catches a
# cargo home like "/opt/Toolchain /cargo" (trailing space in a name).
space_in_dir = re.compile(
    rb"/(?:(?!\.rs)[^/\x00-\x1f])*[ ]/cargo/(?:registry|git)[/\\](?:src|checkouts)[/\\]")
module_path = re.compile(rb"(?:[A-Za-z_][A-Za-z0-9_]*::)+[A-Za-z_][A-Za-z0-9_]*$")


def cargo_rooted(data, at):
    """True if the marker at `at` sits under a /cargo/ that starts a path."""
    root = at - len(b"/cargo/")
    if root < 0 or data[root:at] != b"/cargo/":
        return False
    if root == 0 or root_boundary.match(data[root - 1:root]):
        return True
    return module_path.search(data[max(0, root - 256):root]) is not None


rc = 0
for f in sorted(glob.glob("lib/assets/*.wasm")):
    try:
        data = open(f, "rb").read()
    except OSError as e:
        print(f"FAIL: cannot read {f}: {e}")
        rc = 1
        continue
    homes = sum(data.count(d) for d in deny)
    # Keyed by start offset: both extractors find most paths.
    srcs = {p.start(): p.group() for p in path.finditer(data)
            if rust_src.search(p.group())}
    srcs.update({p.start(): p.group() for p in spaced_src.finditer(data)})
    srcs = list(srcs.values())
    outside = sum(1 for p in srcs if not p.startswith(allowed))
    layout = sum(1 for m in marker.finditer(data)
                 if not cargo_rooted(data, m.start()))
    layout += len(space_in_dir.findall(data))
    if homes or outside or layout:
        print(f"FAIL: {f} embeds build-machine absolute paths: {homes} under a "
              f"home-directory root, {outside} of {len(srcs)} Rust source paths "
              f"outside the remapped prefixes, {layout} cargo-home paths not "
              "rooted at /cargo/.")
        rc = 1
if rc:
    print("  Rebuild through the recipe, which remaps them: bash tool/prebuild.sh")
sys.exit(rc)
PY
}

# The cache key CI uses: the hash of the build inputs alone, so it needs
# neither lib/assets nor the record.
if [ "${1:-}" = "--input-hash" ]; then
  INPUT_HASH=$(worker_source_hash)
  if [ -z "$INPUT_HASH" ]; then
    echo "FAIL: cannot compute the worker input hash." >&2
    exit 1
  fi
  printf '%s\n' "$INPUT_HASH"
  exit 0
fi

HAVE_WORKER=$(worker_source_hash)

if [ "${1:-}" = "--update" ]; then
  case "${2:-worker}" in
    worker) ;;
    *) echo "FAIL: the only --update scope is worker (got '${2}')"
       exit 2 ;;
  esac
  if [ ! -f lib/assets/dart_monty_worker.wasm ]; then
    echo "FAIL: lib/assets/dart_monty_worker.wasm is missing. Build it: bash tool/build_worker_wasm.sh"
    exit 1
  fi
  python3 - "$HAVE_WORKER" <<'PY'
import hashlib, json, sys
have_worker = sys.argv[1]
p = 'tool/wasm-provenance.json'
try:
    d = json.load(open(p))
except FileNotFoundError:
    d = {}
name = 'dart_monty_worker.wasm'
blob = open(f'lib/assets/{name}', 'rb').read()
d.setdefault('assets', {})[name] = {
    'bytes': len(blob), 'sha256': hashlib.sha256(blob).hexdigest()}
d['worker_source_sha256'] = have_worker
d['_worker_source_sha256_comment'] = (
    'sha256 over every file under native/worker/ (target/ and deny.toml '
    'excluded), native/rust-toolchain.toml, tool/build_worker_wasm.sh, '
    'tool/rust_remap.sh and tool/zip_epoch.py -- the INPUTS to '
    'lib/assets/dart_monty_worker.wasm. Updated by '
    'tool/prebuild.sh.')
print(f"  recorded worker_source_sha256 = {have_worker[:16]}…")
with open(p, 'w') as fh:
    json.dump(d, fh, indent=2, sort_keys=True)
    fh.write('\n')
PY
  exit $?
fi

PATHS_RC=0
leaked_paths || PATHS_RC=1

if [ ! -f "$RECORD" ]; then
  echo "FAIL: $RECORD is missing — cannot tell whether the assets are current."
  exit 1
fi

recorded() {
  python3 -c "import json,sys;print(json.load(open('$RECORD')).get(sys.argv[1],''))" "$1"
}
WANT_WORKER=$(recorded worker_source_sha256)

if [ -z "$WANT_WORKER" ]; then
  echo "FAIL: $RECORD lacks worker_source_sha256."
  echo "  Run: bash tool/prebuild.sh   (or: bash tool/check_asset_freshness.sh --update)"
  exit 1
fi

# The module is a build artefact, not a tracked file: it has to be there.
MODULE=lib/assets/dart_monty_worker.wasm

if [ ! -f "$MODULE" ]; then
  echo "FAIL: $MODULE is missing. Build it: bash tool/build_worker_wasm.sh"
  exit 1
fi

if [ "$HAVE_WORKER" != "$WANT_WORKER" ]; then
  echo "FAIL: lib/assets/dart_monty_worker.wasm is STALE."
  echo "  worker sources hash to : $HAVE_WORKER"
  echo "  the wasm was built from: $WANT_WORKER"
  echo
  echo "  Something under native/worker/, native/rust-toolchain.toml or the recipes"
  echo "  (tool/build_worker_wasm.sh, tool/rust_remap.sh, tool/zip_epoch.py) changed"
  echo "  since the worker wasm was last built, so the browser WorkerChannel runs a"
  echo "  module that recipe did not produce."
  echo
  echo "  Fix:  bash tool/prebuild.sh   (rebuilds and re-records)"
  echo
  echo "  Hashed inputs, in hash order:"
  worker_source_list | tr '\0' '\n' | LC_ALL=C sort | while read -r f; do
    [ -f "$f" ] && printf '    %s  %s\n' "$(sha256 < "$f" | awk '{print $1}')" "$f"
  done
  echo "  Uncommitted changes under the inputs:"
  git status --short -- native/worker native/rust-toolchain.toml \
    tool/build_worker_wasm.sh tool/rust_remap.sh tool/zip_epoch.py | sed 's/^/    /'
  exit 1
fi

# The module on disk must be the one the record pins: same bytes, same length.
python3 - "$MODULE" "$RECORD" <<'PY'
import hashlib, json, sys
module, record_path = sys.argv[1], sys.argv[2]
name = 'dart_monty_worker.wasm'
blob = open(module, 'rb').read()
current = (hashlib.sha256(blob).hexdigest(), len(blob))
record = json.load(open(record_path))
entry = record.get('assets', {}).get(name)
if entry is None:
    print(f"FAIL: {record_path} lacks assets.{name}.")
    print("  Run: bash tool/prebuild.sh   (or: bash tool/check_asset_freshness.sh --update)")
    raise SystemExit(1)
want = (entry.get('sha256', ''), entry.get('bytes'))
if want == current:
    raise SystemExit(0)
print(f"FAIL: {module} does not match {record_path}.")
print(f"  recorded sha256: {want[0]}")
print(f"  current   sha256: {current[0]}")
print(f"  recorded bytes : {want[1]}")
print(f"  current   bytes : {current[1]}")
print("  Build it: bash tool/build_worker_wasm.sh")
raise SystemExit(1)
PY
MODULE_RC=$?
[ "$MODULE_RC" -eq 0 ] || exit 1

[ "$PATHS_RC" -eq 0 ] || exit 1

echo "OK: worker wasm matches native/worker ($HAVE_WORKER)"
echo "OK: no wasm embeds a build-machine absolute path"
