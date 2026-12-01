#!/usr/bin/env bash
#
# Build the host worker executable and FFI library, then copy both outputs.
# The stamp records the production inputs and copied binary hashes.
#
#   bash tool/build_worker.sh            # build, then copy
#   bash tool/build_worker.sh --print    # print both destination paths
#   bash tool/build_worker.sh --check    # verify the copied outputs
#   bash tool/build_worker.sh --input-hash # print the input digest
#
# Requires rustup and the toolchain in native/rust-toolchain.toml.

set -euo pipefail

cd "$(dirname "$0")/.."

case "$(uname -s)" in
  Darwin) os=macos ;;
  Linux) os=linux ;;
  MINGW* | MSYS* | CYGWIN*) os=windows ;;
  *) echo "build_worker: unsupported OS $(uname -s)" >&2; exit 2 ;;
esac
case "$(uname -m)" in
  x86_64 | amd64) arch=x64 ;;
  arm64 | aarch64) arch=arm64 ;;
  *) echo "build_worker: unsupported architecture $(uname -m)" >&2; exit 2 ;;
esac
exe=dart_monty_worker
[ "$os" = windows ] && exe=dart_monty_worker.exe
dest="lib/src/bin/$os-$arch/$exe"
case "$os" in
  macos) library=libdart_monty_worker.dylib ;;
  linux) library=libdart_monty_worker.so ;;
  windows) library=dart_monty_worker.dll ;;
esac
lib_dest="lib/src/bin/$os-$arch/$library"

stamp="$dest.stamp"

# The digest tool. `sha256sum` is the GNU coreutils name: Linux has it, and
# so does the Git Bash the Windows runner runs this script under. `shasum -a
# 256` is the Perl script macOS ships under that name. The rule is: use
# `sha256sum` when it exists, `shasum -a 256` otherwise, and fail loudly when
# neither is there. The Windows runner has no `shasum`, so a fixed
# `shasum -a 256` call failed there and every hash came back EMPTY, with the
# stamp recording empty digests and the log never saying why. The choice is
# printed, so it is visible in the log.
if command -v sha256sum >/dev/null 2>&1; then
  sha_tool=sha256sum
elif command -v shasum >/dev/null 2>&1; then
  sha_tool=shasum
else
  echo "build_worker: neither sha256sum nor shasum is available" >&2
  exit 1
fi

# The bare 64-character hex digest of stdin, whatever the tool is called.
sha() {
  case "$sha_tool" in
    sha256sum) sha256sum | awk '{print $1}' ;;
    shasum) shasum -a 256 | awk '{print $1}' ;;
    *)
      echo "build_worker: no digest tool (sha_tool=$sha_tool)" >&2
      return 1
      ;;
  esac
}

# Source paths and content digests include repository Cargo configuration.
source_files() {
  {
    find native/worker/src native/worker/upstream native/dart_port/src -type f -print
    # Cargo configuration native/worker inherits, as well as its own. (A
    # CARGO_HOME config is hashed by content below: it lives outside the
    # repository, so its path would differ between machines.)
    find .cargo native/.cargo native/worker/.cargo -maxdepth 1 -type f \
      -name 'config*' -print 2>/dev/null || true
    printf '%s\n' native/worker/Cargo.toml native/worker/Cargo.lock \
      native/worker/build.rs native/rust-toolchain.toml tool/build_worker.sh
  } | LC_ALL=C sort | while read -r f; do
    printf '%s %s\n' "$f" "$(sha < "$f")"
  done
}

rustc_version() {
  (cd native/worker && "${RUSTC:-rustc}" -vV)
}

build_env() {
  env | LC_ALL=C sort | grep -E \
    '^(RUSTC(_WRAPPER|_WORKSPACE_WRAPPER)?|RUSTFLAGS|CARGO_ENCODED_RUSTFLAGS|CARGO_BUILD_[A-Z_]+|CARGO_PROFILE_[A-Z_]+|CARGO_TARGET_[A-Z0-9_]+_(RUSTFLAGS|LINKER))=' \
    || true
}

cargo_home_config() {
  for f in "${CARGO_HOME:-$HOME/.cargo}"/config "${CARGO_HOME:-$HOME/.cargo}"/config.toml; do
    [ -f "$f" ] && printf 'cargo-home %s\n' "$(sha < "$f")"
  done
  return 0
}

# One snapshot supplies the cache digest and every input field in the stamp.
input_fields() {
  local compiler
  compiler="$(rustc_version)" || return 1
  printf 'files %s\nrustc %s\nenv %s\ncargo-home %s\n' \
    "$(source_files | sha)" "$(printf '%s\n' "$compiler" | sha)" \
    "$(build_env | sha)" "$(cargo_home_config | sha)"
}

source_hash() {
  local inputs
  inputs="$(input_fields)" || return 1
  printf '%s\n' "$inputs" | sha
}

