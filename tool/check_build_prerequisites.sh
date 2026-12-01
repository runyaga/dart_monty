#!/usr/bin/env bash
# Checks the pinned native or WASM build prerequisites.
set -euo pipefail
command -v rustup >/dev/null || { echo 'FAIL: install rustup and Rust 1.99.0' >&2; exit 1; }
test "$(rustc +1.99.0 --version | awk '{print $2}')" = 1.99.0 || { echo 'FAIL: install Rust with rustup toolchain install 1.99.0' >&2; exit 1; }
if ! command -v sha256sum >/dev/null && ! command -v shasum >/dev/null; then
  echo 'FAIL: install sha256sum or shasum for SHA-256 verification' >&2
  exit 1
fi
command -v cargo >/dev/null || { echo 'FAIL: Cargo 1.99.0 is required' >&2; exit 1; }
if [ "${1:-}" = wasm ]; then
  [ "$(uname -s)/$(uname -m)" = Linux/aarch64 ] || { echo 'FAIL: WASM builds require Linux ARM64' >&2; exit 1; }
  rustup target list --installed --toolchain 1.99.0 | grep -qx wasm32-wasip1 || { echo 'FAIL: run rustup target add --toolchain 1.99.0 wasm32-wasip1' >&2; exit 1; }
fi
