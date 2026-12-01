/// The validated configuration of one mount.
///
/// The configuration is data: the virtual path, the access mode and the
/// budgets a mount carries. It holds no capability and no source.
library;

import 'package:dart_monty/src/protocol/mount/normalize_virtual_path.dart';
import 'package:meta/meta.dart';

/// The largest integer every compiler represents exactly.
///
/// A build that compiles to JavaScript keeps integers as doubles, and a
/// double holds every integer up to two to the fifty-third power exactly.
const int _maxExactInteger = 9007199254740992;

/// The access modes a mount accepts.
const _modes = {'read-only', 'read-write', 'overlay'};

/// The configuration of one mount.
///
/// The constructor validates the arguments in the order the pinned
/// constructor does: the budgets, then the mode, then the virtual path.
@immutable
@internal
final class MountConfiguration {
  /// Creates the configuration of one mount.
  ///
  /// A negative budget raises [RangeError], a mode outside `read-only`,
  /// `read-write` and `overlay` raises [ArgumentError], and a [virtualPath]
  /// that is not absolute raises [ArgumentError]. A budget above two to the
  /// fifty-third power raises [RangeError], because no build holds such a
  /// budget exactly.
  factory MountConfiguration({
    required String virtualPath,
    required String mode,
    required int? writeBytesLimit,
    required int memoryUsageLimit,
  }) {
    final limit = _checkedWriteBudget(writeBytesLimit);
    final memory = _checkedMemoryBudget(memoryUsageLimit);
    final selected = _checkedMode(mode);

    return MountConfiguration._(
      virtualPath: _checkedPath(virtualPath),
      mode: selected,
      writeBytesLimit: limit,
      memoryUsageLimit: memory,
    );
  }

  const MountConfiguration._({
    required String virtualPath,
    required String mode,
    required int? writeBytesLimit,
    required int memoryUsageLimit,
  }) : _virtualPath = virtualPath,
       _mode = mode,
       _writeBytesLimit = writeBytesLimit,
       _memoryUsageLimit = memoryUsageLimit;

  final String _virtualPath;
  final String _mode;
  final int? _writeBytesLimit;
  final int _memoryUsageLimit;

  /// The normalized absolute virtual path of the mount.
  String get virtualPath => _virtualPath;

  /// The access mode of the mount.
  String get mode => _mode;

  /// The cumulative bytes one feed may write, or null for no limit.
  int? get writeBytesLimit => _writeBytesLimit;

  /// The memory budget of the mount, in bytes.
  int get memoryUsageLimit => _memoryUsageLimit;

  @override
  String toString() =>
      'MountConfiguration(virtual_path: $_virtualPath, mode: $_mode)';
}

/// Checks the write budget and returns it.
///
/// A null budget is no limit, a negative budget is the signed value the
/// pinned constructor refuses, and a budget above two to the fifty-third
/// power is no build's exact integer.
int? _checkedWriteBudget(int? budget) {
  if (budget == null) {
    return null;
  }

  return _checkedBudget(budget, 'writeBytesLimit');
}

/// Checks the memory budget and returns it.
int _checkedMemoryBudget(int budget) =>
    _checkedBudget(budget, 'memoryUsageLimit');

/// Checks one budget and returns it.
int _checkedBudget(int budget, String name) {
  if (budget < 0) {
    throw RangeError("can't convert negative int to unsigned");
  }
  if (budget > _maxExactInteger) {
    throw RangeError('$name must be at most two to the fifty-third power');
  }

  return budget;
}

/// Checks the access mode and returns it.
String _checkedMode(String mode) {
  if (!_modes.contains(mode)) {
    throw ArgumentError(
      "Invalid mode '$mode', expected 'read-only', 'read-write', or 'overlay'",
    );
  }

  return mode;
}

/// Checks the virtual path and returns its normalized form.
///
/// The path must be absolute. Its `.` components and repeated separators
/// drop, its `..` components resolve against their parents, and the root
/// stays the root.
String _checkedPath(String path) {
  if (!path.startsWith('/')) {
    throw ArgumentError("virtual path must be absolute, got: '$path'");
  }

  return normalizeVirtualPath(path);
}
