# Bring your own classes

Python class instances reach Dart as proxies. See
[values](values.md#conversion-and-printing-table) for value conversion and
[expose a Dart object](#expose-a-dart-object) for Dart object bindings.

Try it live: [AI agent sandbox](https://runyaga.github.io/dart_monty/demos/index.html).

## Read Python class instances

Follows [`10_dataclasses.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/10_dataclasses.dart).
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

Follows [`20_host_dataclasses.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/20_host_dataclasses.dart).
`HostClass` declares fields, properties, methods, and construction.
`ClassType` and `ClassInstance` expose only the members allowed by their
policies. These wrappers grant access to live Dart objects.

Policies default to exposing nothing. `ExposurePolicy.allPublic()` exposes
public members. `ExposurePolicy.named(names)` exposes only the supplied names,
and `ExposurePolicy.none()` exposes nothing. Python never calls a host method
or reads a lazy attribute whose name starts with `_`, under any policy, as
upstream does. `__call__` is the exception, because it constructs. A lazy read
of a public method name returns the method even when `allowedMethods` denies it. In the snippet,
`eagerAttrs: ExposurePolicy.allPublic()` copies the descriptor's fields,
including `name`, and `lazyAttrs: ExposurePolicy.named(['age'])` reads the
`age` property through its Dart getter on access. `allowedMethods` permits
`birthday`. The `policies` argument of `ClassInstance` governs the supplied instance and
`instancePolicies` of `ClassType` governs instances that Python creates through the
class wrapper. `init: true` enables construction. See
[`ClassInstance` policies](https://pub.dev/documentation/dart_monty/latest/dart_monty/ClassInstance-class.html)
for denied access.

`feedRun` answers host method calls, lazy property reads and constructor calls
with the descriptor callbacks, so no manual `feedStart` loop is needed. Eager
field reads do not suspend. A callback can throw
`ExternalException(PythonException.typeError, message)` to raise that Python
exception in the sandbox. See
[host failures and Python failures](../api/errors.md#externalexception).

Fields, properties, class attributes and the `convertValue` callback supplied
to `ClassType` return `Object?`. The conversion hook also accepts nullable
input. Null becomes Python `None`, existing `MontyValue` objects pass through,
and unconvertible results raise Python `TypeError`.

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
              PythonException.typeError,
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
      throw const ExternalException(
        PythonException.typeError,
        'User takes a name and age',
      );
    },
  );
  final policies = ExposurePolicies(
    eagerAttrs: ExposurePolicy.allPublic(),
    lazyAttrs: ExposurePolicy.named(['age']),
    allowedMethods: ExposurePolicy.named(['birthday']),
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
  ([`object_bridge.rs`](https://github.com/pydantic/monty/blob/v1.5.0/crates/monty/src/object_bridge.rs#L1066-L1080)).
- Python attribute assignment on a host instance changes the sandbox copy
  and leaves the Dart object unchanged. Host methods run on the Dart object
  ([`host_class.rs`](https://github.com/pydantic/monty/blob/v1.5.0/crates/monty/src/types/host_class.rs#L27-L45)).
- A sandbox instance returned to Python as a `MontyClassProxy` resolves by
  its instance id to the original object, and Python ignores the proxy's
  attribute values. Upstream marks this with a TODO, so it may change in a
  later release
  ([`object_bridge.rs`](https://github.com/pydantic/monty/blob/v1.5.0/crates/monty/src/object_bridge.rs#L1052-L1064)).

Dumps omit these host-object
registrations. See [restoration](../api/suspend-and-resume.md#restore-host-bindings).
