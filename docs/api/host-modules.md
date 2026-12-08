# Host modules

`ExternalModule` exposes a named group of values and host functions through
Python imports. `withSession` takes `Map<String, ModuleRegistration>?` as its
`externalModules` argument. Register modules with that map or with `checkout`.
The session retains the map for imports and dotted calls.

`ModuleRegistration.module(tools)` registers a direct module.
`ModuleRegistration.factory(() => tools)` registers a lazy factory with an
`ExternalModule` return type, either synchronous or asynchronous. Both forms
use the same live map and factory cache.

Module lookups, factories and host functions follow the
[host exception text rule](../concepts/security.md#host-exception-text).

See [Run Python from Dart](../getting-started/dart.md) for pool and session
setup and [Configure execution](../api/pools.md) for session options.
`withPool` and `withSession` await their callbacks and return their results.
`feedRun` returns the value of the last expression as a `MontyValue`, or
`MontyNone()` when the code ends in a statement. Type checking is off unless a
session enables it.

## Import a module

This simplifies the `tools` module from [15_host_module.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/15_host_module.dart).
Python positional arguments reach the callback as `MontyValue` wrappers in
`args`, and keyword arguments arrive in `kwargs`. This callback accepts two
positional integers and raises `ExternalException` otherwise. See
[Host functions](../concepts/host-functions.md) for argument validation.

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() async {
  final tools = ExternalModule({
    'VERSION': 3,
    'add': ExternalFunction('add', (args, kwargs) {
      if (args case [
        MontyInt(value: final left),
        MontyInt(value: final right),
      ] when kwargs.isEmpty) {
        return MontyInt(left + right);
      }
      throw const ExternalException(PythonException.typeError, 'add expects two integers');
    }),
  });

  final result = await Monty.withPool(
    (pool) => pool.withSession(
      (session) => session.feedRun('''
import tools
tools.add(2, 3)
'''),
      externalModules: {'tools': .module(tools)},
    ),
  );
  print(result);
}
```

Output: `MontyInt(5)`. Python calls `tools.add` through the session module map.
`result` is a `MontyValue`, so printing it shows the wrapper `MontyInt(5)`.
Its `.dartValue` is the Dart integer `5`. The nested example below prints
`.dartValue`, so its string appears without a wrapper. See
[conversion and printing](../concepts/values.md#conversion-and-printing-table).

The callable name comes from the module path and the attribute key, here
`tools.add`. Calls resolve that name through the session module map, including
calls made through a Python alias such as `from tools import add`.

`ExternalModule` copies its attribute map once. The copy is shallow: nested
Dart values remain the same objects. A mutation to one of those objects affects
its next conversion into Python. Values already imported into Python retain
their converted contents.

Each `import` statement asks the host for the module again. The host converts
the whole public module tree at import time, including unused values such as
the version number. A later import can receive updated contents, and bindings
from an earlier import keep their converted values. This is separate from the
session cache of successful factory results.

## Register nested modules

This simplifies the nested module from [15_host_module.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/15_host_module.dart).
A nested `ExternalModule` becomes a submodule under its parent's dotted path.

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession(
    (session) async {
      final result = await session.feedRun('''
import tools.sub
tools.sub.TAG
''');
      print(result.dartValue);
    },
    externalModules: {
      'tools': .module(ExternalModule({
        'sub': ExternalModule({'TAG': 'nested'}),
      })),
    },
  ),
);
```

Output: `nested`. The top-level map contains `tools`, without a separate
`tools.sub` entry or factory. A missing dotted component, or a component that
is not a module, raises `ModuleNotFoundError`.

Names that begin with an underscore stay in the Dart `attrs` map but are
omitted from `publicAttrs` and hidden from Python, including protected
submodules. Every `ExternalModule` carries a UUID `id`, generated randomly when
omitted. Returning an imported module from Python produces an `ExternalModule`
with that `id` and its public attributes. Python module attributes are
read-only, and attribute assignment raises `AttributeError`.

## Module map and factory lifetime

Try it live: [multi-file script runner](https://runyaga.github.io/dart_monty/demos/index.html).

The session reads the supplied map directly. Names and entries are validated
when requested, rather than at checkout. Each entry is a
`ModuleRegistration.module` or `ModuleRegistration.factory` value.

| Entry or event | Subsequent request |
| --- | --- |
| Direct module entry | Reads the live map, including replacements and removals. |
| Factory result installed successfully | Uses the cached module, even if the map changes. |
| Factory throws | Reports the failure and retries the factory on the next request. |
| New session or dump restoration | Starts with an empty factory cache and resolves through the supplied map again. |

A factory runs on its first import, stub request, or call through a restored
module binding. An unused factory remains uncalled. Stub requests precede type
checking, so a factory can run even if the feed fails type checking.

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() async {
  var built = 0;
  await Monty.withPool(
    (pool) => pool.withSession(
      (session) async {
        final result = await session.feedRun(
          '''
import tools
tools.VERSION + 1
''',
        );
        print('${result.dartValue} (factory calls: $built)');
      },
      typeCheck: true,
      externalModules: {
        'tools': .factory(() {
          built++;
          return ExternalModule(
            {'VERSION': 3},
            stubs: '''
VERSION: int
''',
          );
        }),
      },
    ),
  );
}
```

Output: `4 (factory calls: 1)`. The stub request runs the factory, supplies the
type declaration, and caches the module for execution.

## Stubs

Try it live: [AI agent sandbox](https://runyaga.github.io/dart_monty/demos/index.html).

The optional `stubs` field contains `.pyi` source. The worker requests it before
execution when the session has type checking enabled.

1. The worker scans imports in source order and requests top-level module names.
2. Built-in modules never reach the host. The reserved names `abc`, `builtins`,
   `enum`, `types` and `typing_extensions` also skip stub requests. Their
   runtime imports can still use eligible host-module entries. Only four of
   them have vendored stubs, and `import enum` fails type checking with
   `unresolved-import`.
3. The driver resolves requested entries and collects stubs from each module
   and its public submodules, keyed by dotted path. A module without stubs
   contributes no source.
4. A successful answer marks the requested modules as asked for this session.
   A failed answer ends the feed and leaves the requested names eligible for
   retry. A new session starts with an empty request record.

A session without type checking, or a feed with `skipTypeCheck`, requests no
stubs. See [Type-check feeds](../concepts/type-checking.md#type-check-feeds) for type-check settings.

A stub request resolves names in order. Synchronous module results install
immediately. Futures are staged, awaited together, then installed in request
order. A synchronous factory failure leaves earlier synchronous installations
in place and prevents later factories from running. If a staged future fails,
earlier synchronous installations remain and no staged future result installs.
These outcomes matter when factories have side effects:

| Failure | Installed results and remaining work |
| --- | --- |
| Synchronous factory throws | Earlier installed results remain. Later factories do not run. Staged future results are discarded. |
| A staged future fails | Earlier synchronous installations remain. No staged future result installs. |

Failed factories are not cached. The next request can rerun those factories.
See [Upstream divergences](../limitations/upstream-divergences.md) for binding
differences.

## Modules and lookup values

`externalLookup` belongs to one feed and resolves bare names. Inputs take
precedence because they bind globals before lookup. A resolved plain value
stays in the Python namespace. A bound host function still needs a callback
in each calling feed's lookup map.

Module functions resolve by dotted name through the session module map.
A dotted name never uses `externalLookup`. An `ExternalModule` cannot enter
Python as an `inputs` value, a lookup value or a host-function return value,
even inside a container. Register it through `externalModules` instead. Python
can return an imported module to Dart as an `ExternalModule`.

See [Host functions](../concepts/host-functions.md) for validation and
[Asynchronous calls](../concepts/async-host-calls.md) for future results.

## Import routing

Host module imports and stub requests use the session module map before file
imports, mounts or the OS handler. See [Filesystem access](../concepts/filesystem.md#import-routing)
for routing order.

## Host type hints

The host answers `typing.get_type_hints` from declared callable shapes.
Declared callable hints describe the implementation parameters and return type.
The wire target determines the result (`lib/src/core/host_answers_type_hints.dart:5`):

| Target | Result |
| --- | --- |
| Class ID, including an unknown ID | `{}` |
| Function name resolved to a declared host callable | Declared parameter and return hints |
| Function name resolved to a raw `ExternalFunction`, BoundMethod or Dart Function | `{}` |
| Function name resolved to `ClassType` | `NameError`: `name 'Any' is not defined` |
| Function name resolved to `ClassInstance` | `NameError`: `name 'KW_ONLY' is not defined` |
| Function name resolved to another host value | `TypeError`: the value is not a module, class, method, or function |
| Missing or null bare lookup entry, missing module, submodule or public attribute | `{}` |
| Dotted lookup that encounters a pending async module factory | `RuntimeError`: `async module factories require AsyncMonty` |

Bare function names use the feed's `externalLookup`. Dotted names use the
session module map. Module resolution failures propagate as Python errors.
The synchronous hints path discards pending factory results instead of
installing them.

## Imports from files

See [Filesystem access](../concepts/filesystem.md#imports-from-files) for file
search, handler behavior, caching and type-checking limits.
