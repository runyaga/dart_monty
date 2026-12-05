/// A timedelta cannot be represented exactly by this platform's [Duration].
final class DurationConversionException implements Exception {
  /// Creates an exception with [message].
  const DurationConversionException(this.message);

  /// Explains why the conversion failed.
  final String message;

  @override
  String toString() => 'DurationConversionException: $message';
}
