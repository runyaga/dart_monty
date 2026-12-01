/// Environment lookup that includes the C environment.
///
/// Internal to the package; nothing here is exported.
library;

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

typedef _Getenv = Pointer<Utf8> Function(Pointer<Utf8>);

/// The value of [name] from Platform.environment, else from C `getenv`.
///
/// Platform.environment is a snapshot that misses iOS launch variables.
String? environmentValue(String name) =>
    Platform.environment[name] ?? (Platform.isWindows ? null : _getenv(name));

String? _getenv(String name) {
  final getenv = DynamicLibrary.process().lookupFunction<_Getenv, _Getenv>(
    'getenv',
  );
  final key = name.toNativeUtf8();
  try {
    final value = getenv(key);

    return value == nullptr ? null : value.toDartString();
  } finally {
    malloc.free(key);
  }
}
