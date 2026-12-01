part of 'source_mount_table.dart';

/// One admitted source mount: its binding and the lease the table holds.
///
/// The mount owns the lease, and the lease keeps its directory after the
/// capability that granted it closes. The mount owns the overlay of the
/// feed: the entries the feed wrote and deleted over the source.
final class _SourceMount {
  _SourceMount(this.binding, this.lease)
    : virtualPath = binding.configuration.virtualPath;

  /// The configuration and capability the mount was admitted with.
  final SourceMountBinding binding;

  /// The lease the table holds over the mount's directory.
  final DirectoryLease lease;

  /// The normalized virtual path the mount serves.
  final String virtualPath;

  /// The overlay of the feed over the source of the mount.
  final _SourceMountOverlay overlay = _SourceMountOverlay();

  /// The bytes this feed has written to the mount.
  int writeBytesUsed = 0;

  /// Releases every entry the overlay holds.
  void clearOverlay() => overlay.clear();

  /// Refuses a write of [bytes] that would pass the mount's write budget.
  ///
  /// The budget counts the bytes of one feed. A mount without a budget
  /// accepts every write.
  MountFailure? checkWriteBytes(int bytes) {
    final limit = binding.configuration.writeBytesLimit;
    if (limit == null) {
      return null;
    }
    if (writeBytesUsed + bytes > limit) {
      return _writeLimitFailure(limit);
    }

    return null;
  }

  /// Records the [bytes] written to the mount.
  void commitWriteBytes(int bytes) {
    writeBytesUsed += bytes;
  }
}

/// The combined bytes load source content only after storage admission.
final class _SourceMountAppendBytes extends ListBase<int> {
  _SourceMountAppendBytes(this.lease, this.path, this.appended)
    : existingLength = lease.lookup(path)?.byteLength ?? 0;

  final DirectoryLease lease;
  final String path;
  final List<int> appended;
  final int existingLength;
  Uint8List? _existing;

  @override
  int get length => existingLength + appended.length;

  @override
  set length(int value) => throw UnsupportedError('read-only append bytes');

  @override
  int operator [](int index) {
    if (index >= existingLength) {
      final offset = index - existingLength;

      return appended.elementAtOrNull(offset) ??
          (throw RangeError.index(offset, appended));
    }
    final bytes = _existing ??= lease.readFile(
      path,
      bytesLimit: existingLength,
    );

    return bytes.elementAtOrNull(index) ??
        (throw RangeError.index(index, bytes));
  }

  @override
  void operator []=(int index, int value) =>
      throw UnsupportedError('read-only append bytes');
}
