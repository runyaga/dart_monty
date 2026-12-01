part of 'telemetry.dart';

/// Captures checkout attribution without retaining its zone or error handlers.
final class SessionTelemetryScope {
  final Object? _id = Zone.current[_sessionTelemetryKey];

  /// Applies the checkout ID in a child of the invoking zone.
  R run<R>(R Function() body) =>
      runZoned(body, zoneValues: {_sessionTelemetryKey: _id});
}
