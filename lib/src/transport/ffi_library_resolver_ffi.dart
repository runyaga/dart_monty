import 'dart:ffi';
import 'dart:io';

import 'package:dart_monty/src/transport/worker/worker_locator.dart';

/// Resolves the native library used by the in-process worker.
T resolveFfiLibrary<T>({
  required T Function() loadBundled,
  required Uri? Function(Uri) resolvePackage,
  required bool Function(String) fileExists,
  required T Function(String path) loadPackage,
}) {
  try {
    return loadBundled();
    // The native asset loader reports an absent asset with ArgumentError.
    // ignore: avoid_catching_errors
  } on ArgumentError {
    // Try the package-relative development worker.
  }

  Uri? worker;
  try {
    worker = resolvePackage(
      Uri.parse('package:dart_monty/${workerPackagePath(Abi.current())}'),
    );
    // AOT runtimes cannot resolve package URIs.
    // ignore: avoid_catching_errors
  } on UnsupportedError {
    // Continue to the actionable provisioning error.
  }

  if (worker != null) {
    String? path;
    try {
      path = worker.resolve(_libraryName).toFilePath();
      // Package resolvers can return non-file URIs.
      // ignore: avoid_catching_errors
    } on UnsupportedError {
      // Continue to the actionable provisioning error.
    }
    if (path != null && fileExists(path)) {
      try {
        return loadPackage(path);
      } on Object catch (error, stackTrace) {
        Error.throwWithStackTrace(_loadFailure(path, error), stackTrace);
      }
    }
  }

  throw UnsupportedError(
    'The Monty FFI worker library is unavailable. Set '
    'hooks.user_defines.dart_monty.build_worker: true in the root '
    'pubspec.yaml '
    'or pass workerLocation with the shared library path.',
  );
}

String get _libraryName => switch (Platform.operatingSystem) {
  'windows' => 'dart_monty_worker.dll',
  'macos' => 'libdart_monty_worker.dylib',
  _ => 'libdart_monty_worker.so',
};

/// The guidance for an existing package library that fails to load.
UnsupportedError _loadFailure(String path, Object error) => UnsupportedError(
  'Failed to load the Monty FFI worker library at $path: $error. Set '
  'hooks.user_defines.dart_monty.build_worker: true in the root '
  'pubspec.yaml or pass workerLocation with a compatible shared '
  'library path.',
);
