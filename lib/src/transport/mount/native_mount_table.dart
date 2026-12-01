/// One feed's overlay and budgets, owned by the feed owner.
library;

import 'dart:typed_data';

import 'package:dart_monty/src/transport/mount/native_mount_service.dart';

/// One feed's overlay and budgets, owned by the feed owner.
abstract interface class NativeMountTable {
  /// Builds a fresh table, checking closed roots and overlap before execution.
  factory NativeMountTable(List<NativeMountRoot> roots) =>
      platformNativeMountService().beginFeed(roots);

  /// Answers an OsCall protobuf with a ResumeCall, or null if unhandled.
  Uint8List? call(List<int> bytes);

  /// Discards the table and all overlay data. Idempotent.
  void close();
}
