@Tags(['acceptance'])
library;

import 'dart:async';

import 'package:dart_monty/dart_monty.dart';
import 'package:test/test.dart';

import '../legacy/core/unit/telemetry/recording_adapter.dart';

const _web = bool.fromEnvironment('dart.library.js_interop');
const _id = 'dart_monty.session_id';
const _limits = ResourceLimits(maxTurnDuration: Duration(seconds: 2));

void main() {
  final adapter = RecordingAdapter();
  setUpAll(() => instrumentTelemetry(adapter));
  for (final backend in [
    if (_web) MontyBackend.browser,
    if (!_web) ...[
      MontyBackend.process,
      MontyBackend.ffi,
      MontyBackend.ffiWasm,
    ],
  ]) {
    test('$backend print callbacks retain checkout attribution', () async {
      final pool = await Monty.start(
        minProcesses: 0,
        maxProcesses: 2,
        backend: backend,
      );
      addTearDown(pool.release);
      final session = await runWithSessionTelemetry(
        'checkout',
        () => pool.checkout(limits: _limits),
      );
      addTearDown(session.close);
      for (final ambient in [null, 'sibling']) {
        adapter.clear();
        Future<MontyValue> feed() => session.feedRun(
          'print(1)\n42',
          printCallback: (_, _) async {
            await Future<void>.delayed(Duration.zero);
            await pool.withSession(
              (nested) => nested.feedRun('0'),
              limits: _limits,
            );
          },
        );
        final result = ambient == null
            ? feed()
            : runWithSessionTelemetry(ambient, feed);
        expect(await result, const MontyInt(42));
        expect(
          measurements(
            adapter,
            'pool.checkout.wait',
          ).map((m) => m.attributes[_id]),
          ['checkout'],
        );
      }
    }, tags: backend == MontyBackend.ffiWasm ? ['wasm-host'] : null);

    test(
      '$backend drains one checkout and preserves sibling telemetry',
      () async {
        adapter.clear();
        final pool = await Monty.start(
          minProcesses: 0,
          maxProcesses: 2,
          backend: backend,
        );
        addTearDown(pool.release);
        final a = await runZoned(
          () => runWithSessionTelemetry('a', () async {
            await Future<void>.delayed(Duration.zero);
            return pool.checkout(limits: _limits);
          }),
          zoneValues: {#telemetryContext: 'caller'},
        );
        final b = await runWithSessionTelemetry(
          'b',
          () => pool.checkout(limits: _limits),
        );
        addTearDown(b.close);
        addTearDown(a.close);
        final entered = Completer<void>();
        final late = Completer<MontyValue>();
        final callbackDone = Completer<void>();
        final feeding = expectLater(
          a.feedRun(
            'f()',
            externalLookup: {
              'f': MontyHostFunction('f', (_, _) async {
                entered.complete();
                final result = await late.future;
                await pool.withSession(
                  (s) => s.feedRun('print(77)'),
                  limits: _limits,
                );
                callbackDone.complete();
                return result;
              }),
            },
          ),
          throwsStateError,
        );
        await entered.future;
        await b.feedStart(
          'f()',
          externalLookup: {
            'f': MontyHostFunction('f', (_, _) => const MontyNone()),
          },
        );
        final aSpans = adapter.spans
            .where((s) => s.attributes[_id] == 'a')
            .toList();
        final bSpans = adapter.spans
            .where((s) => s.attributes[_id] == 'b')
            .toList();
        expect(aSpans.first.parent, 'caller');
        expect(bSpans.any((s) => s.end == null), isTrue);
        await a.closeBounded(const Duration(seconds: 2));
        await a.safeCleanup;
        await feeding;
        expect(aSpans.every((s) => s.end != null), isTrue);
        expect(bSpans.any((s) => s.end == null), isTrue);
        await b.close();
        expect(bSpans.every((s) => s.end != null), isTrue);
        await runWithSessionTelemetry('reuse', () async {
          await runWithSessionTelemetry('nested', () async {
            await Future<void>.delayed(Duration.zero);
          });
          await pool.withSession(
            (s) => s.feedRun('print(42)'),
            limits: _limits,
          );
        });
        late.complete(const MontyInt(99));
        await callbackDone.future;
        expect(
          adapter.logs
              .where((l) => l.attributes['text'] == '42\n')
              .single
              .attributes[_id],
          'reuse',
        );
        expect(
          adapter.logs
              .where((l) => l.attributes['text'] == '77\n')
              .single
              .attributes[_id],
          'a',
        );
        for (final id in ['a', 'b', 'reuse']) {
          expect(
            adapter.measurements.any(
              (m) =>
                  m.name == 'monty.pool.checkout.wait' &&
                  m.attributes[_id] == id,
            ),
            isTrue,
          );
        }
        expect(
          aSpans.every(
            (s) => adapter.endedSpans.where((e) => identical(e, s)).length == 1,
          ),
          isTrue,
        );
        await pool.withSession((s) => s.feedRun('print(88)'), limits: _limits);
        expect(
          adapter.logs
              .where((l) => l.attributes['text'] == '88\n')
              .single
              .attributes,
          isNot(contains(_id)),
        );
      },
      tags: backend == MontyBackend.ffiWasm ? ['wasm-host'] : null,
    );
  }
}
