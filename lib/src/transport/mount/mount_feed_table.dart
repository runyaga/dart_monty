/// One admitted feed's mount table.
///
/// The table owns the feed's mount state: its overlay, its budgets and the
/// capabilities it holds. One table belongs to one feed.
///
/// Internal to the package; nothing here is exported.
library;

import 'dart:typed_data';

import 'package:dart_monty/src/transport/mount/native_mount_service.dart';
import 'package:meta/meta.dart';

part 'native_mount_feed_table.dart';

/// One admitted feed's mount table.
@internal
abstract interface class MountFeedTable {
  /// Builds the table over the native mounts of one feed.
  ///
  /// The native table keeps its own behavior: the closed roots and the
  /// overlapping paths are checked before the feed runs.
  factory MountFeedTable.native(List<NativeMountRoot> roots) =>
      _NativeMountFeedTable(NativeMountTable(roots));

  /// Answers an OsCall protobuf with a ResumeCall, or null if unhandled.
  Uint8List? call(List<int> bytes);

  /// Discards the table's per-feed state. Idempotent.
  void close();
}
