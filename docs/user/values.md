# Pass values and objects

Feeds accept named `MontyValue` inputs and return a `MontyValue`. Use
`MontyValue.fromDart` for Dart data, `dartValue` for a Dart representation,
and subtype matching when Python type distinctions matter.

## Convert data and inspect results

Follows [`07_all_values.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0-rc.1/example/core/07_all_values.dart).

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
    switch (total) {
      case MontyInt(:final value):
        print('integer: $value');
      default:
        throw StateError('expected an integer');
    }
    final dictionary = await session.feedRun('{"name": "Ada", 2: [3, 4]}');
    if (dictionary case MontyDict(:final pairs)) {
      for (final (key, value) in pairs) {
        print('${key.dartValue}: ${value.dartValue}');
      }
    }
  }),
);
```

Output:

```text
integer: 42
name: Ada
2: [3, 4]
```

`fromDart` accepts existing `MontyValue` objects, null, booleans, integers,
doubles, strings, `DateTime`, `Uint8List`, lists, and maps. It converts list
elements and map keys and values recursively. Cyclic containers raise
`ArgumentError`. Use an explicit `MontyFloat` when an integral double must
remain a Python float on dart2js.

| Python value | Dart wrapper | Reading the value |
|---|---|---|
| `None`, bool, int within ±2^53, float, str | `MontyNone`, `MontyBool`, `MontyInt`, `MontyFloat`, `MontyString` | `dartValue` returns a Dart primitive |
| int beyond ±2^53 | `MontyBigInt` | `value` is a `BigInt` |
| decimal.Decimal | `MontyDecimal` | `value` retains the exact decimal text and `dartValue` returns the wrapper |
| bytes | `MontyBytes` | `value` is a `Uint8List` of byte values |
| list, tuple, set, frozenset | `MontyList`, `MontyTuple`, `MontySet`, `MontyFrozenSet` | `items` retains typed elements |
| dict | `MontyDict` | `pairs` retains insertion order and non-string keys |
| date, datetime, timedelta | `MontyDate`, `MontyDateTime`, `MontyTimeDelta` | `dartValue` returns `DateTime` or `Duration` |
| named tuple | `MontyNamedTuple` | `typeName`, `fieldNames`, and `items` retain its shape |
| Exception object | `MontyExceptionValue` | `excType` and `message` describe a value, not a raised failure |

`dartValue` unwraps nested collections. Dictionaries with non-string keys
project as pairs rather than a string-keyed map. Some structured values
project as tagged maps or retain their wrapper. Pass the original
`MontyValue` back to Python. `fromDart` rejects tagged maps from these
projections. Use `MontyBigInt` explicitly for a Dart `BigInt`.

`MontyDecimal('1.25')` validates decimal text without rounding or rewriting
it. Its `value` preserves scale, sign and NaN payload.

## Read Python class instances

Follows [`10_dataclasses.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0-rc.1/example/core/10_dataclasses.dart).
A Python instance arrives as `MontyClassProxy`. Its `classType` identifies
the class, `id` identifies the instance, and `attrs` contains its
attributes. Construct application objects explicitly.

```dart
import 'package:dart_monty/dart_monty.dart';

final class User {
  const User(this.name, this.age);
  final String name;
  final int age;
}

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    final result =
        await session.feedRun('''
from dataclasses import dataclass
@dataclass
class User:
    name: str
    age: int
User("Ada", 30)
''')
            as MontyClassProxy;
    if (result.classType.name != 'User' || !result.classType.isDataclass) {
      throw StateError('expected User dataclass');
    }
    final user = User(
      (result.attrs['name']! as MontyString).value,
      (result.attrs['age']! as MontyInt).value,
    );
    print('${user.name}: ${user.age}');
  }),
);
```

Output: `Ada: 30`. Hydration copies data into a Dart object. It does not
register Dart methods with Python.

## Expose a Dart object

Follows [`20_host_dataclasses.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0-rc.1/example/core/20_host_dataclasses.dart).
`HostClass` declares fields, properties, methods, and construction.
`ClassType` and `ClassInstance` expose only the members allowed by their
policies. These wrappers grant access to live Dart objects.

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
        MontyString(:final value),
        MontyInt(value: final age),
      ] when kwargs.isEmpty) {
        return User(value, age);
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
construction through the class wrapper. A returned registered instance
resolves to the same wrapper and Dart object.

These identity rules follow the cited upstream monty 1.3.0 implementations:

- Each import of a host instance creates a new Python object. Repeated
  references within one import share identity, so `is` holds within one
  feed and not across feeds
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
