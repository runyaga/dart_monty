# Execution model and its fault boundary

`dart_monty` runs each session in a child process, a Web Worker, a native
thread inside the host process, or an in-process WASM instance.
`Monty.start(backend:)` selects the transport at pool startup. The default is a process worker on native
platforms and a Web Worker in browsers.

## Feeds and protocol turns have different boundaries

A **feed** is one execution of code. A **protocol turn** is one request and its
answer. A feed can span several turns because host interaction suspends it.
This distinction determines queueing, deadlines, callback timing, dumps, and
close behavior.

[`MontySession`](https://github.com/runyaga/dart_monty/blob/v0.140.0/lib/src/core/monty_session.dart) defines the complete
turn and close contract. [`MontySnapshot`](https://github.com/runyaga/dart_monty/blob/v0.140.0/lib/src/protocol/monty_snapshot.dart)
defines manual and automatic suspension handling.

## Choose an isolation boundary

| | worker | crash isolation | hard preemption |
|---|---|---|---|
| **Native** (VM, AOT) | child process | yes | yes: the parent kills the process |
| **Web** (dart2js, dart2wasm) | Web Worker | yes | yes: `terminate()` |
| **In-process FFI** | native thread | no | no: duration checks are cooperative |

A memory fault inside a process or browser worker ends that worker. An FFI
abort can end the host application. [`MontySession`](https://github.com/runyaga/dart_monty/blob/v0.140.0/lib/src/core/monty_session.dart)
defines its session outcome, and [`Monty`](https://github.com/runyaga/dart_monty/blob/v0.140.0/lib/src/core/monty.dart)
defines worker replacement.

`Monty.isolation` reports `Isolation.process`, `Isolation.webWorker`,
`Isolation.none`, or `Isolation.wasm` for the selected transport. It is fixed for the pool.
The `MontySession.workerPid` getter reports a process
worker PID and returns null for web and FFI sessions. It also returns null
after the session finishes and while a protocol turn is in flight.

An FFI checkout requires `ResourceLimits.maxFeedDuration` or
`ResourceLimits.maxTurnDuration`. Missing durations raise
`MontyBackendException`. Invalid durations raise `ArgumentError`, before
worker acquisition. `checkoutTimeout` bounds the wait for pool capacity,
independently of execution duration limits.

[`MontySession`](https://github.com/runyaga/dart_monty/blob/v0.140.0/lib/src/core/monty_session.dart) defines the distinct
failure paths for worker allocation and interpreter resource limits.

## Workers isolate interpreter faults

Process and browser workers isolate interpreter crashes from the Dart host.
Dart isolates share one OS process, so a native abort can end every isolate
and the host application. A Dart isolate blocked in a native call cannot be
killed until that call returns.

## Limits and deadlines use different failure paths

Try it live: [sandbox and worker pool](https://runyaga.github.io/dart_monty/demos/index.html).

`ResourceLimits` configures cooperative interpreter limits. A memory limit
raises `MontyRuntimeError` with Python `MemoryError` and a traceback, while
cooperative duration limits raise Python `TimeoutError`. These failures leave
the session usable. Suspension and total-sleep budgets span the checkout.
Feed duration excludes suspensions, and turn duration bounds each run or
resume. See the [settings example](../user/api-reference.md#bound-execution-and-set-os-defaults)
and the [default limits](../user/api-reference.md#default-limits).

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
[execution failures](../deep-dives/error-hierarchy.md) for diagnostic fields.

## Pools allocate and reuse workers

One pool owns the workers, grows as concurrent checkouts need capacity, and
dedicates one worker to each session. Sessions can therefore run in parallel,
while one session serializes its turns on its worker. The pool reuses or retires
a worker after session close.

[`Monty`](https://github.com/runyaga/dart_monty/blob/v0.140.0/lib/src/core/monty.dart) defines pool ownership, checkout,
cleanup, and the nested-checkout hazard. The
[`Monty.start`](https://github.com/runyaga/dart_monty/blob/v0.140.0/lib/src/core/monty.dart) defines sizing, waiting,
startup, request, and recycling limits.

A session's host module map answers Python imports and caches successful
module factories. See [host modules](host-modules.md).

## Host filesystem service

`MountDir` serves filesystem calls through upstream `monty-fs` in the Dart
host process. The interpreter runs on the selected transport. Python sees
virtual paths, while the mount service owns the host directory capabilities.
Mount calls are synchronous FFI calls and can block the calling Dart isolate.
A worker kill does not preempt a host filesystem call already in progress.

In the process worker, mount memory is separate from interpreter memory. See
[host directory mounts](host-directory-mounts.md) for the cross-component
routing and lifetime.

The worker cdylib also contains the mount service. In the process worker,
its allocator is separate from the interpreter's process.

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

## Costs

Each session holds one worker for its life, and every value crossing the worker
boundary is encoded and copied. Native consumers also need a worker executable
or the [native-worker build-hook opt-in](../native-worker.md#build-hook).
Choose pool capacity and checkout deadlines for the application's concurrency.
