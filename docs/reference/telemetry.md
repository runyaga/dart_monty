# Connect telemetry

`instrumentTelemetry` installs one application-owned `MontyTelemetry` adapter
for the isolate. Install it before the first checkout. A second installation
throws `StateError`. Sessions checked out before installation remain uninstrumented.

## Install an adapter and attribute a session

This uses the feed from [01_one_shot.dart](https://github.com/runyaga/dart_monty/blob/v0.130.0-rc.1/example/core/01_one_shot.dart).
The adapter collects metrics and carries context through Dart zones. It ignores
spans and logs. Replace those methods with calls to an application telemetry SDK.

```dart
import 'dart:async';

import 'package:dart_monty/dart_monty.dart';

class MetricCollector implements MontyTelemetry {
  final metrics = <MontyMetric>[];
  final _contextKey = Object();

  @override
  Object? get currentContext => Zone.current[_contextKey];

  @override
  Object? contextWithSpan(Object? context, Object span) => context;

  @override
  Object startSpan(
    String name,
    Object? context,
    Map<String, Object> attributes, {
    required BigInt startTimeUnixNanos,
  }) => Object();

  @override
  void endSpan(
    Object span,
    Map<String, Object> attributes, {
    required BigInt endTimeUnixNanos,
  }) {}

  @override
  void emitLog(
    Object? span,
    String severity,
    String body,
    Map<String, Object> attributes, {
    required BigInt timestampUnixNanos,
    required int severityNumber,
  }) {}

  @override
  void recordMetric(MontyMetric metric, {required Object? context}) {
    metrics.add(metric);
  }

  @override
  R runInContext<R>(Object? context, R Function() body) =>
      runZoned(body, zoneValues: {_contextKey: context});
}

Future<void> main() async {
  final adapter = MetricCollector();
  instrumentTelemetry(adapter);
  await runWithSessionTelemetry('request-42', () => Monty.withPool(
    (pool) => pool.withSession((session) async {
      final result = await session.feedRun('6 * 7');
      print(result.dartValue);
    }),
  ));
  print(adapter.metrics.any(
    (metric) => metric.attributes['dart_monty.session_id'] == 'request-42',
  ));
}
```

Output:

```text
42
true
```

`runWithSessionTelemetry` supplies the `dart_monty.session_id` attribute and
preserves it through asynchronous continuations. Checkout captures that ID
for session work. Nested scopes restore the outer ID. Pool live and idle
counts remain aggregate measurements. This scope installs no adapter and
grants no callback authority.

## Forward context and signals

The adapter owns context and span tokens. Core carries them across checkout,
feeds, host callbacks and snapshots. A span-enabled adapter returns an SDK
context from `contextWithSpan` and makes it current in `runInContext`.

Metric delivery supplies an explicitly empty context. An SDK adapter must map
`null` to its SDK's empty context instead of inheriting an ambient span.
`MontyMetric` contains the instrument name, kind, unit, description, value and
attributes.

Delivery is synchronous. Core has nothing to flush. The application owns
exporters, credentials, fan-out, shutdown and forwarding between isolates.

## Signal failures

A throwing signal stops for the isolate's lifetime. Core reports its first
failure through the installation zone, while other signals continue. Install
the adapter in the application's error-handling zone if those failures need
reporting. A context adapter must invoke the supplied body once. Core ensures
one invocation even if the adapter omits it or throws.