stamp_line() {
  local inputs digest
  inputs="$(input_fields)" || return 1
  digest="$(printf '%s\n' "$inputs" | sha)"
  printf 'source %s exe %s lib %s\n' "$digest" "$(sha < "$dest")" "$(sha < "$lib_dest")"
  printf '%s\n' "$inputs"
}

case "${1:-}" in
  --input-hash)
    source_hash || exit 1
    exit 0
    ;;
  --print)
    printf '%s\n' "$dest" "$lib_dest"
    exit 0
    ;;
  --check)
    if [ ! -f "$dest" ] || [ ! -f "$lib_dest" ] || [ ! -f "$stamp" ]; then
      echo "build_worker: missing worker, library or stamp at $(dirname "$dest"). Run: bash tool/build_worker.sh" >&2
      exit 1
    fi
    current_stamp="$(stamp_line)" || exit 1
    if [ "$current_stamp" != "$(cat "$stamp")" ]; then
      echo "build_worker: $dest is STALE:" >&2
      for part in files rustc env cargo-home; do
        expected="$(printf '%s\n' "$current_stamp" | grep "^$part ")"
        recorded="$(grep "^$part " "$stamp" || true)"
        if [ "$expected" != "$recorded" ]; then
          case "$part" in
            files) reason="source files" ;;
            rustc) reason="rustc version" ;;
            env) reason="env" ;;
            cargo-home) reason="cargo-home config" ;;
          esac
          echo "  $reason differs (recorded: ${recorded:-missing}, current: $expected)" >&2
        fi
      done
      if [ "$(printf '%s\n' "$current_stamp" | head -n 1)" != "$(head -n 1 "$stamp")" ]; then
        for part in source exe lib; do
          current="$(printf '%s\n' "$current_stamp" | awk -v field="$part" 'NR == 1 {for (i=1; i<NF; i+=2) if ($i == field) print $(i+1)}')"
          recorded="$(awk -v field="$part" 'NR == 1 {for (i=1; i<NF; i+=2) if ($i == field) print $(i+1)}' "$stamp")"
          if [ "$current" != "$recorded" ]; then
            echo "  $part differs (recorded: ${recorded:-missing}, current: $current)" >&2
          fi
        done
      fi
      echo "  Run: bash tool/build_worker.sh" >&2
      exit 1
    fi
    echo "build_worker: $dest and $lib_dest are fresh"
    exit 0
    ;;
  "") ;;
  *) echo "usage: build_worker.sh [--print|--check|--input-hash]" >&2; exit 2 ;;
esac

# One absolute target directory for Cargo and for the copy: a relative
# CARGO_TARGET_DIR would resolve against native/worker for Cargo but against
# the repository root here.
target_dir="${CARGO_TARGET_DIR:-native/worker/target}"
case "$target_dir" in
  /* | [A-Za-z]:[\\/]*) ;;
  *) target_dir="$PWD/$target_dir" ;;
esac
# Cargo on Windows reads /c/... as a path on the current drive.
if [ "$os" = windows ]; then
  target_dir="$(cygpath -m "$target_dir")"
fi
# Windows installs Python as python, often without python3.
python=python3
command -v python3 >/dev/null 2>&1 || python=python
# The executable Cargo reports for THIS build, not a path guessed from the
# target directory: with CARGO_BUILD_TARGET set it lands under
# <target>/<triple>/release/, and a guess would copy, and stamp as fresh, an
# older binary.
built="$(cd native/worker && CARGO_TARGET_DIR="$target_dir" \
  cargo build --locked --release --bin dart_monty_worker --lib \
  --message-format=json-render-diagnostics |
  "$python" -I -c 'import json, sys
messages = [m for m in map(json.loads, sys.stdin)
            if m.get("reason") == "compiler-artifact"
            and m["target"]["name"] == "dart_monty_worker"]
exes = [m["executable"] for m in messages if m.get("executable")]
libs = [p for m in messages if "cdylib" in m["target"]["crate_types"]
        for p in m["filenames"] if p.endswith((".dylib", ".so", ".dll"))]
if len(exes) != 1 or len(libs) != 1:
    sys.exit("build_worker: expected exactly one executable and one cdylib")
print(exes[0])
print(libs[0])')"
built_exe="$(printf '%s\n' "$built" | sed -n '1p')"
built_lib="$(printf '%s\n' "$built" | sed -n '2p')"

mkdir -p "$(dirname "$dest")"
cp "$built_exe" "$dest"
# A host may still map the previous inode. Never truncate it during rebuilds.
lib_temp="$(mktemp "$lib_dest.tmp.XXXXXX")"
trap 'rm -f "$lib_temp"' EXIT
cp -p "$built_lib" "$lib_temp"
mv -f "$lib_temp" "$lib_dest"
chmod +x "$dest"
stamp_line > "$stamp"
printf 'build_worker: %s\n' "$dest" "$lib_dest"
