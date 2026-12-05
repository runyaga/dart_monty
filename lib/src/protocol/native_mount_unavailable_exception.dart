/// A native mount service is unavailable on the current platform.
final class NativeMountUnavailableException implements Exception {
  /// Describes the unavailable platform service and its cause.
  const NativeMountUnavailableException({
    required this.platform,
    required this.service,
    required this.message,
  });

  /// The platform where the service is unavailable.
  final String platform;

  /// The unavailable service.
  final String service;

  /// The reason the service is unavailable.
  final String message;

  @override
  String toString() =>
      'NativeMountUnavailableException($platform, $service): $message';
}
