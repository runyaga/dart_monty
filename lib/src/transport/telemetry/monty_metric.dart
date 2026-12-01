part of 'telemetry.dart';

/// Carries one metric measurement to a host telemetry adapter.
final class MontyMetric {
  /// Creates a measurement for [MontyTelemetry.recordMetric].
  const MontyMetric({
    required this.name,
    required this.kind,
    required this.unit,
    required this.description,
    required this.value,
    required this.attributes,
  });

  /// The instrument name.
  final String name;

  /// The SDK instrument kind.
  final String kind;

  /// The UCUM unit.
  final String unit;

  /// The upstream instrument description.
  final String description;

  /// The measured value.
  final num value;

  /// The measurement attributes.
  final Map<String, Object> attributes;
}
