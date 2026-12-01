/// A host callback requests a worker from its own pool with no free slot.
final class ReentrantPoolExhaustedError extends StateError {
  /// Identifies exhaustion during a re-entrant checkout from a host callback.
  ReentrantPoolExhaustedError()
    : super('re-entrant checkout exhausted the monty pool');
}
