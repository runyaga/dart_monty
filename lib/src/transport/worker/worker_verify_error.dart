/// Defines worker-cache verification failures.
library;

import 'package:dart_monty/src/transport/worker/worker_verify_reason.dart';

/// A cached worker verification failure.
final class WorkerVerifyError implements Exception {
  /// Creates a verification failure.
  const WorkerVerifyError({
    required String path,
    required this.reason,
    required this.expected,
    required this.actual,
  }) : _path = path;

  /// Verification check that failed.
  // worker_cache_test.dart checks typed verification failure reasons.
  // ignore: unnecessarily-public-code
  final WorkerVerifyReason reason;

  /// Expected value for the failed check.
  final Object expected;

  /// Actual value for the failed check.
  final Object? actual;

  /// Path that failed verification.
  final String _path;

  @override
  String toString() =>
      'Worker verification failed for $_path: $reason; expected $expected, '
      'actual $actual.';
}
