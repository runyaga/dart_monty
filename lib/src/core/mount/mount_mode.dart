/// The access mode for a mounted directory.
enum MountMode {
  /// Refuses writes.
  readOnly('read-only'),

  /// Writes through to the mounted directory.
  readWrite('read-write'),

  /// Stores writes in a feed-local overlay.
  overlay('overlay');

  const MountMode(this.wireValue);

  /// The mode spelling used by the worker protocol.
  final String wireValue;
}
