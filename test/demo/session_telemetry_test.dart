@Tags(['demo', 'browser'])
library;

import 'package:dart_monty/dart_monty.dart';
import 'package:test/test.dart';

const _web = bool.fromEnvironment('dart.library.js_interop');

void main() {
  final telemetry = _LogTelemetry();
  setUpAll(() => instrumentTelemetry(telemetry));
  for (final backend in [
    if (_web) MontyBackend.browser,
    if (!_web) ...[
      MontyBackend.process,
      MontyBackend.ffi,
      MontyBackend.ffiWasm,
    ],
  ]) {
    test('${backend.name}: attribute session logs to a request', () async {
      telemetry.logs.clear();
      final pool = await Monty.start(
        checkoutTimeout: const Duration(seconds: 5),
        maxProcesses: 1,
        backend: backend,
      );
      addTearDown(pool.close);
      final session = await runWithSessionTelemetry('request-42', () async {
        await Future<void>.delayed(Duration.zero);
        return pool.checkout(
          limits: const ResourceLimits(maxTurnDuration: Duration(seconds: 2)),
        );
      });
      addTearDown(session.close);
      expect(
        await runWithSessionTelemetry(
          'another-request',
          () => session.feedRun('print("hello")\n6 * 7'),
        ),
        const MontyInt(42),
      );
      await session.close();
      expect(
        telemetry.logs
            .where((attributes) => attributes['text'] == 'hello\n')
            .single['dart_monty.session_id'],
        'request-42',
      );
      final secondSession = await runWithSessionTelemetry('request-43', () {
        return pool.checkout(
          limits: const ResourceLimits(maxTurnDuration: Duration(seconds: 2)),
        );
      });
      addTearDown(secondSession.close);
      await secondSession.feedRun('print("second session")');
      await secondSession.close();
      expect(
        telemetry.logs
            .where((attributes) => attributes['text'] == 'second session\n')
            .single['dart_monty.session_id'],
        'request-43',
      );
      await pool.withSession(
        (session) => session.feedRun('print("unscoped")'),
        limits: const ResourceLimits(maxTurnDuration: Duration(seconds: 2)),
      );
      expect(
        telemetry.logs
            .where((attributes) => attributes['text'] == 'unscoped\n')
            .single,
        isNot(contains('dart_monty.session_id')),
      );
    }, tags: backend == MontyBackend.ffiWasm ? ['wasm-host'] : null);
  }
}

/// Collects log attributes without exporting spans or metrics.
final class _LogTelemetry implements MontyTelemetry {
  final logs = <Map<String, Object>>[];

  @override
  Object? get currentContext => null;

  @override
  Object? contextWithSpan(Object? context, Object span) => context;

  @override
  Object startSpan(
    String name,
    Object? context,
    Map<String, Object> attributes, {
    required BigInt startTimeUnixNanos,
  }) => const Object();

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
  }) => logs.add(Map.of(attributes));

  @override
  void recordMetric(MontyMetric metric, {required Object? context}) {}

  @override
  R runInContext<R>(Object? context, R Function() body) => body();
}
