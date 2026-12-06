// Examples print what they show. The number in the name is the reading order.
// ignore_for_file: avoid_print, file_names
//
// 09: Session settings: resource limits and the OS policy
//
// ResourceLimits bound a session’s feed duration, interpreter allocations,
// recursion depth and suspensions. The suspension budget includes host calls,
// name lookups and future-resolution waits. Interpreter limit errors reach
// Dart as MontyRuntimeError
// and can leave the session usable. A worker memory kill raises
// MontyRuntimeError with MemoryError and ends the session. A duration backstop
// raises MontyCrashedError and ends the session.
//
// OsPolicy sets what the sandbox sees of the outside world: the clock and
// time zone, what time.sleep does, and how `random` is seeded. A fixed
// policy makes a run reproducible.
//
// Covers: ResourceLimits (maxFeedDuration, maxMemory, maxRecursionDepth,
//         maxSuspensions), OsPolicy (datetime, timezone, sleep,
//         randomStart), withSession(limits:, osPolicy:), MontyRuntimeError.
//
// Docs: https://runyaga.github.io/dart_monty/concepts/resource-limits.html#bound-execution-and-set-os-defaults
// Docs: https://runyaga.github.io/dart_monty/api/errors.html#distinguish-limits-from-worker-death
// Setup: https://runyaga.github.io/dart_monty/getting-started/dart.html
// Limits that are not set take the defaults in the Default limits table:
// https://runyaga.github.io/dart_monty/concepts/resource-limits.html#defaults
// Run: dart run example/core/09_session_settings.dart

import 'package:dart_monty/dart_monty.dart';

Future<void> main() async {
  await Monty.withPool((pool) async {
    await pool.withSession(
      (session) async {
        print('\n── maxFeedDuration ──');
        // The interpreter stops at about 200 ms. The default 1 s grace gives
        // this feed a 1.2 s backstop, which would kill an unresponsive worker.
        await _expectLimit(
          session,
          '''
while True:
    pass
''',
          'TimeoutError',
        );

        print('\n── maxMemory ──');
        await _expectLimit(
          session,
          // Keep chunks local: unwinding frees it. A global list can retain
          // the allocation past maxMemory and make later feeds fail too.
          '''
def grow():
    chunks = []
    while True:
        chunks.append("x" * 100000)
grow()
''',
          'MemoryError',
        );

        print('\n── maxRecursionDepth ──');
        await _expectLimit(
          session,
          '''
def down(n):
    return down(n + 1)
down(0)
''',
          'RecursionError',
        );

        // Within the limits the session works as usual.
        final total = await session.feedRun('sum(range(1000))');
        print('\nafter the limits: $total');
        // Prints: after the limits: MontyInt(499500)
        if (total != const MontyInt(499500)) {
          throw StateError('unexpected result: session survives');
        }
      },
      limits: const ResourceLimits(
        maxFeedDuration: Duration(milliseconds: 200),
        maxMemory: 4 << 20,
        maxRecursionDepth: 50,
      ),
    );

    // Direct ping() calls consume one suspension each. Reading the name first
    // adds a lookup suspension. The budget spans this whole session checkout.
    await pool.withSession((session) async {
      print('\n── maxSuspensions ──');
      final lookup = {
        'ping': ExternalFunction('ping', (_, _) => const MontyNone()),
      };
      await session.feedRun(
        '''
for i in range(3):
    ping()
''',
        externalLookup: lookup,
      );
      // The third call here is the sixth overall and aborts before ping runs.
      await _expectLimit(
        session,
        '''
for i in range(3):
    ping()
''',
        'RuntimeError',
        externalLookup: lookup,
      );
      final ok = await session.feedRun('1 + 2');
      print('after maxSuspensions (no suspensions): $ok');
      if (ok != const MontyInt(3)) {
        throw StateError('unexpected result: survives maxSuspensions');
      }
    }, limits: const ResourceLimits(maxSuspensions: 5));

    // ── OsPolicy ─────────────────────────────────────────────────────────────
    print('\n── OsPolicy ──');
    // These modules are built into the worker. With this policy, sleep does
    // not wait, the fixed clock reports 0.0 elapsed seconds, and each fresh
    // session starts from the same random seed. These calls do not suspend.
    final policy = OsPolicy(
      datetime: DateTimePolicy.fixed(DateTime.utc(2030, 1, 2, 3, 4, 5)),
      timezone: const TimeZonePolicy.utc(),
      sleep: .zero,
      randomStart: RandomStartPolicy.seeded(
        RandomSeed.integer(BigInt.from(42)),
      ),
    );
    const code = '''
import datetime, random, time
start = time.time()
time.sleep(30)
(str(datetime.datetime.now()), time.time() - start, random.random())
''';
    final first = await pool.withSession(
      (session) => session.feedRun(code),
      osPolicy: policy,
    );
    final second = await pool.withSession(
      (session) => session.feedRun(code),
      osPolicy: policy,
    );
    print('now, slept, random: ${first.dartValue}');
    // Prints:
    // now, slept, random: [2030-01-02 03:04:05, 0.0, 0.6394267984578837]
    final fixedNow = switch (first) {
      MontyTuple(items: [MontyString(:final value), _, _]) => value,
      _ => throw StateError(
        'expected a 3-tuple starting with a string: $first',
      ),
    };
    if (fixedNow != '2030-01-02 03:04:05') {
      throw StateError('unexpected result: fixed now');
    }
    if (first != second) {
      throw StateError('unexpected result: two runs under one policy agree');
    }
  });
}

Future<void> _expectLimit(
  MontySession session,
  String code,
  String excType, {
  Map<String, MontyValue> externalLookup = const {},
}) async {
  try {
    await session.feedRun(code, externalLookup: externalLookup);
  } on MontyRuntimeError catch (e) {
    print('raised: $e');
    if (e.exception.excType != excType) {
      throw StateError('unexpected result: expected $excType, got $e');
    }

    return;
  }
  throw StateError('no $excType from: $code');
}
