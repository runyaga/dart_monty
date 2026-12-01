#!/usr/bin/env bash
# =============================================================================
# build_worker_wasm.sh - the recipe for lib/assets/dart_monty_worker.wasm
# (O7). Run through tool/prebuild.sh, which also re-records provenance.
# =============================================================================
# Its own file because it is an INPUT to the asset: tool/check_asset_freshness
# .sh hashes it with native/worker/, so a changed profile or wasm-opt flag set
# reads as a stale asset until the module is rebuilt with it.
#
# The module is reproducible only on linux/arm64, so every other host builds
# it in the pinned container below. The build normalizes the typeshed
# archives, which carry the build time.
#
# Usage: bash tool/build_worker_wasm.sh
# =============================================================================
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
source tool/rust_remap.sh

# The host the module is byte-identical on. Cargo folds the host platform
# into crate identities, so every other host builds different bytes.
WASM_BUILD_HOST="aarch64-unknown-linux-gnu"

# The container the other hosts build in, pinned by digest.
WASM_CONTAINER_IMAGE="docker.io/library/rust@sha256:7dabf6d6fc774b4a25df2c10bd97cd9dfd444d1e3667bb607d29b31b4cd54d8c"

# The Dart SDK the container downloads for the module's wasm-opt step, pinned
# by checksum.
DART_SDK_URL="https://storage.googleapis.com/dart-archive/channels/stable/release/3.14.0/sdk/dartsdk-linux-arm64-release.zip"
DART_SDK_SHA256="2bb9a19418ced8d9f5cc9e7faa2dcbbc7dc93882b287b8cd8db859efa191c888"

# The build host, as the pinned toolchain in native/ sees it. Rustup picks the
# toolchain from the directory it runs in, so rustc answers from native/. A
# missing rustc leaves the host unknown.
build_host() {
  local host=''
  if [ -d native ]; then
    host="$( (cd native && rustc -vV 2>/dev/null) \
      | awk '$1 == "host:" { print $2; exit }' )" || host=''
  fi
  printf '%s\n' "$host"
}

# The container build: the same recipe, on the pinned image, for a host that
# is not linux/arm64. The package tree goes in read-only, the module comes
# out.
build_in_container() {
  local runtime pkg_dir out_dir inner
  if command -v podman >/dev/null 2>&1; then
    runtime=podman
  elif command -v docker >/dev/null 2>&1; then
    runtime=docker
  else
    echo "FAIL: the worker wasm builds on linux/arm64 only. Install podman or docker, or build on an aarch64 Linux host." >&2
    exit 1
  fi
  pkg_dir="$PWD"
  out_dir="$(mktemp -d)"
  trap "rm -rf '$out_dir'" EXIT
  inner="$(cat <<'CONTAINER'
set -euo pipefail

# The package tree, copied out of the read-only mount. The previous module
# and the build output stay behind.
mkdir -p /build/dart_monty
tar -C /src -cf - \
  --exclude=./native/worker/target \
  --exclude=./lib/assets/dart_monty_worker.wasm . \
  | tar -C /build/dart_monty -xf -
cd /build/dart_monty
mkdir -p lib/assets

# python3 checksums the SDK and unpacks it.
if ! command -v python3 >/dev/null 2>&1; then
  apt-get update
  DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends python3
fi

sdk_zip=/tmp/dart-sdk.zip
if command -v curl >/dev/null 2>&1; then
  curl -fsSL -o "$sdk_zip" "$DART_SDK_URL"
elif command -v wget >/dev/null 2>&1; then
  wget -q -O "$sdk_zip" "$DART_SDK_URL"
else
  echo "FAIL: no curl or wget to download the Dart SDK." >&2
  exit 1
fi

python3 - "$sdk_zip" "$DART_SDK_SHA256" <<'PY'
import hashlib
import sys

path, want = sys.argv[1], sys.argv[2]
with open(path, 'rb') as stream:
    have = hashlib.sha256(stream.read()).hexdigest()
if have != want:
    raise SystemExit(f'FAIL: {path} has sha256 {have}, expected {want}')
PY

python3 - "$sdk_zip" /opt <<'PY'
import os
import sys
import zipfile

# extractall drops the mode bits, and wasm-opt must stay executable.
with zipfile.ZipFile(sys.argv[1]) as archive:
    for info in archive.infolist():
        path = archive.extract(info, sys.argv[2])
        mode = (info.external_attr >> 16) & 0o777
        if mode:
            os.chmod(path, mode)
PY

export DART_SDK=/opt/dart-sdk

# The toolchain native/rust-toolchain.toml pins, with its wasm32 target.
cd /build/dart_monty/native
rustup toolchain install
rustup target add wasm32-wasip1

cd /build/dart_monty
DART_MONTY_WASM_IN_CONTAINER=1 bash tool/build_worker_wasm.sh

cp /build/dart_monty/lib/assets/dart_monty_worker.wasm /out/dart_monty_worker.wasm
CONTAINER
)"
  echo "[prebuild] Building the worker wasm in the pinned container ($runtime)..."
  "$runtime" run --rm \
    --platform linux/arm64 \
    -e "DART_SDK_URL=$DART_SDK_URL" \
    -e "DART_SDK_SHA256=$DART_SDK_SHA256" \
    -v "$pkg_dir:/src:ro" \
    -v "$out_dir:/out" \
    "$WASM_CONTAINER_IMAGE" \
    bash -c "$inner"
  if [ ! -f "$out_dir/dart_monty_worker.wasm" ]; then
    echo "FAIL: the container build produced no dart_monty_worker.wasm." >&2
    exit 1
  fi
  mkdir -p lib/assets
  cp "$out_dir/dart_monty_worker.wasm" lib/assets/dart_monty_worker.wasm.tmp
  mv lib/assets/dart_monty_worker.wasm.tmp lib/assets/dart_monty_worker.wasm
  rm -rf "$out_dir"
  trap - EXIT
}

