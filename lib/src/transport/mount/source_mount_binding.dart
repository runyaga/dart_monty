/// One source mount's configuration and capability.
///
/// The binding pairs what a mount was configured with and the capability it
/// reads. The table acquires the capability's lease when it admits the
/// binding.
///
/// Internal to the package; nothing here is exported.
library;

import 'package:dart_monty/src/protocol/mount/mount_configuration.dart';
import 'package:dart_monty/src/transport/mount/directory_capability.dart';
import 'package:meta/meta.dart';

/// One source mount's validated configuration and its capability.
@internal
final class SourceMountBinding {
  /// Creates the binding of one configured mount.
  const SourceMountBinding({
    required this.configuration,
    required this.capability,
    required this.closed,
  });

  /// The configuration the mount was created with.
  final MountConfiguration configuration;

  /// The capability the mount reads.
  final DirectoryCapability capability;

  /// Whether the mount was closed before the feed admitted it.
  ///
  /// A closed mount serves no feed. The table refuses it while it admits
  /// the list, before it acquires any lease.
  final bool closed;
}
