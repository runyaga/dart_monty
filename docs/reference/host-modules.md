# Host modules

`ExternalModule` exposes a named group of values and host functions through
Python imports. Register modules with `externalModules` on `withSession` or
`checkout`. The session retains the map for imports and dotted calls.

## Import a module

This follows [15_host_module.dart](https://github.com/runyaga/dart_monty/blob/v0.140.0-rc.1/example/core/15_host_module.dart).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() async {
  final tools = ExternalModule({
    'VERSION': 3,
    'add': MontyHostFunction('add', (arguments, keywords) {
      final left = arguments[0] as MontyInt;
      final right = arguments[1] as MontyInt;

      return MontyInt(left.value + right.value);
    }),
  });

  final result = await Monty.withPool(
    (monty) => monty.withSession(
      (session) => session.feedRun('import tools\ntools.add(2, 3)'),
      externalModules: {'tools': tools},
    ),
  );
  print(result); // MontyInt(5)
}
```

Output: `MontyInt(5)`. Python calls `tools.add` through the session module map.

`ExternalModule` copies its attribute map once. The copy is shallow: nested
Dart values remain the same objects. A mutation to one of those objects affects
its next conversion into Python. Values already imported into Python retain
their converted contents.

## Register nested modules

This also follows [15_host_module.dart](https://github.com/runyaga/dart_monty/blob/v0.140.0-rc.1/example/core/15_host_module.dart).
A nested `ExternalModule` becomes a submodule under its parent's dotted path.

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession(
    (session) async {
      final result = await session.feedRun('import tools.text\ntools.text.LABEL');
      print(result.dartValue);
    },
    externalModules: {
      'tools': ExternalModule({
        'text': ExternalModule({'LABEL': 'ready'}),
      }),
    },
  ),
);
```

Output: `ready`. The top-level map contains `tools`, without a separate
`tools.text` entry or factory. A missing dotted component, or a component that
is not a module, raises `ModuleNotFoundError`.

Names beginning with an underscore stay in the Dart `attrs` map but are hidden
from Python, including protected submodules. Python module attributes are
read-only. Attribute assignment fails.

## Module map and factory lifetime

The session reads the supplied map directly. Names and entries are validated
when requested, rather than at checkout. An entry can be an `ExternalModule`
or a zero-argument factory returning a module or a future of one.

| Entry or event | Subsequent request |
| --- | --- |
| Direct module entry | Reads the live map, including replacements and removals. |
| Factory result installed successfully | Uses the cached module, even if the map changes. |
| Factory throws or returns a non-module | Reports the failure and retries the factory on the next request. |
| Session reset or dump restoration | Clears factory results and resolves through the supplied map again. |

A factory runs on its first import, stub request, or call through a restored
module binding. An unused factory remains uncalled. Stub requests precede type
checking, so a factory can run even if the feed fails type checking.

## Stubs

The optional `stubs` field contains `.pyi` source. The worker requests it before
execution when the session has type checking enabled.

1. The worker scans imports in source order and requests top-level module names.
2. Built-in modules never reach the host. Type-checker vendored modules such as
   `abc`, `builtins`, `enum`, `types` and `typing_extensions` also skip stub
   requests. Their runtime imports can still use eligible host-module entries.
3. The driver resolves requested entries and collects stubs from each module
   and its public submodules, keyed by dotted path. A module without stubs
   contributes no source.
4. A successful answer marks the requested modules as asked for this session.
   A failed answer ends the feed and leaves the requested names eligible for
   retry. Reset clears the request record.

A session without type checking, or a feed with `skipTypeCheck`, requests no
stubs. See [Execution API](../user/api-reference.md) for type-check settings.

A stub request resolves names in order. Synchronous module results install
immediately. Futures are staged, awaited together, then installed in request
order. These failure outcomes matter when factories have side effects:

| Failure | Installed results and remaining work |
| --- | --- |
| Synchronous factory throws or returns a non-module | Earlier installed results remain. Later factories do not run. Staged future results are discarded. |
| A staged future fails | Earlier synchronous installations remain. No staged future result installs. |
| A staged future returns a non-module | Earlier installations remain, including preceding future results. Later future results do not install. |

Results without an installation are not cached. The next request can rerun
those factories. See [Upstream divergences](upstream-divergences.md) for
binding differences.

## Modules and lookup values

`externalLookup` belongs to one feed and resolves bare names. Inputs take
precedence because they bind globals before lookup. A resolved plain value
stays in the Python namespace. A bound host function still needs a callback
in each calling feed's lookup map.

Module functions resolve by dotted name through the session module map.
A dotted name never uses `externalLookup`. An `ExternalModule` cannot be an
ordinary input or returned value, even inside a container. The arena writer
rejects that conversion.

See [Host functions](../tutorials/host-functions-intro.md) for validation and
[Asynchronous calls](../deep-dives/async-matrix.md) for future results.

## Import routing

The driver answers host-module imports and `import_stubs` requests from the
session module map before mounts or the OS handler. This applies to automatic
feeds and snapshot resumes. A missing module raises `ModuleNotFoundError`.
Built-in modules such as `json` and `math` resolve inside the interpreter.

`feedRun` handles system sleeps before module dispatch. Manual `resumeAuto`
routes those sleeps to mounts and the OS handler. Other OS calls also reach
mounts before the fallback handler. See [OS access](os-access.md).

[15_host_module.dart](https://github.com/runyaga/dart_monty/blob/v0.140.0-rc.1/example/core/15_host_module.dart) also demonstrates
module identity, protected attributes, invalid names and host exceptions.
See [Suspend and restore execution](../user/suspend-and-restore.md) for restored
bindings, debugger examples and durable workflows.
