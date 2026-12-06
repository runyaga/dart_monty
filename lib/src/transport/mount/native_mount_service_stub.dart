/// The browser's mount service, which refuses every operation.
library;

import 'package:dart_monty/src/protocol/native_mount_unavailable_exception.dart';
import 'package:dart_monty/src/transport/mount/native_mount_service.dart';

/// The browser's mount service, which refuses every operation.
NativeMountService platformNativeMountService() =>
    const _NativeMountServiceStub();

/// The browser's mount service, which refuses every operation.
// Divergence: C-1: A native host directory stays unavailable in the browser, where a source mount serves the sandbox instead (upstream crates/monty-fs/src/mount_table.rs:279 at 1.5.0)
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
  }) => throw _browserMountUnavailable();

  @override
  NativeMountTable beginFeed(List<NativeMountRoot> roots) =>
      throw _browserMountUnavailable();

  @override
  String get lookupRoute => throw _browserMountUnavailable();
}

NativeMountUnavailableException _browserMountUnavailable() =>
    const NativeMountUnavailableException(
      platform: 'web',
      service: 'native mount',
      message: 'MountDir needs a host directory; the browser has none',
    );
