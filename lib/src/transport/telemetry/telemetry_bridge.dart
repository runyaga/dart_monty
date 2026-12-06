part of 'telemetry.dart';

enum _Signal { spans, logs, metrics }

/// Isolates failures by signal and reports independently of the adapter.
final class TelemetryBridge {
  /// Captures the diagnostic zone at installation.
  TelemetryBridge._(this._adapter, this._zone);

  final MontyTelemetry _adapter;
  final Zone _zone;
  final Set<_Signal> _disabled = {};

  /// Whether contexts and spans can still be used.
  bool get _spansEnabled => !_disabled.contains(_Signal.spans);

  /// Captures ambient context, or null after a context failure.
  Object? get currentContext =>
      _try(_Signal.spans, () => _adapter.currentContext);

  /// Adds an open span to a captured context. Disabled spans leave it alone.
  Object? contextWithSpan(Object? context, Object? span) {
    if (span == null || !_spansEnabled) return context;
    final result = _try(
      _Signal.spans,
      () => _adapter.contextWithSpan(context, span),
    );

    return _spansEnabled ? result : context;
  }

  /// Opens a span. Timestamps belong to the recording operation.
  Object? start(String name, Object? parent, Map<String, Object> attributes) {
    final time = _now();

    return _try(
      _Signal.spans,
      () => _adapter.startSpan(
        name,
        parent,
        _sessionAttributes(attributes),
        startTimeUnixNanos: time,
      ),
    );
  }

  /// Ends an open span, unless that signal failed.
  void end(Object? span, Map<String, Object> attributes) {
    if (span == null) return;
    final time = _now();
    _try(
      _Signal.spans,
      () => _adapter.endSpan(
        span,
        _sessionAttributes(attributes),
        endTimeUnixNanos: time,
      ),
    );
  }

  /// Logs keep working when the tracer fails, with an empty span context.
  void log(
    Object? span,
    String severity,
    String body,
    Map<String, Object> attributes,
  ) {
    final time = _now();
    _try(
      _Signal.logs,
      () => _adapter.emitLog(
        _spansEnabled ? span : null,
        severity,
        body,
        _sessionAttributes(attributes),
        timestampUnixNanos: time,
        severityNumber: severity == 'ERROR' ? 17 : 9,
      ),
    );
  }

  /// Raw metric boundary, isolated from span and log failures.
  void recordMetric(MontyMetric metric) {
    _try(
      _Signal.metrics,
      () => _adapter.recordMetric(_attributedMetric(metric), context: null),
    );
  }

  /// Invokes [body] exactly once, even if the adapter skips it or throws.
  R invoke<R>(Object? context, R Function() body) {
    if (!_spansEnabled) return body();
    final call = _Invocation(body);
    try {
      _adapter.runInContext(context, call.run);
    } on Object catch (error, stack) {
      if (!identical(error, call.error)) _fail(_Signal.spans, error, stack);
    }

    return call.entered ? call.result() : call.run();
  }

  T? _try<T>(_Signal signal, T? Function() body) {
    if (_disabled.contains(signal)) return null;
    try {
      return body();
    } on Object catch (error, stack) {
      _fail(signal, error, stack);

      return null;
    }
  }

  void _fail(_Signal signal, Object error, StackTrace stack) {
    if (!_disabled.add(signal)) return;
    try {
      _zone.print(
        'Monty telemetry ${signal.name} disabled '
        '(${_adapter.runtimeType}): $error\n$stack',
      );
    } on Object {
      // A diagnostic must never escape, recurse through logging or retry.
    }
  }
}

BigInt _now() =>
    BigInt.from(DateTime.now().microsecondsSinceEpoch) * BigInt.from(1000);

MontyMetric _attributedMetric(MontyMetric metric) => MontyMetric(
  name: metric.name,
  kind: metric.kind,
  unit: metric.unit,
  description: metric.description,
  value: metric.value,
  // Pool inventory spans checkouts and keeps one aggregate series.
  attributes:
      metric.name == TelemetryMetrics.live.name ||
          metric.name == TelemetryMetrics.idle.name
      ? metric.attributes
      : _sessionAttributes(metric.attributes),
);
