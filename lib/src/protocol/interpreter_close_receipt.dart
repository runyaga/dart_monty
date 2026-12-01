/// Immutable interpreter close facts for X0 and X1 cleanup ownership.
final class InterpreterCloseReceipt {
  /// Retains settlement facts and the eventual release signal.
  const InterpreterCloseReceipt({
    required this.firstCause,
    required this.deadlineExpired,
    required this.releasePending,
    required this.releaseEvidenceUnavailable,
    required this.resourceRelease,
  });

  /// The first fatal interpreter or teardown failure, excluding hook failures.
  final Object? firstCause;

  /// Whether the deadline expires before confirmed release.
  final bool deadlineExpired;

  /// Whether confirmed return or retirement remains outstanding.
  final bool releasePending;

  /// Whether release observation fails to provide confirmation.
  final bool releaseEvidenceUnavailable;

  /// Settles without error only on confirmed reusable return or retirement.
  final Future<void> resourceRelease;
}
