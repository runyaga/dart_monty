# Snapshots

A dump records interpreter state as opaque bytes. A fresh session can restore
that state in another worker or process.

| Snapshot | Meaning | Next action |
|---|---|---|
| `MontyComplete` | Execution finished | Read `output` |
| `FunctionSnapshot` | A host function or OS call needs an answer | `resume` with `ExternalReturnValue` or `ExternalException`, or `resumeAuto` |
| `NameLookupSnapshot` | Python needs a host-provided name | `resume` with a value or null, or `resumeAuto` |
| `FutureSnapshot` | Python waits for pending asynchronous calls | `resume` with results keyed by call ID, or `resumeAuto` for live host coroutines |

## Resume a snapshot once

A suspension resumes once. Each resume returns the next snapshot. A name
lookup and a function call can be separate suspensions. A general driver must
handle every snapshot kind that its program can produce.

A manual `resume` can raise `MontyRuntimeError` or `MontyTypingError`. When the
worker's error reply carries `feed_suspended = true`, the feed's host stays
alive. Otherwise the error ends the feed. The snapshot cannot be resumed
again.

## Persist and restore state

Use `loadSession` with a between-feed dump and `loadSnapshot` with a mid-feed
dump. A wrong-kind load finishes the receiving session. The receiving session
must be fresh.

Dumps omit mounts, overlay state, host-object registrations, and host
coroutines. Supply `mount`, `externalLookup`, `printCallback`, and `os` to
`loadSnapshot` as needed. Supply host modules at checkout. Supply named host
wrappers through the lookup when resumed code requests those names again.
The lookup map does not automatically rebind object identifiers already in
the dump. An unregistered object identifier decodes to a proxy, and its method
call raises Python `RuntimeError`.

A restored `FutureSnapshot` requires manual settlement through `resume`.
Use `pendingCallIds` to associate results with saved calls. The original Dart
futures are absent, so `resumeAuto` cannot recover them.

Dump bytes are trusted input. Store them unchanged and restore only from a
compatible producer. A corrupt payload raises `MontyRuntimeError` and leaves
a fresh receiving session usable. Compatibility depends on the payload as
well as the dump version. See [versioning](../reference/versioning.md).

See [suspend and restore execution](../api/suspend-and-resume.md) for Dart
session recipes and [asynchronous host calls](async-host-calls.md)
for future settlement rules.

Examples: [`04_session.dart`](https://github.com/runyaga/dart_monty/blob/v0.150.0-rc.2/example/core/04_session.dart),
[`05_suspend_and_restore.dart`](https://github.com/runyaga/dart_monty/blob/v0.150.0-rc.2/example/core/05_suspend_and_restore.dart),
and the [portable snapshots demo](https://runyaga.github.io/dart_monty/demos/index.html).
