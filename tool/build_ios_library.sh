#!/usr/bin/env bash
#
# Build the iOS worker library for one release target with the same cargo
# command and environment as the build hook's source build.
#
#   bash tool/build_ios_library.sh ios-arm64
#   bash tool/build_ios_library.sh ios-arm64-simulator
#   bash tool/build_ios_library.sh ios-x64-simulator
#
# Writes lib/src/bin/<target>/libdart_monty_worker.dylib. Requires macOS with
# Xcode, rustup and the toolchain in native/rust-toolchain.toml.

set -euo pipefail

cd "$(dirname "$0")/.."

target="${1:-}"
case "$target" in
  ios-arm64) triple=aarch64-apple-ios ;;
  ios-arm64-simulator) triple=aarch64-apple-ios-sim ;;
  ios-x64-simulator) triple=x86_64-apple-ios ;;
  *) echo "build_ios_library: target must be ios-arm64, ios-arm64-simulator or ios-x64-simulator" >&2; exit 2 ;;
esac
[ "$(uname -s)" = Darwin ] || { echo "build_ios_library: requires macOS" >&2; exit 2; }

# Flutter's minimum iOS version. A library built for a later version fails
# to load on devices that the app supports. The arm64 simulator target has a
# floor of 14.0, which every Apple silicon simulator meets.
export IPHONEOS_DEPLOYMENT_TARGET=13.0

target_dir="${CARGO_TARGET_DIR:-native/worker/target}"
case "$target_dir" in
  /*) ;;
  *) target_dir="$PWD/$target_dir" ;;
esac

(cd native/worker && rustup target add "$triple" >/dev/null)

python=python3
built="$(cd native/worker && HOST_CC=/usr/bin/cc HOST_CXX=/usr/bin/c++ \
  CARGO_TARGET_DIR="$target_dir" \
  cargo build --locked --release --lib --target "$triple" \
  --message-format=json-render-diagnostics |
  "$python" -I -c 'import json, sys
messages = [m for m in map(json.loads, sys.stdin)
            if m.get("reason") == "compiler-artifact"
            and m["target"]["name"] == "dart_monty_worker"]
libs = [p for m in messages if "cdylib" in m["target"]["crate_types"]
        for p in m["filenames"] if p.endswith(".dylib")]
if len(libs) != 1:
    sys.exit("build_ios_library: expected exactly one cdylib")
print(libs[0])')"

dest="lib/src/bin/$target/libdart_monty_worker.dylib"
mkdir -p "$(dirname "$dest")"
cp -p "$built" "$dest"
# The linker records the build path as the install name. Flutter embeds the
# library under @rpath, so the install name names it there.
install_name_tool -id @rpath/libdart_monty_worker.dylib "$dest" 2>/dev/null
codesign --force --sign - "$dest"
printf 'build_ios_library: %s\n' "$dest"
