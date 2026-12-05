/// A host callback requests a worker from its own pool with no free slot.
final class ReentrantPoolExhaustedError implements Exception {
  /// Identifies exhaustion during a re-entrant checkout from a host callback.
  ReentrantPoolExhaustedError();

  @override
  String toString() => 'ReentrantPoolExhaustedError: pool capacity exhausted';
}
