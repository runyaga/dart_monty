# Configure sessions and feeds

See [pool configuration](../api/pools.md) for backend selection, checkout
and session settings.

## Capture Python output

Follows [`11_print_callback.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/11_print_callback.dart).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    final text = CollectString(maxBytes: 1024);
    await session.feedRun(
      '''
print("hello")
print("world")
''',
      printCallback: text.call,
    );
    print(text.output.trimRight());
    final streams = CollectStreams(maxBytes: 1024);
    await session.feedRun(
      '''
import sys
print("out")
print("err", file=sys.stderr)
''',
      printCallback: streams.call,
    );
    for (final (stream, fragment) in streams.snapshotOutput()) {
      print('$stream: ${fragment.trimRight()}');
    }
  }),
);
```

Output from a process-worker run. Fragment boundaries can vary:

```text
hello
world
stdout: out
stderr: err
```

`printCallback` receives ordered `(stream, text)` fragments, where `stream` is
`stdout` or `stderr`. A fragment can contain several lines, so the loops above
prefix fragments, not logical lines. Join the text and split it into lines
first when stable line-based output matters. A callback's future completes
before the next fragment is delivered, and a successful `feedRun` returns after
its output callbacks have completed. Without a callback, output goes to native
standard streams or the browser console. `printFlushInterval` on
`Monty.withSession` or `Monty.checkout` configures print flushing. The
snippets leave it null.

Process workers can stream output within a turn. Browser and FFI workers
buffer it until the turn completes. A long uninterrupted turn on those
backends cannot report live progress through this callback. Collectors cap
retained UTF-8 bytes with `maxBytes`. `CollectStreams` also charges 64 bytes
per fragment. Both caps default to `10 << 20` bytes (10 MiB). `CollectString`
concatenates the text of both streams. `CollectStreams` keeps ordered
`(stream, text)` records. A fragment that would pass the cap is refused whole,
so the retained output depends on how the output was fragmented. Overflow
raises `MontyRuntimeError` with `MemoryError`, which can arrive after the
current turn finishes, so the cap does not stop Python mid-turn. A collector
cap does not bound worker-side buffering.

## Choose automatic or manual execution

`feedRun` answers host interactions and returns the final value. `feedStart`
returns completion or a suspension for the caller to answer. See
[suspension and restoration](suspend-and-resume.md) for manual driving,
`dump`, `loadSession`, and `loadSnapshot`.

`inputs` and `externalLookup` default to empty maps. `mount` defaults to an
empty list. Omit these arguments or pass an empty collection. Explicit `null`
is not accepted.

Supply `ExternalFunction` values through each feed's `externalLookup`. See
[host functions](../concepts/host-functions.md) for callback behavior,
[host objects](../concepts/host-objects.md) for class bindings,
[host modules](host-modules.md) for checkout's `externalModules`,
[host directory mounts](filesystem-and-os.md#host-directory-mounts) for feed
capabilities, and [concurrency](#coordinate-sessions-and-feeds) for
active work and close behavior.

`ClassInstance` and `ClassType` take `ExposurePolicies`. Each field accepts an
`ExposurePolicy` built with `allPublic()`, `named(names)` or `none()`. Omitted
fields default to `none()`. See [host objects](../concepts/host-objects.md).

Import `package:dart_monty/dart_monty.dart` for the supported API.
`dart_monty_testing.dart` exports `FakeMontySession`, `FakeAnswer` and the types
in their public signatures for [host-side tests](testing.md).

See the [`MontySession` Dartdoc](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontySession-class.html)
for feed signatures.

## Pass inputs and run independent work

Use named inputs to bind Python globals. Chain results directly as
`MontyValue` objects.

## Bind inputs and chain results

Each feed below returns its final Python expression as a `MontyValue`, and
`.dartValue` unwraps it to a Dart value. See
[getting started](../getting-started/dart.md).
`sum` is a Python built-in provided by the runtime.
`Monty.withPool` and `pool.withSession` await their callbacks, and `withSession`
closes its session when the callback finishes. See the
[Execution API](../api/pools.md) for configuration and resource limits.

Follows [`01_one_shot.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/01_one_shot.dart) and
[`example.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/example.dart).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    final total = await session.feedRun(
      'sum(items)',
      inputs: {
        'items': MontyValue.fromDart([10, 20, 12]),
      },
    );
    final result = await session.feedRun('total * 2', inputs: {'total': total});
    print(result.dartValue);
    print((await session.feedRun('items[0]')).dartValue);
  }),
);
```

Output: `84`, then `10`. Inputs bind globals before execution and take
precedence over [`externalLookup`](../concepts/host-functions.md). Globals persist
between feeds in one session. Supplying `total` on the second feed leaves the
earlier `items` binding intact. `MontyValue.fromDart` converts the Dart integer
list to a Python list. The separate Python list literal in the [next example](pools.md#use-a-separate-checkout-from-a-callback)
reaches its host callback as a `MontyList`.
`.dartValue` exposes numeric results as Dart integers. See
[values](../concepts/values.md) for conversion rules.

## Coordinate sessions and feeds

A session is one Python interpreter. Globals persist from one feed to the next.

The session runs one feed at a time:

- A feed that arrives while another feed runs waits. Feeds run in arrival
  order. The next feed starts when the running feed completes without pausing
  for the host.
- A feed can pause for the host: a suspension your code must answer, or a host
  callback. Until the host answers, the session is busy. A `feedRun` call made
  in that time throws `StateError` ("feed called while a suspension is awaiting
  an answer"). So does a call that was already waiting. This error means the
  calling code has a bug. Finish the paused feed first: answer each host call,
  including any new one after a resume, until the feed completes. Then feed
  again, or send the feed to another session.
- Closing the session fails the running feed and refuses new feeds.

For parallel work, use a second session. Each session has its own interpreter.

## Sequence dependent feeds

Follows [`02_stateful.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/02_stateful.dart).
Await each feed before submitting dependent code, including feeds with host
callbacks.

