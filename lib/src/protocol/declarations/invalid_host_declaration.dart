part of 'host_default.dart';

/// A declaration violates a construction contract.
final class InvalidHostDeclaration implements Exception {
  const InvalidHostDeclaration._(
    this.parameterPath,
    this.reason, {
    this.path = '',
  });

  /// The qualified symbol path, empty for an unbound signature.
  final String path;

  /// The invalid parameter or descriptor path.
  final String? parameterPath;

  /// The construction failure.
  final String reason;

  /// Conflicting declaration identities, when applicable.
  List<String> get identities => const [];

  /// Source locations, when applicable.
  List<String> get sourceLocations => const [];

  /// The expected compatibility fingerprint, when applicable.
  String? get expected => null;

  /// The actual compatibility fingerprint, when applicable.
  String? get actual => null;

  @override
  String toString() => 'InvalidHostDeclaration($parameterPath): $reason';
}
