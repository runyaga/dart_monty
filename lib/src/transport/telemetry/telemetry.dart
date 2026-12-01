/// Host telemetry bridge with isolate-wide installation and failures.
library;

import 'dart:async';

import 'package:dart_monty/src/transport/telemetry/telemetry_metrics.dart';

part 'monty_metric.dart';
part 'monty_telemetry.dart';
part 'telemetry_bridge.dart';
part 'invocation.dart';
part 'session_telemetry_scope.dart';

final class _Telemetry {
  TelemetryBridge? _bridge;
}

/// Installs the telemetry adapter for this isolate's lifetime.
///
/// This must run before the first checkout because existing sessions never
/// report. A second call throws [StateError]. A throwing signal stops for the
/// rest of the isolate while the other signals continue, and its first failure
/// is reported through the installation zone. Browser and native sessions
/// record the same signals.
void instrumentTelemetry(MontyTelemetry telemetry) {
  if (_installation._bridge != null) {
    throw StateError('Monty telemetry is already configured');
  }
  _installation._bridge = TelemetryBridge._(telemetry, Zone.current);
  seedWorkerGauges();
}

/// Internal installation, shared by all recorders and the metric boundary.
TelemetryBridge? get telemetryBridge => _installation._bridge;

final _installation = _Telemetry();

final _sessionTelemetryKey = Object();

/// Runs [body] with the zone-scoped telemetry session [id].
///
/// Pool live and idle worker counts remain aggregate measurements.
/// Nested scopes restore the outer ID and preserve ambient span context.
/// Asynchronous continuations retain the ID.
/// This scope grants no callback authority and installs no instrumentation.
R runWithSessionTelemetry<R>(String id, R Function() body) =>
    runZoned(body, zoneValues: {_sessionTelemetryKey: id});

Map<String, Object> _sessionAttributes(Map<String, Object> attributes) {
  final id = Zone.current[_sessionTelemetryKey];

  return id is String
      ? {...attributes, 'dart_monty.session_id': id}
      : attributes;
}
