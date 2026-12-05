# Resource limits

`ResourceLimits` bounds interpreter work for a checkout. `OsPolicy` sets its
clock, sleep and random defaults. `SleepMode` selects sleep handling, and
`ProcessTimeMode` selects `time.process_time()`.

## Bound execution and set OS defaults

Follows [`09_session_settings.dart`](https://github.com/runyaga/dart_monty/blob/v0.150.0-rc.2/example/core/09_session_settings.dart).

Try it live: [sandbox and worker pool](https://runyaga.github.io/dart_monty/demos/index.html).

`feedRun` returns the value of the last expression as a `MontyValue`, or
`MontyNone()` when the code ends in a statement. `dartValue` projects that
value into Dart. The tuple on the last line of this snippet arrives as a
`MontyTuple`, and its `dartValue` is a Dart `List`. See [values](values.md).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession(
    (session) async {
      final result = await session.feedRun('''
import datetime, time
start = time.time()
time.sleep(30)
(str(datetime.datetime.now()), time.time() - start, sum(range(10)))
''');
      print(result.dartValue);
    },
    limits: const ResourceLimits(
      maxFeedDuration: Duration(seconds: 1),
      maxMemory: 4 << 20,
      maxRecursionDepth: 50,
      maxSuspensions: 20,
    ),
    osPolicy: OsPolicy(
      datetime: DateTimePolicy.fixed(DateTime.utc(2030, 1, 2, 3, 4, 5)),
      timezone: TimeZonePolicy.utc(),
      sleep: .zero,
      randomStart: RandomStartPolicy.seeded(RandomSeed.integer(BigInt.from(42))),
    ),
  ),
  maxProcesses: 2,
  checkoutTimeout: const Duration(seconds: 5),
);
```

Output: `[2030-01-02 03:04:05, 0.0, 45]`.

`maxMemory` is in bytes, so `4 << 20` is 4 MiB. Limits left out of the
snippet, such as `maxTurnDuration` and `maxTotalSleep`, are unlimited. See
[Default limits](#defaults). `maxFeedDuration` excludes
[suspension](../api/suspend-and-resume.md) time, when execution pauses for a host
interaction. `maxTurnDuration` bounds a feed
or resume turn. `maxSuspensions` and `maxTotalSleep` apply across the entire
checkout. Host calls, name lookups, and future-resolution waits consume the
suspension budget. `gcInterval` sets the allocation interval between garbage
collections.

The OS policy fixes the clock and timezone, selects sleep behavior, and seeds
random generation. In the snippet, `DateTimePolicy.fixed` fixes both
`datetime.datetime.now()` and `time.time()`. With `sleep: .zero`,
`time.sleep(30)` does not wait and the fixed clock does not advance, so the
elapsed time is `0.0`. The snippet configures the random seed but never draws
a random number. The policy grants no filesystem access. Supply files through
[OS handlers or mounts](../api/filesystem-and-os.md). `sleepSystemMax` caps one
system sleep: null keeps the 10-second default, and `uncappedSleep` removes
the cap.

Interpreter limit errors raise `MontyRuntimeError` and leave the session
usable. Allocator termination and duration backstops finish the session.
See [failure handling](../api/errors.md) before retrying work.

## Defaults

A field left null takes the value in the second column.

| Field | Default |
|---|---|
| `ResourceLimits.maxFeedDuration` | Unlimited |
| `ResourceLimits.maxTurnDuration` | Unlimited |
| `ResourceLimits.maxMemory` | Unlimited |
| `ResourceLimits.maxTotalSleep` | Unlimited |
| `ResourceLimits.gcInterval` | `100000` allocations |
| `ResourceLimits.maxRecursionDepth` | `1000`, never unlimited |
| `ResourceLimits.maxSuspensions` | `1000`, never unlimited |
| `OsPolicy.sleep` | `SleepMode.system` |
| `OsPolicy.sleepSystemMax` | 10 seconds, removed by `uncappedSleep` |
| `OsPolicy.processTime` | `ProcessTimeMode.zero` |

FFI checkout requires an explicit `maxFeedDuration` or `maxTurnDuration`.
Missing durations raise `ArgumentError`. Invalid durations raise
`ArgumentError`, before worker acquisition. `checkoutTimeout` bounds the wait
for pool capacity, independently of execution duration limits.

## Limits and deadlines use different failure paths

Try it live: [sandbox and worker pool](https://runyaga.github.io/dart_monty/demos/index.html).

`ResourceLimits` configures cooperative interpreter limits. A memory limit
raises `MontyRuntimeError` with Python `MemoryError` and a traceback, while
cooperative duration limits raise Python `TimeoutError`. Session configuration
selects wall-clock time for these duration budgets. These failures leave
the session usable. Suspension and total-sleep budgets span the checkout.
Feed duration excludes suspensions, and turn duration bounds each run or
resume. See the [settings example](resource-limits.md#bound-execution-and-set-os-defaults)
and the [default limits](resource-limits.md#defaults).

Process and web transports also enforce an allocator boundary. Allocator
termination raises `MontyRuntimeError` with `MemoryError`, no traceback, and
a worker-termination message. It finishes the session. FFI has cooperative
memory checks only.

The parent bounds protocol requests with `Monty.start(requestTimeout:)`
and adds `feedDurationLimitGrace` and `turnDurationLimitGrace` to duration
backstops. A backstop or request timeout raises `MontyCrashedError` with
`timedOut: true` and finishes the session. Acquire a fresh session after
worker termination. The pool does not replay the failed feed.

Host callbacks run between worker turns. A backstop can kill a process or
browser worker, but cannot preempt host code or a running FFI turn. See
[execution failures](../api/errors.md) for diagnostic fields.


## In-process memory limits

The in-process transport runs the interpreter in the host application's
process. It never arms the allocator's hard limit. `ResourceLimits.maxMemory`
applies only through the interpreter's soft check, which reports a
`MemoryError` to the running turn. Rust memory accounting is shared across
sessions in the host process.
That check counts every allocation made through the Rust allocator in the
process, including mount allocations. Dart heap allocations are excluded.
The shared count can exceed an individual session's usage. A session can
still exhaust system memory before the
check reports, and a failed system allocation ends the process. Use the
process or web transport when you need a hard memory bound.