`feedRun` completes with the feed's result after its host calls have been
answered. A final expression supplies the result, and an assignment alone
returns `MontyNone`. Here `.dartValue` unwraps `MontyInt(2)` to the Dart
integer `2`.

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    await session.feedRun('counter = 1');
    await session.feedRun('counter += 1');
    print((await session.feedRun('counter')).dartValue);
  }),
);
```

Output: `2`. Concurrent submission is not a dependency mechanism when a feed
can suspend.

## Answer a suspension before submitting more code

Uses the manual suspension handling from
[`04_session.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/04_session.dart)
and adds an overlapping feed to demonstrate the `StateError` guard.
`approve` has no definition, so the direct call suspends as a
`FunctionSnapshot` for the host to answer
([host calls without registration](../concepts/host-functions.md#undefined-names)).
This is a direct call to an undefined global name, rather than an ordinary
lookup of a missing value.

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    final waiting = switch (await session.feedStart('approve()')) {
      final FunctionSnapshot call => call,
      final other => throw StateError('expected FunctionSnapshot, got $other'),
    };
    try {
      await session.feedRun('42');
    } on StateError {
      print('answer the suspension first');
    }
    await waiting.resume(const ExternalReturnValue(MontyNone()));
    print((await session.feedRun('42')).dartValue);
  }),
);
```

Output: `answer the suspension first`, then `42`.
`ExternalReturnValue(MontyNone())` answers `approve()` with Python `None`.
Awaiting `resume` advances to the next suspension or completion. This feed
completes immediately after that answer. A
[returned host future](../concepts/host-functions.md#return-a-dart-future)
also holds a suspension until it settles. Another feed cannot supply its answer. Rejecting the overlapping feed leaves
the pending suspension intact. After that suspension is resumed and its feed
completes, the session accepts another feed.
See [independent execution](pools.md#use-a-separate-checkout-from-a-callback) for a host
callback that uses a separate checkout with explicit pool capacity.

## Close owned resources

[`01_one_shot.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/01_one_shot.dart)
shows scoped ownership with `withPool` and `withSession`.
[`02_stateful.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/02_stateful.dart)
shows manual ownership with `Monty.start`, `checkout`, and `close`.
`withSession` closes its session after the callback settles. See [pool closure](pools.md#close-pool-resources) for checked-out ownership.

Session close revokes further feeds and fails active work. Dart callback
futures remain application-owned and can complete later. Close cannot cancel
an external effect already started by a callback.

[Print callbacks](../api/sessions.md#capture-python-output) run inside the protocol turn. Calls back into the same
session fail immediately, except `close`, which terminates the worker. Host
function callbacks run between turns and can dump their suspended session.
See [suspension and restoration](suspend-and-resume.md).
