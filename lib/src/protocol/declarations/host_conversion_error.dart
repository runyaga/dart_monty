part of 'host_default.dart';

/// A host result violates its declared representation or constraints.
final class HostCallbackContractError implements Exception {
  const HostCallbackContractError._(this.path, this.parameterPath, this.reason);

  /// The operation or qualified symbol path.
  final String path;

  /// The failing result element path.
  final String? parameterPath;

  /// The representation or constraint failure.
  final String reason;

  /// Conflicting declaration identities.
  List<String> get identities => const [];

  /// Conflicting source locations.
  List<String> get sourceLocations => const [];

  /// The expected compatibility version, when applicable.
  String? get expected => null;

  /// The actual compatibility version, when applicable.
  String? get actual => null;

  @override
  String toString() => 'HostCallbackContractError: $reason';
}
