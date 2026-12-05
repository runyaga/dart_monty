# Type-check feeds

Follows [`13_type_check.dart`](https://github.com/runyaga/dart_monty/blob/v0.150.0-rc.1/example/core/13_type_check.dart).

[`type_check_demo.dart`](https://github.com/runyaga/dart_monty/blob/v0.150.0-rc.1/example/type_check_demo.dart) shows checks on fresh sessions with an optional worker path passed as `workerLocation`.

Try it live: [AI agent sandbox](https://runyaga.github.io/dart_monty/demos/index.html).

`externalLookup` supplies the host callbacks for one feed. A callback receives
the positional arguments as a list and the keyword arguments as a map. This
callback ignores both and returns `MontyFloat(9.5)`, which Python sees as a
float. The first feed returns `total` as a `MontyFloat`, and `dartValue` is the
Dart double. `typeCheckStubs` supplies the separate static signature. See
[host functions](../concepts/host-functions.md).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession(
    (session) async {
      final result = await session.feedRun(
        '''
total: float = fetch_price("A1") * 2
total
''',
        externalLookup: {
          'fetch_price': ExternalFunction(
            'fetch_price',
            (_, _) => const MontyFloat(9.5),
          ),
        },
      );
      print(result.dartValue);
      try {
        await session.feedRun('fetch_price(42)');
      } on MontyTypingError catch (error) {
        print(error.display().trimRight());
      }
      print((await session.feedRun('total')).dartValue);
      try {
        await session.feedRun(
          '''
w = "anything"
v = w + 1
''',
          skipTypeCheck: true,
        );
      } on MontyRuntimeError catch (error) {
        print(error.exception.excType);
      }
    },
    typeCheck: true,
    typeCheckStubs: 'def fetch_price(sku: str) -> float: ...',
    typeCheckFormat: DiagnosticFormat.concise,
  ),
);
```

`typeCheckFormat` accepts `DiagnosticFormat.full`, `concise`, `azure`,
`json`, `jsonLines`, `rdjson`, `pylint`, `gitlab` and `github`. Null selects
`full`. `typeCheckColor` affects only `full` and `concise`. Assert message
annotations default to 120 bytes, and zero disables them. A null
`printFlushInterval` keeps the worker's default.

Output:

```text
19.0
main.py:1:13: error[invalid-argument-type] Argument to function `fetch_price` is incorrect: Expected `str`, found `Literal[42]`
19.0
TypeError
```

The checker sees definitions from earlier feeds. The third feed checks `total`
using its definition from the first feed. `typeCheckStubs` describes
host-provided names, including inputs and functions. Stubs supply types, not
implementations. A rejected feed throws `MontyTypingError` before its code
runs and leaves the session usable. `display()` returns worker diagnostics
in the configured format. `skipTypeCheck` bypasses the check for one feed, so
the final feed executes and raises a runtime `TypeError`. The `fetch_price(42)`
feed needs no `externalLookup` because checking rejects it before execution. A
later runtime host call needs its own `externalLookup`, since the earlier map
is not a persistent registration. See
[host module stubs](../api/host-modules.md) for imports.

