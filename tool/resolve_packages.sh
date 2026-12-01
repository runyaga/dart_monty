#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
for package in example example/core example/native example/web; do
  test -f "$package/pubspec.yaml"
  (cd "$package" && dart pub get)
done
