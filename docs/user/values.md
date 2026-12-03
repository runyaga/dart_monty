# Pass values and objects

Feeds accept named `MontyValue` inputs and return a `MontyValue`. Use
`MontyValue.fromDart` for Dart data, `dartValue` for a Dart representation,
and subtype matching when Python type distinctions matter.

`feedRun` returns the value of the last expression as a `MontyValue`, or
`MontyNone()` when the code ends in a statement such as an import or a class
definition. Globals, including imports and class definitions, remain available
to later feeds in the same session. Named `inputs` bind Python globals. See
[inputs and sub-scripts](../tutorials/inputs-and-sub-scripts.md) for the
persistence rules. `MontyValue` is sealed, so a `switch` over its subtypes can
be exhaustive.

See [getting started](getting-started.md) for worker setup, pools and
sessions. The snippets use the default pool and session settings. The
interpreter provides the Python builtins and standard-library modules that
they use, so no host function or external module registration is needed. The
example files name the pool callback parameter `monty`, and the snippets here
name it `pool`.

## Convert data and inspect results

Follows [`07_all_values.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/07_all_values.dart).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    final total = await session.feedRun(
      'sum(numbers)',
      inputs: {
        'numbers': MontyValue.fromDart([10, 20, 12]),
      },
    );
    if (total case MontyInt(:final value)) {
      print('integer: $value');
    } else {
      throw StateError('expected an integer');
    }
    final dictionary = await session.feedRun('{"name": "Ada", 2: [3, 4]}');
    if (dictionary case MontyDict(:final pairs)) {
      for (final (key, value) in pairs) {
        print('${key.dartValue}: ${value.dartValue}');
      }
    } else {
      throw StateError('expected a dictionary');
    }
  }),
);
```

`fromDart([10, 20, 12])` creates a `MontyList` of `MontyInt` values. The
patterns read `value`, the integer payload of `MontyInt`, and `pairs`, the
ordered key and value wrappers of `MontyDict`. Interpolating `key.dartValue`
prints the Dart value, while interpolating `key` prints the wrapper.

Output:

```text
integer: 42
name: Ada
2: [3, 4]
```

`fromDart` accepts existing `MontyValue` objects, null, booleans, integers,
doubles, `BigInt`, strings, `DateTime`, `Duration`, `Uint8List`, lists, sets,
and maps. It converts list elements, set members, and map keys and values
recursively. Set members must be hashable in Python. Cyclic containers raise
`ArgumentError`. Use an explicit `MontyFloat` when an integral double must
remain a Python float on dart2js.

### Conversion and printing table

`toString()` on a `MontyValue` prints the wrapper form, such as `MontyInt(42)`
or `MontyString(Ada)`, with no quotes around a string payload. `dartValue`
returns the Dart value, such as `42`. The Dart column below describes
`dartValue`, including conversions of stored fields. Tagged maps retain type
metadata. Host wrappers retain their Dart objects.

| Subtype | Python type or value | Dart value |
| --- | --- | --- |
| `ClassInstance` | Host class instance | The wrapped host object. |
| `ClassType` | Host class | The wrapped `HostClass<T>` descriptor. |
| `ExternalModule` | Host module | The `ExternalModule` itself, registered through `externalModules` rather than passed as an ordinary sandbox value. |
| `MontyBigInt` | `int` beyond magnitude `2^53` | `BigInt`. |
| `MontyBool` | `bool` | `bool`. |
| `MontyBytes` | `bytes` | `Uint8List` of bytes. |
| `MontyClassProxy` | Class instance | Tagged `Map<String, Object?>` with class, instance ID and attributes. |
| `MontyClassTypeProxy` | Class | Tagged `Map<String, Object?>` with class name, ID, flags and attributes. |
| `MontyComplex` | `complex` | Tagged `Map<String, Object?>` with real and imaginary components. |
| `MontyDate` | `datetime.date` | Local `DateTime` from year, month and day. |
| `MontyDateTime` | `datetime.datetime` | UTC `DateTime` at the instant for an aware value, or local `DateTime` from the fields for a naive value. |
| `MontyDecimal` | `decimal.Decimal` | The `MontyDecimal` itself. `value` retains the exact decimal text, including scale, sign and NaN payload. |
| `MontyDict` | `dict` | `Map<String, Object?>` for all-string keys, or `List<List<Object?>>` of two-element key-value lists otherwise. |
| `MontyEllipsis` | `Ellipsis` (`...`) | The `MontyEllipsis` itself. |
| `MontyExceptionValue` | Exception object | Tagged `Map<String, Object?>` with exception type and message. |
| `MontyFileHandle` | File object from `open()` | Tagged `Map<String, Object?>` with path, mode and position. |
| `MontyFloat` | `float` | `double`, including NaN and infinities. |
| `MontyFrozenSet` | `frozenset` | `List<Object?>` of converted elements. |
| `MontyHostFunction` | Host callable | `FutureOr<MontyValue> Function(List<MontyValue>, Map<String, MontyValue>)`. The constructor accepts a callback returning `FutureOr<Object?>` and converts its result to `MontyValue`. |
| `MontyInt` | `int` | `int`. |
| `MontyList` | `list` | `List<Object?>` of converted items. |
| `MontyNamedTuple` | `collections.namedtuple` instance | Tagged `Map<String, Object?>` with type name, field names and encoded values. |
| `MontyNone` | `None` | `null`. |
| `MontyNotImplemented` | `NotImplemented` | The `MontyNotImplemented` itself. |
| `MontyPath` | `pathlib.Path` | Normalized path `String`. |
| `MontySet` | `set` | `List<Object?>` of converted elements. |
| `MontyStdTypeProxy` | Builtin function or type | The builtin name as a `String`. |
| `MontyString` | `str` | `String`. |
| `MontyTime` | `datetime.time` | The `MontyTime` itself, with time components, optional offset and timezone name, and fold flag. |
| `MontyTimeDelta` | `datetime.timedelta` | Exact `Duration`, or `StateError` if the platform cannot represent the microsecond count exactly. |
| `MontyTimeZone` | `datetime.timezone` | Tagged `Map<String, Object?>` with offset seconds and optional name. |
| `MontyTuple` | `tuple` | `List<Object?>` of converted items. |

Read a payload through `value` for `MontyBool`, `MontyInt`, `MontyBigInt`,
`MontyFloat`, `MontyString`, `MontyDecimal`, `MontyBytes` and `MontyPath`,
through `real` and `imag` for `MontyComplex`, through `items` for lists,
tuples, sets and frozen sets, and
through `pairs` for `MontyDict`, which keeps insertion order and non-string
keys. `MontyNamedTuple` exposes `typeName`, `fieldNames` and `items`.
`MontyExceptionValue` exposes `excType` and `message` and describes a value,
not a raised failure.

`dartValue` unwraps nested collections. A dictionary with string keys projects
to a Dart map. A dictionary with other keys projects to a list of two-element
lists, such as `[[a, 1], [2, 3]]`. Structured values such as exception values
project to tagged maps that contain a type tag key, and others such as
`MontyDecimal` retain their wrapper. Use these projections for inspection and
pass the original `MontyValue` back to Python, because `fromDart` rejects the
tagged maps. `fromDart` converts a Dart `BigInt`, `Duration` and set
directly to `MontyBigInt`, `MontyTimeDelta` and `MontySet`.

`MontyDecimal('1.25')` validates decimal text without rounding or rewriting
it. Its `value` preserves scale, sign and NaN payload.

## Read Python class instances

Follows [`10_dataclasses.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/10_dataclasses.dart).
This page uses Ada and two fields. Example 10 uses Alice, adds a default
`active` field, and builds objects through a registry of several classes.

A Python instance arrives as `MontyClassProxy`. Its `classType` is a
`MontyClassTypeProxy` that carries the class `name`, `id` and `isDataclass`.
The instance has its own `id`, and `attrs` contains its attributes as
`MontyValue` objects. Construct application objects explicitly.

```dart
import 'package:dart_monty/dart_monty.dart';

final class User {
  const User(this.name, this.age);
  final String name;
  final int age;
}

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    final result = await session.feedRun('''
from dataclasses import dataclass
@dataclass
class User:
    name: str
    age: int
User("Ada", 30)
''');
    final user = switch (result) {
      MontyClassProxy(
        :final classType,
        attrs: {
          'name': MontyString(value: final name),
          'age': MontyInt(value: final age),
        },
      )
          when classType.name == 'User' && classType.isDataclass =>
        User(name, age),
      _ => throw StateError('expected User dataclass, got $result'),
    };
    print('${user.name}: ${user.age}');
  }),
);
```

Output: `Ada: 30`. Hydration copies data into a Dart object. It does not
register Dart methods with Python.

## Expose a Dart object

Follows [`20_host_dataclasses.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/20_host_dataclasses.dart).
`HostClass` declares fields, properties, methods, and construction.
`ClassType` and `ClassInstance` expose only the members allowed by their
policies. These wrappers grant access to live Dart objects.

