# Validate and answer host calls

`ExternalFunction` exposes a Dart callback to Python. It receives positional
arguments as a list and keyword arguments as a map of `MontyValue` objects.
The callback validates them and returns `FutureOr<Object?>`. Ordinary Dart
values convert to Python values, null becomes `None`, and `MontyValue` results
pass through. An unconvertible result raises Python `TypeError`.

Python integers arrive as `MontyInt` and strings as `MontyString`. A call with
no arguments passes an empty list and an empty map. `.dartValue` unwraps a
`MontyValue` to a Dart value, so `print` shows `42` and not `MontyInt(42)`. See
[getting started](../getting-started/dart.md) and [values](values.md).

## Declaration metadata

The declaration types below are for generated host bindings. Hand-written host
functions use `ExternalFunction`, `ExternalModule` and `HostClass`.

`HostCallableShape` stores handler-free parameter, result, overload and async
metadata. Its parameter and overload lists are copied into unmodifiable storage.
`HostParameter` records a Python name, `HostParameterKind`, `HostType` and an
optional `HostDefault`. A missing default denotes a required parameter unless
its descriptor uses `HostTypes.omittable`.

`HostTypes` constructs descriptors classified by `HostTypeKind`. Each descriptor
retains its canonical Dart `representation`, annotation and ordered children.
`HostCodec` supplies the typed encode and decode contract for nominal descriptors.
`HostUnion` carries an alternative index and its value. `HostOptional` distinguishes
absence from a supplied value, including nullable null. Recipe defaults retain
identity and version without executing their creator. These data types expose
metadata for declaration consumers. They do not bind executable callbacks.

`HostParameters` is an immutable, validated parameter sequence whose Dart
argument product is fixed by its type. `HostSignature` pairs that product with a
return descriptor. Construction checks names, parameter order, defaults and
descriptor representations, and throws `InvalidHostDeclaration` when a
declaration breaks one of those rules.

## Declared host callables

`HostSignature.bindSync` binds a Dart handler to a Python name and returns an
`ExternalFunction`. The handler receives a `HostCall`, whose `invocationId` is
unique within the checkout, and the typed argument product. `HostBindings`
collects declared functions, modules built with `ExternalModule.declared` and
module factories that run once per checkout. Pass it as `hostBindings` when a
session is checked out. A module's typed non-callable values are `HostAttribute`
entries built with `HostAttribute.value`.

`HostClass.declared` declares a host class with a nominal `type`, an optional
`HostConstructor` and a list of `HostMember` entries. `HostSignature.bindConstructor`
binds the constructor. `HostMember.field`, `HostMember.property` and
`HostMember.fieldParameter` declare data attributes, and
`HostSignature.bindMethod`, `bindClassMethod` and `bindStaticMethod` declare
callable members. Each member's `kind` is a `HostMemberKind`. Pass the class
views as `HostBindings.classes` and registered instances as
`HostBindings.receivers`. A bound method whose declared receiver is not
registered with the checkout raises `UndeclaredHostCallable` when it crosses
into Python.

`HostBindings` rejects two registrations for one namespace slot with
`DuplicateHostDeclaration`. A feed that replaces a declared symbol raises
`FrozenHostDeclaration`, and manual stub text that claims a declared symbol
raises `HostStubCollision`. A declared callback called without the checkout's
dispatch raises `UndeclaredHostCallable`. A declared callback whose result
breaks its declared representation or constraints raises
`HostCallbackContractError`. Its `path` names the operation or qualified
symbol, and `reason` describes the failure.

## Validate positional and keyword arguments

This follows [03_externals_and_os.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/03_externals_and_os.dart),
with argument validation from [15_host_module.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/15_host_module.dart).
The callback accepts one integer and an optional integer `factor` keyword.
`TypeError` and `str` are Python built-ins provided by the runtime.
`Monty.withPool` and `pool.withSession` await their callbacks, and `withSession`
closes its session when the callback finishes. See the
[Execution API](../api/pools.md) for configuration and resource limits.

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    final functions = {
      'scale': ExternalFunction('scale', (args, kwargs) {
        final factor = kwargs['factor'] ?? const MontyInt(2);
        if (args case [MontyInt(:final value)]
            when factor is MontyInt &&
                kwargs.keys.every((key) => key == 'factor')) {
          return MontyInt(value * factor.value);
        }
        throw const ExternalException(
          PythonException.typeError,
          'scale expects one integer and an optional integer factor',
        );
      }),
    };
    final result = await session.feedRun(
      'scale(14, factor=3)',
      externalLookup: functions,
    );
    print(result.dartValue);
    final error = await session.feedRun(
      '''
try:
    scale('bad')
except TypeError as error:
    message = str(error)
message
''',
      externalLookup: functions,
    );
    print(error.dartValue);
  }),
);
```

Output:

```text
42
scale expects one integer and an optional integer factor
```

See the [`ExternalException` contract](../api/errors.md#externalexception)
for how a throw reaches Python and Dart.

## Return a Dart future

This follows [03_externals_and_os.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/03_externals_and_os.dart).
A callback can return a Dart future while Python calls it without `await`.
Use [asynchronous host calls](async-host-calls.md) for dispatch and settlement
rules.

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    final result = await session.feedRun(
      'answer()',
      externalLookup: {
        'answer': ExternalFunction('answer', (args, kwargs) async {
          if (args.isNotEmpty || kwargs.isNotEmpty) {
            throw const ExternalException(PythonException.typeError, 'answer takes no arguments');
          }
          return const MontyInt(42);
        }),
      },
    );
    print(result.dartValue);
  }),
);
```

Output: `42`. See [asynchronous host calls](async-host-calls.md) when Python
must await a callback or combine calls with `asyncio.gather`.

## Host dispatch

`externalLookup` belongs to one feed. Supply the callback map on every feed
that calls its functions, even when Python retains a function binding from an
earlier feed. A bare unresolved name uses the lookup key as its binding and
call name. [Inputs](../api/sessions.md) bind globals before lookup, so they take precedence.
A plain lookup value becomes a Python global when the name resolves. A call to
an unregistered name is described under
[host calls without registration](host-functions.md#undefined-names).

Dotted function names route through the session's `externalModules` map.
Use [host modules](../api/host-modules.md) for importable groups of values
and functions shared across feeds. Feeds receive their mounts and OS handler
explicitly too.

`ExternalFunction`'s const unnamed constructor accepts a callback returning
`FutureOr<Object?>`. `fn` converts Dart results and validates them for direct
calls. Methods and OS handlers share this return contract.

`feedRun` drives dispatch. In these examples, the final Python expression
provides its `MontyValue` result, including `message` after the `try`/`except`.
`feedStart` exposes [snapshots for manual answers](../api/suspend-and-resume.md). A print callback receives ordered stdout and
stderr fragments. See [output capture](../api/sessions.md#capture-python-output)
and [asynchronous calls](async-host-calls.md) for manual settlement.

## Undefined names

A direct call to an undefined global name suspends under `feedStart` as a
`FunctionSnapshot` named after that call, without registering it in
`externalLookup`. The host supplies the return value or raises an exception
through `resume`. Under `feedRun`, the same call raises `NameError` unless a
host function is registered. A bare reference or an assignment of an undefined
name suspends as a `NameLookupSnapshot` instead. See
[host dispatch](#host-dispatch) for registering Dart
callbacks through `externalLookup` and `ExternalFunction`.