# The Dart SDK's bundled wasm-opt (binaryen), so the O7 asset is optimised by
# the same binaryen as the SDK CI pins. `dart` may be the SDK's own launcher
# (dart-sdk/bin/dart) or Flutter's wrapper (flutter/bin/dart, SDK in
# bin/cache/dart-sdk). DART_SDK overrides both.
sdk_wasm_opt() {
  local bin candidate
  if [ -n "${DART_SDK:-}" ]; then
    candidate="$DART_SDK/bin/utils/wasm-opt"
  else
    bin="$(dirname "$(python3 -c 'import os,shutil,sys; print(os.path.realpath(shutil.which("dart") or sys.exit("dart not on PATH")))')")"
    candidate="$bin/utils/wasm-opt"
    [ -x "$candidate" ] || candidate="$bin/cache/dart-sdk/bin/utils/wasm-opt"
  fi
  [ -x "$candidate" ] || { echo "FATAL: no wasm-opt at $candidate (set DART_SDK)" >&2; return 1; }
  printf '%s\n' "$candidate"
}

# O7: the worker crate's `mixd` profile with a 2 MiB shadow stack (set by
# native/worker/build.rs), then the SDK's wasm-opt -Os with the B4c/B4e
# feature set. -Os grows the gzip size a little over the plain cargo output;
# O7 accepts that for the recursion-depth margin it buys.
build_worker_wasm() {
  local wasm_opt raw out=lib/assets/dart_monty_worker.wasm
  wasm_opt="$(sdk_wasm_opt)"
  echo "[prebuild] Building the worker wasm (native/worker, profile mixd)..."
  # Build-machine paths are remapped by tool/rust_remap.sh (see there).
  #
  # --target-dir is explicit so `raw` below is the module THIS build wrote: an
  # inherited CARGO_TARGET_DIR (or a configured one) would otherwise build
  # elsewhere and leave an older module at the path wasm-opt reads.
  local target_dir="$PWD/native/worker/target"
  cargo_build() {
    (cd native/worker && env -u RUSTFLAGS \
      CARGO_ENCODED_RUSTFLAGS="$(remap_rustflags "$PWD")" \
      cargo build --locked --profile mixd --lib --target wasm32-wasip1 \
        --target-dir "$target_dir")
  }
  cargo_build
  # The typeshed archives that build scripts generate carry the build time and
  # a directory-walk order. Rewriting them in name order with a fixed time makes
  # the module reproducible until upstream stops stamping them (#617).
  local archives=()
  local archive
  for archive in "$target_dir"/wasm32-wasip1/mixd/build/*/out/zipped_typeshed.zip; do
    [ -f "$archive" ] || continue
    archives+=("$archive")
  done
  if [ "${#archives[@]}" -eq 0 ]; then
    echo "FATAL: no zipped_typeshed.zip under $target_dir/wasm32-wasip1/mixd/build/*/out/" >&2
    return 1
  fi
  python3 -I tool/zip_epoch.py "${archives[@]}"
  # The archives changed on disk, so cargo rebuilds and relinks the module with them.
  cargo_build
  raw="$target_dir/wasm32-wasip1/mixd/dart_monty_worker.wasm"
  echo "[prebuild] $("$wasm_opt" --version)"
  "$wasm_opt" \
    --enable-bulk-memory --enable-bulk-memory-opt --enable-sign-ext \
    --enable-mutable-globals --enable-nontrapping-float-to-int \
    --enable-multivalue --enable-reference-types \
    --enable-call-indirect-overlong \
    -Os "$raw" -o "$out.tmp"
  mv "$out.tmp" "$out"
}

# A failed build leaves no module, so nothing can verify a stale one.
rm -f lib/assets/dart_monty_worker.wasm lib/assets/dart_monty_worker.wasm.tmp

HOST="$(build_host)"
if [ -z "$HOST" ]; then
  echo "[prebuild] Build host unknown (rustc did not answer from native/)." >&2
elif [ "$HOST" != "$WASM_BUILD_HOST" ]; then
  echo "[prebuild] Build host is $HOST, not $WASM_BUILD_HOST." >&2
fi

if [ "$HOST" = "$WASM_BUILD_HOST" ]; then
  build_worker_wasm
elif [ "${DART_MONTY_WASM_IN_CONTAINER:-}" = "1" ]; then
  echo "FAIL: DART_MONTY_WASM_IN_CONTAINER=1 but the build host is ${HOST:-unknown}, not ${WASM_BUILD_HOST}." >&2
  echo "FAIL: the worker wasm builds on linux/arm64 only, so a container on another platform builds different bytes." >&2
  exit 1
else
  build_in_container
fi
