/// Internal host-directory service, selected per platform.
library;

import 'package:dart_monty/src/transport/mount/native_mount_root.dart';
import 'package:dart_monty/src/transport/mount/native_mount_table.dart';

export 'native_mount_root.dart';
export 'native_mount_service_stub.dart'
    if (dart.library.ffi) 'native_mount_service_ffi.dart';
export 'native_mount_table.dart';

/// The platform's host-directory service.
abstract interface class NativeMountService {
  /// Opens and validates a directory capability for the host filesystem.
  NativeMountRoot openRoot({
    required String hostPath,
    required String virtualPath,
    required String mode,
    required int? writeBytesLimit,
    required int memoryUsageLimit,
  });

  /// Builds a per-feed table over the supplied roots.
  NativeMountTable beginFeed(List<NativeMountRoot> roots);

  /// Discovery route that supplied the native symbols.
  // tool/aot_worker/bin/aot_worker.dart reads the discovery route.
  // ignore: unnecessarily-public-code
  String get lookupRoute;
}
