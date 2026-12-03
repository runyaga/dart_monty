#!/usr/bin/env bash
# =============================================================================
# Native Example Runner
# =============================================================================
# Runs the native Dart examples. Python runs in dart_monty's worker
# process. type_check_demo.dart reads DART_MONTY_WORKER when set and passes
# it as workerLocation. Other examples use default worker discovery.
#
# Usage: bash example/native/run.sh
# =============================================================================
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
EXAMPLE="$ROOT/example/native"

echo "=== dart_monty Native Example ==="

cd "$EXAMPLE"
dart pub get
echo ""
dart run bin/main.dart

echo ""
echo "--- Type-check demo ---"
cd "$ROOT/example"
dart pub get >/dev/null
dart run type_check_demo.dart
