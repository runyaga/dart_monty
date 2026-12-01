/// The browser's mount service, which refuses every operation.
library;

import 'package:dart_monty/src/transport/mount/native_mount_service.dart';

/// The browser's mount service, which refuses every operation.
NativeMountService platformNativeMountService() =>
    const _NativeMountServiceStub();

/// The browser's mount service, which refuses every operation.
final class _NativeMountServiceStub implements NativeMountService {
  /// Creates the service without touching the host.
  const _NativeMountServiceStub();

  @override
  NativeMountRoot openRoot({
    required String hostPath,
    required String virtualPath,
    required String mode,
    required int? writeBytesLimit,
    required int memoryUsageLimit,
  }) => _unsupported();

  @override
  NativeMountTable beginFeed(List<NativeMountRoot> roots) => _unsupported();

  @override
  String get lookupRoute => _unsupported();

  // Refuses before inspecting any host input.
  // Divergence: C-1: A native host directory stays unavailable in the browser, where a source mount serves the sandbox instead (upstream crates/monty-fs/src/mount_table.rs:268 at 1.3.0)
  Never _unsupported() => throw UnsupportedError(
    'MountDir needs a host directory; the browser has none',
  );
}
