/// An opened directory capability, owned by the creating isolate.
library;

import 'package:dart_monty/src/transport/mount/native_mount_service.dart';

/// An opened directory capability, owned by the creating isolate.
abstract interface class NativeMountRoot {
  /// Opens and validates the capability immediately, using upstream's rules.
  factory NativeMountRoot({
    required String hostPath,
    required String virtualPath,
    String mode = 'overlay',
    int? writeBytesLimit,
    int memoryUsageLimit = 100000000,
  }) => platformNativeMountService().openRoot(
    hostPath: hostPath,
    virtualPath: virtualPath,
    mode: mode,
    writeBytesLimit: writeBytesLimit,
    memoryUsageLimit: memoryUsageLimit,
  );

  /// Canonical path of the opened host directory, retained after close.
  String get hostPath;

  /// Normalised absolute virtual path, retained after close.
  String get virtualPath;

  /// Releases this root. Tables already built keep their own capability.
  void close();
}
