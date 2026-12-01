# Run asynchronous host calls

`feedRun` answers host calls automatically. A Dart future and a Python
awaitable have different dispatch rules. Use `coroutine` to expose a callback
as a Python awaitable, or `feedStart` to settle calls manually.

## Await host calls automatically

This follows [03_externals_and_os.dart](https://github.com/runyaga/dart_monty/blob/v0.130.0-rc.2/example/core/03_externals_and_os.dart)
and the pending-call example in
[06_futures_and_lookups.dart](https://github.com/runyaga/dart_monty/blob/v0.130.0-rc.2/example/core/06_futures_and_lookups.dart).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    final result = await session.feedRun(
      'import asyncio\nawait asyncio.gather(fetch(1), fetch(2))',
      externalLookup: {
        'fetch': MontyHostFunction('fetch', coroutine((args, kwargs) async {
          if (args case [MontyInt(:final value)] when kwargs.isEmpty) {
            return MontyInt(value * 10);
          }
          throw const ExternalException('TypeError', 'fetch expects one integer');
        })),
      },
    );
    print(result.dartValue);
  }),
);
```

Output: `[10, 20]`.

| Callback or answer | Python use | Driver behavior |
| --- | --- | --- |
| Unmarked callback returns a value | `fetch(1)` | Returns the value directly. |
| Unmarked callback returns a Dart future | `fetch(1)` | Waits for the future and returns its value. |
| Unmarked callback returns an integer, directly or through a future | `await fetch(1)` | Python raises `TypeError` because an integer is not awaitable. |
| `coroutine` callback, eager await permitted | `await fetch(1)` | Waits in place and supplies an awaitable answer. |
| `coroutine` callback, eager await unavailable | `asyncio.gather(fetch(1), fetch(2))` | Starts calls, records pending futures, and settles them as results arrive. |
| Manual `ExternalFuture` answer | Await or gather | Leaves the call pending until a `FutureSnapshot.resume` settles its ID. |

`FunctionSnapshot.allowEagerAwait` indicates whether the interpreter permits
an in-place wait. A callback marked with `coroutine` can return either a value
or a future. An unmarked Dart future alone does not enable concurrent Python
calls. See [Host functions](../tutorials/host-functions-intro.md#return-a-dart-future)
for that simpler case. Host-module functions use the same dispatch rules.

## Settle pending calls manually

This follows [06_futures_and_lookups.dart](https://github.com/runyaga/dart_monty/blob/v0.130.0-rc.2/example/core/06_futures_and_lookups.dart).
Each `ExternalFuture` keeps its call ID pending. The loop answers one pending
ID per resume to demonstrate partial settlement and Python exception handling.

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
    final arguments = <int, int>{};
    while (snapshot is! MontyComplete) {
      switch (snapshot) {
        case FunctionSnapshot():
          arguments[snapshot.callId] = (snapshot.args.single as MontyInt).value;
          snapshot = await snapshot.resume(const ExternalFuture());
        case FutureSnapshot(:final pendingCallIds):
          final id = pendingCallIds.first;
          snapshot = await snapshot.resume({
            id: arguments[id] == 1
                ? const ExternalReturnValue(MontyInt(10))
                : const ExternalException('ValueError', 'bad key'),
          });
        case NameLookupSnapshot():
          snapshot = await snapshot.resume();
        case MontyComplete():
          break;
      }
    }
    print(snapshot.output.dartValue);
  }),
);
```

Output: `[10, bad key]`. Unsettled IDs appear again in `pendingCallIds`.
`ExternalException` raises at the Python await, where Python can catch it.
A name lookup resumed without a value remains undefined.

`FutureSnapshot.resumeAuto` waits for coroutines started by automatic resumes.
It cannot settle manually supplied pending futures without corresponding host
coroutines. In that case it terminates the session and throws `StateError`.

## Sleeps

`feedRun` handles `system.sleep` and `system.async_sleep` in the driver, within
`ResourceLimits.maxTotalSleep`. Manual `resumeAuto` routes these OS calls to
mounts and the OS handler. Other sleep calls also use the OS route, subject to
session OS policy. See [OS access](../reference/os-access.md).
