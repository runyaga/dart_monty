/// Cached production discovery of the native mount symbols.
library;

import 'dart:ffi';
import 'dart:isolate';

import 'package:dart_monty/src/transport/mount/native_mount_bindings.dart';

/// The creating isolate's shared lookup.
final nativeMountLookup = _NativeMountLookup();

/// Resolves the asset first, then the library beside the package worker.
final class _NativeMountLookup {
  NativeMountBindings? _bindings;

  /// Resolved symbols, cached after a successful lookup.
  NativeMountBindings get bindings => _bindings ??= NativeMountBindings.resolve(
    asset: NativeMountBindings.load,
    resolvePackage: Isolate.resolvePackageUriSync,
    openLibrary: DynamicLibrary.open,
  );
}
