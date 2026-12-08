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

[`MontySession`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/monty_session.dart) defines the complete
turn and close contract. [`MontySnapshot`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/protocol/monty_snapshot.dart)
defines manual and automatic suspension handling.

## Worker protocol

The host speaks protocol 7 and requires a minimum worker protocol of 7.
Protocol 6 workers are refused. In-process bindings must report exactly 7.
ProcessChannel answers worker Ping probes with a write-only Pong frame.
The reply opens no turn and expects no response. This Ping/Pong handling applies
only to ProcessChannel.

An error or typing error with `feed_suspended = true` retains the feed's host
state, so the outstanding suspension remains resumable.

## Choose an isolation boundary

| | worker | crash isolation | hard preemption |
|---|---|---|---|
| **Native** (VM, AOT) | child process | yes | yes: the parent kills the process |
| **Web** (dart2js, dart2wasm) | Web Worker | yes | yes: `terminate()` |
| **In-process FFI** | native thread | no | no: duration checks are cooperative |

A memory fault inside a process or browser worker ends that worker. An FFI
abort can end the host application. [`MontySession`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/monty_session.dart)
defines its session outcome, and [`Monty`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/monty.dart)
defines worker replacement.

`Monty.isolation` reports `Isolation.process`, `Isolation.webWorker`,
`Isolation.none`, or `Isolation.wasm` for the selected transport. It is fixed for the pool.
The `MontySession.workerPid` getter reports a process
worker PID and returns null for web and FFI sessions. It also returns null
after the session finishes and while a protocol turn is in flight.

See [resource limits](resource-limits.md#defaults) for FFI's required duration
budget and [pool configuration](../api/pools.md) for checkout deadlines.

[`MontySession`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/monty_session.dart) defines the distinct
failure paths for worker allocation and interpreter resource limits.

## Workers isolate interpreter faults

Process and browser workers isolate interpreter crashes from the Dart host.
Dart isolates share one OS process, so a native abort can end every isolate
and the host application. A Dart isolate blocked in a native call cannot be
killed until that call returns.

## Host filesystem service

`MountDir` serves filesystem calls through upstream `monty-fs` in the Dart
host process. The interpreter runs on the selected transport. Python sees
virtual paths, while the mount service owns the host directory capabilities.
Mount calls are synchronous FFI calls and can block the calling Dart isolate.
A worker kill does not preempt a host filesystem call already in progress.

In the process worker, mount memory is separate from interpreter memory. See
[mount routing and lifetime](filesystem.md#routing-snapshots-and-cwd) for the cross-component
routing and lifetime.

The worker cdylib also contains the mount service. In the process worker,
its allocator is separate from the interpreter's process.

## Host exception text

An ordinary Dart error thrown by a host callback reaches Python as `Exception`
with the error's `toString()` as its message, matching the pydantic-monty 1.6.0
Python host. Python code can catch the exception and read this text, including
any host paths, credentials or other details in it. If `toString()` throws,
the exception has no message. `ExternalException` selects a Python exception
type and message instead. See [exception mappings](../api/errors.md#externalexception)
for protocol refusals and other special cases.

A callback callable by untrusted Python code should catch host errors and
throw an `ExternalException` with a sanitised message. The application chooses
that message. The library supplies no sanitising policy.

This boundary covers host functions, host return-value conversion, callable
resolution through `externalLookup`, host object methods and lazy attributes,
custom `OsHandler` implementations, `CallbackFile` callbacks, custom
`AbstractFile` implementations, and `ExternalModule` lookups and factories.
Plain values from `externalLookup` have a separate
[conversion failure contract](../api/errors.md#externalexception) that
propagates failures to Dart and finishes the session.

Errors that Python filesystem operations raise through `MountDir`,
`MountDir.fromSource` and the built-in `OSAccess` tree name only virtual paths.
Errors from constructing a mount reach Dart, not Python, and can name the host
path. Custom handlers and file callbacks
run application code with host privileges and follow the host exception text
rule above.
