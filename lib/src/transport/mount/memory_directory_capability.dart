part of 'directory_capability.dart';

/// A capability that owns one memory directory.
final class _MemoryDirectoryCapability implements DirectoryCapability {
  _MemoryDirectoryCapability(this._directory);

  _MemoryDirectory? _directory;

  @override
  DirectoryLease acquire() {
    final retained = _directory;
    if (retained == null) {
      throw StateError('the directory capability is closed');
    }

    return _MemoryDirectoryLease(retained);
  }

  @override
  void close() {
    _directory = null;
  }
}
