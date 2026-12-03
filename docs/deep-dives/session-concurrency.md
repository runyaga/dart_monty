# Coordinate sessions and feeds

One `MontySession` owns one interpreter and preserves globals across feeds.
Calls queue in arrival order while a
[protocol turn](../reference/execution-model.md) (one worker request-response
exchange) is active. A suspended
feed owns no turn: queued feeds wake and fail with `StateError`, and new feeds
fail immediately until the suspension receives an answer.

| Event | Outcome |
|---|---|
| Feed B arrives during feed A's uninterrupted turn | B waits, then runs after A completes |
| Feed A returns an unanswered suspension | Queued B fails with `StateError` |
| Feed B arrives while A awaits a host callback | B fails with `StateError` |
| Another session receives a feed | Its independent interpreter can run concurrently |
| Session close occurs during active work | Further feeds are refused and active work fails |

## Sequence dependent feeds

Follows [`02_stateful.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/02_stateful.dart).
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
[`04_session.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/04_session.dart)
and adds an overlapping feed to demonstrate the `StateError` guard.
`approve` has no definition, so the direct call suspends as a
`FunctionSnapshot` for the host to answer
([host calls without registration](../user/suspend-and-restore.md#host-calls-without-registration)).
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
[returned host future](../tutorials/host-functions-intro.md#return-a-dart-future)
also holds a suspension until it settles. Another feed cannot supply its answer. Rejecting the overlapping feed leaves
the pending suspension intact. After that suspension is resumed and its feed
completes, the session accepts another feed.
See [independent execution](../tutorials/inputs-and-sub-scripts.md) for a host
callback that uses a separate checkout with explicit pool capacity.

## Close owned resources

[`01_one_shot.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/01_one_shot.dart)
shows scoped ownership with `withPool` and `withSession`.
[`02_stateful.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/02_stateful.dart)
shows manual ownership with `Monty.start`, `checkout`, and `close`.
`withSession` closes its session after the callback settles. `withPool`
closes its pool. Pool close refuses new checkouts and closes idle workers.
Checked-out sessions remain the caller's responsibility.

Session close revokes further feeds and fails active work. Dart callback
futures remain application-owned and can complete later. Close cannot cancel
an external effect already started by a callback.

[Print callbacks](../user/api-reference.md#capture-python-output) run inside the protocol turn. Calls back into the same
session fail immediately, except `close`, which terminates the worker. Host
function callbacks run between turns and can dump their suspended session.
See [suspension and restoration](../user/suspend-and-restore.md).