Policies default to exposing nothing. In the snippet, `eagerAttrs: 'all'`
copies the descriptor's fields, including `name`, and `lazyAttrs: ['age']`
reads the `age` property through its Dart getter on access. `allowedMethods`
permits `birthday`. the `policies` argument of `ClassInstance` governs the supplied instance and
`instancePolicies` of `ClassType` governs instances that Python creates through the
class wrapper. `init: true` enables construction. See
[host classes](host-classes.md) for denied access.

`feedRun` answers host method calls, lazy property reads and constructor calls
with the descriptor callbacks, so no manual `feedStart` loop is needed. Eager
field reads do not suspend. A callback can throw `ExternalException(excType,
message)` to raise the named Python exception in the sandbox. See
[host failures and Python failures](../deep-dives/error-hierarchy.md#separate-host-failures-from-python-failures).

```dart
import 'package:dart_monty/dart_monty.dart';

final class User {
  User(this.name, this.age);
  final String name;
  int age;
}

Future<void> main() async {
  final descriptor = HostClass<User>(
    'User',
    isDataclass: true,
    instance: (
      fields: {'name': (user) => MontyString(user.name)},
      properties: {'age': (user) => MontyInt(user.age)},
      methods: {
        'birthday': (user, args, kwargs) {
          if (args.isNotEmpty || kwargs.isNotEmpty) {
            throw const ExternalException(
              'TypeError',
              'birthday takes no arguments',
            );
          }
          return MontyInt(++user.age);
        },
      },
    ),
    construct: (args, kwargs) {
      if (args case [
        MontyString(value: final name),
        MontyInt(value: final age),
      ] when kwargs.isEmpty) {
        return User(name, age);
      }
      throw const ExternalException('TypeError', 'User takes a name and age');
    },
  );
  const policies = (
    eagerAttrs: 'all',
    lazyAttrs: ['age'],
    allowedMethods: ['birthday'],
  );
  final type = ClassType(descriptor, init: true, instancePolicies: policies);
  final ada = User('Ada', 30);
  final instance = ClassInstance(ada, classType: type, policies: policies);
  await Monty.withPool(
    (pool) => pool.withSession((session) async {
      final result = await session.feedRun(
        '(user.name, user.birthday(), user.age, User("Bob", 7).name)',
        inputs: {'user': instance, 'User': type},
      );
      print(result.dartValue);
      final returned = await session.feedRun(
        'user',
        inputs: {'user': instance},
      );
      print(identical(returned, instance));
      print(identical(returned.dartValue, ada));
    }),
  );
}
```

Output:

```text
[Ada, 31, 31, Bob]
true
true
```

Eager fields travel with the wrapper. Lazy properties read the Dart object
on access. The method policy permits `birthday`, and `init: true` permits
construction through the class wrapper. When the supplied instance comes back,
its ID resolves through the host-object registry to the original
`ClassInstance`, and that wrapper's `dartValue` is the original Dart object.
The identity checks above are Dart identity and do not establish Python `is`
across feeds.

These identity rules hold on the current worker. The links point to the
upstream implementations:

- Each import of a host instance creates a new Python object. Repeated
  references within one import share identity. Importing the instance again
  in a later feed creates a different Python object from a reference kept
  from an earlier one. A feed boundary alone does not reimport a global
  ([`object_bridge.rs`](https://github.com/pydantic/monty/blob/v1.3.0/crates/monty/src/object_bridge.rs#L1001-L1015)).
- Python attribute assignment on a host instance changes the sandbox copy
  and leaves the Dart object unchanged. Host methods run on the Dart object
  ([`host_class.rs`](https://github.com/pydantic/monty/blob/v1.3.0/crates/monty/src/types/host_class.rs#L111)).
- A sandbox instance returned to Python as a `MontyClassProxy` resolves by
  its instance id to the original object, and Python ignores the proxy's
  attribute values. Upstream marks this with a TODO, so it may change in a
  later release
  ([`object_bridge.rs`](https://github.com/pydantic/monty/blob/v1.3.0/crates/monty/src/object_bridge.rs#L990-L999)).

Dumps omit these host-object
registrations. See [restoration](suspend-and-restore.md#restore-host-bindings).
