part of 'mount_feed_table.dart';

/// A table over the native mounts of one feed.
///
/// The adapter keeps the native table's behavior: every call goes to the
/// native table, and closing the adapter closes the table once.
final class _NativeMountFeedTable implements MountFeedTable {
  const _NativeMountFeedTable(this._table);

  final NativeMountTable _table;

  @override
  Uint8List? call(List<int> bytes) => _table.call(bytes);

  @override
  void close() => _table.close();
}
