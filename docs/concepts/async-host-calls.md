# Run asynchronous host calls

`feedRun` answers host calls automatically. A Dart future and a Python
awaitable have different dispatch rules. Use `coroutine` to expose a callback
as a Python awaitable, or `feedStart` to settle calls manually.

## Await host calls automatically

This builds on [host functions](../concepts/host-functions.md) and
uses the `coroutine` wrapper shown in
[18_durable_agent.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/18_durable_agent.dart).

These snippets accept top-level Python `await`. The final expression supplies
the feed result, directly from `feedRun` or through `MontyComplete.output` when
`feedStart` is driven manually. `asyncio` is a Python module. `ValueError` and
`str` are Python builtins.

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    final result = await session.feedRun(
      '''
import asyncio
await asyncio.gather(fetch(1), fetch(2))
''',
      externalLookup: {
        'fetch': ExternalFunction('fetch', coroutine((args, kwargs) async {
          if (args case [MontyInt(:final value)] when kwargs.isEmpty) {
            return MontyInt(value * 10);
          }
          throw const ExternalException(PythonException.typeError, 'fetch expects one integer');
        })),
      },
    );
    print(result.dartValue);
  }),
);
```

Output: `[10, 20]`.

`externalLookup` maps the Python name `fetch` to the supplied host callback.
Its positional arguments are a `List<MontyValue>` and its keyword arguments a
`Map<String, MontyValue>`. Each Python integer arrives as a `MontyInt`, and
`kwargs` is empty. The returned `MontyInt` becomes a Python integer.

A `MontyValue` prints as its wrapper. See the
[conversion and printing table](../concepts/values.md#conversion-and-printing-table).
Wrappers compare equal when their payloads are equal. `ExternalException`
raises a Python exception of the given type. See its
[contract](../api/errors.md#externalexception).

`result` is a `MontyList`. `dartValue` converts its integer elements to Dart
integers, so Dart prints `[10, 20]`.

| Callback or answer | Python use | Driver behavior |
| --- | --- | --- |
| Unmarked callback returns a value | `fetch(1)` | Returns the value directly. |
| Unmarked callback returns a Dart future | `fetch(1)` | Waits for the future and returns its value. |
| Unmarked callback returns an integer, directly or through a future | `await fetch(1)` | Python raises `TypeError` because an integer is not awaitable. |
| `coroutine` callback, eager await permitted | `await fetch(1)` | Waits in place and supplies an awaitable answer. |
| `coroutine` callback, eager await unavailable | `asyncio.gather(fetch(1), fetch(2))` | Starts calls, records pending futures, and settles them as results arrive. |
| Manual `ExternalFuture` answer | Await or gather | Leaves the call pending until a `FutureSnapshot.resume` settles its ID. |

`FunctionSnapshot.allowEagerAwait` is `true` for a direct `await fetch(1)` and
`false` for calls inside `asyncio.gather(fetch(1), fetch(2))`. It indicates
whether the interpreter permits an in-place wait. A callback marked with `coroutine` can return either a value
or a future. An unmarked Dart future alone does not enable concurrent Python
calls. See [Host functions](../concepts/host-functions.md#return-a-dart-future)
for that simpler case. Host-module functions use the same dispatch rules.

The automatic example above exercises pending-call dispatch. Its callback contains no
asynchronous wait, so the printed result does not demonstrate overlapping I/O.

## Settle pending calls manually

This follows [06_futures_and_lookups.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/06_futures_and_lookups.dart).
`fetch` has no definition here, so each direct call suspends as a
`FunctionSnapshot` for the host to answer
([host calls without registration](../concepts/host-functions.md#undefined-names)).
Answering with `ExternalFuture` keeps the call ID
pending and lets other Python tasks continue. Both `fetch` calls become
pending before a nonempty `FutureSnapshot` is returned. Each
`FunctionSnapshot` argument list contains the single `MontyInt` passed to
that call. The loop answers one pending ID per resume to demonstrate partial
settlement and Python exception handling.

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    var snapshot = await session.feedStart('''
import asyncio
async def safe(n):
    try:
        return await fetch(n)
    except ValueError as error:
        return str(error)
await asyncio.gather(safe(1), safe(2))
''');
    // Host result for fetch(1). Other keys fail with ValueError.
    const firstFetchResult = MontyInt(10);
    final arguments = <int, int>{};
    while (snapshot is! MontyComplete) {
      switch (snapshot) {
        case FunctionSnapshot(
          :final callId,
          :final functionName,
          args: [MontyInt(value: final key)],
        ):
          arguments[callId] = key;
          print('$functionName($key) -> pending #$callId');
          snapshot = await snapshot.resume(const ExternalFuture());
        case FunctionSnapshot(:final args):
          throw StateError('expected one integer argument, got $args');
        case FutureSnapshot(:final pendingCallIds):
          final id = pendingCallIds.first;
          snapshot = await snapshot.resume({
            id: arguments[id] == 1
                ? const ExternalReturnValue(firstFetchResult)
                : const ExternalException(PythonException.valueError, 'bad key'),
          });
        case NameLookupSnapshot(:final variableName):
          throw StateError('unexpected lookup: $variableName');
        case MontyComplete():
          break;
      }
    }
    print(snapshot.output.dartValue);
  }),
);
```

Output:

```text
fetch(1) -> pending #0
fetch(2) -> pending #1
[10, bad key]
```

`pendingCallIds` arrives in arbitrary order. Track arguments by `callId`, as
this example does, rather than by position in that collection. Unsettled IDs
appear again in the next `FutureSnapshot`. `asyncio.gather` returns results in
input order, regardless of settlement order. The call IDs and
diagnostic-line order shown are those observed in one run.
`ExternalException` raises at the Python await, where Python can catch it.
Here, `ExternalException(PythonException.valueError, 'bad key')` produces a caught
`ValueError` whose string is `bad key`. `dartValue` recursively converts the
result to a Dart list holding the integer `10` and the string `bad key`. Dart
prints list strings without quotes.

In one run, the first pending set was `[1, 0]`. Settling ID `1` with
`ValueError('bad key')` returned another `FutureSnapshot` containing `[0]`.
Settling ID `0` completed the feed. Example 06 instead settles all three
pending calls in one resume.

This snippet produces no `NameLookupSnapshot` because `fetch` is called
directly. For bare-name lookups, see `_lookups` in
[06_futures_and_lookups.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/06_futures_and_lookups.dart).

`FutureSnapshot.resumeAuto` waits for coroutines started by automatic resumes.
It cannot settle manually supplied pending futures without corresponding host
coroutines. In that case it terminates the session and throws `StateError`.

## Sleeps

`feedRun` handles `system.sleep` and `system.async_sleep` in the driver, within
`ResourceLimits.maxTotalSleep`. Manual `resumeAuto` routes these OS calls to
mounts and the OS handler. Other sleep calls also use the OS route, subject to
session OS policy. See [OS access](../api/filesystem-and-os.md).
