# Coordinate sessions and feeds

One `MontySession` owns one interpreter and preserves globals across feeds.
Calls queue in arrival order while a protocol turn is active. A suspended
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

Follows [`02_stateful.dart`](https://github.com/runyaga/dart_monty/blob/v0.130.0-rc.2/example/core/02_stateful.dart).
Await each feed before submitting dependent code, including feeds with host
callbacks.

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

Follows [`04_session.dart`](https://github.com/runyaga/dart_monty/blob/v0.130.0-rc.2/example/core/04_session.dart).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    final waiting = await session.feedStart('approve()') as FunctionSnapshot;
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

Output: `answer the suspension first`, then `42`. A returned host future also
holds a suspension until it settles. Another feed cannot supply its answer.
See [independent execution](../tutorials/inputs-and-sub-scripts.md) for a host
callback that uses a separate checkout with explicit pool capacity.

## Close owned resources

The same ownership pattern appears in
[`01_one_shot.dart`](https://github.com/runyaga/dart_monty/blob/v0.130.0-rc.2/example/core/01_one_shot.dart).
`withSession` closes its session after the callback settles. `withPool`
closes its pool. Pool close refuses new checkouts and closes idle workers.
Checked-out sessions remain the caller's responsibility.

Session close revokes further feeds and fails active work. Dart callback
futures remain application-owned and can complete later. Close cannot cancel
an external effect already started by a callback.

Print callbacks run inside the protocol turn. Calls back into the same
session fail immediately, except `close`, which terminates the worker. Host
function callbacks run between turns and can dump their suspended session.
See [suspension and restoration](../user/suspend-and-restore.md).
