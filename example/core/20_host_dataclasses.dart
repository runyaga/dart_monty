// Examples print what they show. The number in the name is the reading order.
// ignore_for_file: avoid_print, file_names
//
// 20: Dart classes as Python dataclasses
//
// The other direction of example 10: a Dart class crosses into the sandbox
// as a live Python dataclass. A HostClass explicitly names the class and
// its members. A ClassType wraps the class and a ClassInstance
// wraps one object. Inputs can carry both wrappers. Python reads fields
// exposed by the eager policy and calls methods allowed by the method policy.
// Each call runs in Dart on the wrapped object. Python can construct the
// class when the wrapper has init. A returned instance decodes to its sent
// wrapper, preserving object identity.
//
// Covers: HostClass (fields, methods, construct), ClassType (init,
//         instancePolicies), ClassInstance, eager attributes, allowed
//         methods, wrapper identity.
//
// Docs: https://runyaga.github.io/dart_monty/concepts/host-objects.html
// Run: dart run example/core/20_host_dataclasses.dart

import 'package:dart_monty/dart_monty.dart';

// ── The Dart class the sandbox sees ─────────────────────────────────────────
final class User {
  User(this.name, this.age);
  final String name;
  int age;
  int birthday() => ++age;
  @override
  String toString() => 'User($name, $age)';
}

/// The class as Python sees it: its name, its data, its methods, and how to
/// build one when the sandbox calls the class. The `name` field is data the
/// instance carries across. The `age` property is read live from the Dart
/// object every time Python asks for it.
final HostClass<User> _userClass = HostClass(
  'User',
  isDataclass: true,
  instance: (
    fields: {'name': (user) => MontyString(user.name)},
    properties: {'age': (user) => MontyInt(user.age)},
    methods: {
      'birthday': (user, _, _) => MontyInt(user.birthday()),
    },
  ),
  construct: _newUser,
);

User _newUser(List<MontyValue> args, Map<String, MontyValue> _) =>
    switch (args) {
      [MontyString(value: final name), MontyInt(value: final age)] => User(
        name,
        age,
      ),
      _ => throw const ExternalException(
        PythonException.typeError,
        'User() takes (name, age)',
      ),
    };

/// The instance policy both wrappers use: the fields cross eagerly, age is
/// read lazily from the wrapped object, and only birthday may be called.
final ExposurePolicies _instancePolicies = ExposurePolicies(
  eagerAttrs: const ExposurePolicy.allPublic(),
  lazyAttrs: ExposurePolicy.named(const ['age']),
  allowedMethods: ExposurePolicy.named(const ['birthday']),
);

Future<void> main() async {
  // The wrapper pair: the class (constructible) and one live instance.
  final type = ClassType<User>(
    _userClass,
    init: true,
    instancePolicies: _instancePolicies,
  );
  final alice = User('Alice', 30);
  final instance = ClassInstance(
    alice,
    classType: type,
    policies: _instancePolicies,
  );

  // Passing these wrappers through inputs supplies their host-class
  // metadata. These feedRun calls need no separate registration and no
  // manual snapshot loop. The allowed property, method and constructor
  // callbacks run in Dart as Python requests them.
  await Monty.withPool(
    (monty) => monty.withSession((session) async {
      // ── A Dart object as a Python dataclass ─────────────────────────────
      print('\n── reading a Dart object from Python ──');
      // feedRun returns the final Python expression as a MontyValue.
      // Interpolating a MontyString prints MontyString(Alice). dartValue
      // unwraps strings and converts the list and tuple results to lists.
      final name = await session.feedRun(
        'user.name',
        inputs: {
          'user': instance,
        },
      );
      print('user.name = $name');
      if (name != const MontyString('Alice')) {
        throw StateError('unexpected result: user.name');
      }

      // dataclasses is supplied by the interpreter. type is a Python builtin.
      final shape = await session.feedRun(
        '''
import dataclasses
[type(user).__name__, dataclasses.is_dataclass(user), user.age]
''',
        inputs: {'user': instance},
      );
      print('type, is_dataclass, age = ${shape.dartValue}');
      final (typeName, isDataclass, currentAge) = switch (shape) {
        MontyList(
          items: [
            MontyString(value: final typeName),
            MontyBool(value: final isDataclass),
            MontyInt(value: final currentAge),
          ],
        ) =>
          (typeName, isDataclass, currentAge),
        _ => throw StateError('expected [str, bool, int], got $shape'),
      };
      if (!(typeName == 'User' && isDataclass && currentAge == 30)) {
        throw StateError('unexpected result: dataclass shape');
      }

      // ── Python calls back into Dart ─────────────────────────────────────
      print('\n── calling a Dart method from Python ──');
      final age = await session.feedRun(
        'user.birthday(), user.age',
        inputs: {'user': instance},
      );
      print('user.birthday(), user.age = ${age.dartValue}');
      final (returnedAge, updatedAge) = switch (age) {
        MontyTuple(
          items: [
            MontyInt(value: final returned),
            MontyInt(value: final current),
          ],
        ) =>
          (returned, current),
        _ => throw StateError('expected (int, int), got $age'),
      };
      if (!(returnedAge == 31 && updatedAge == 31)) {
        throw StateError('unexpected result: birthday ran in Dart');
      }
      if (alice.age != 31) {
        throw StateError('unexpected result: the wrapped object changed');
      }

      // ── The class itself: constructing from the sandbox ─────────────────
      print('\n── constructing a Dart class from Python ──');
      final made = await session.feedRun(
        'User("Bob", 7).name',
        inputs: {
          'User': type,
        },
      );
      print('User("Bob", 7).name = $made');
      if (made != const MontyString('Bob')) {
        throw StateError('unexpected result: constructed in Dart');
      }

      // ── Identity survives the round trip ────────────────────────────────
      print('\n── round trip ──');
      final back = await session.feedRun(
        'user',
        inputs: {
          'user': instance,
        },
      );
      // This prints ClassInstance(User, id: <wrapper ID>), and the ID varies.
      // back.dartValue is the original alice object.
      print('user came back as $back');
      if (!identical(back, instance)) {
        throw StateError('unexpected result: the same wrapper returns');
      }
      if (!identical(back.dartValue, alice)) {
        throw StateError('unexpected result: it wraps the same Dart object');
      }
    }),
  );

  print('\nDEMO OK host_dataclasses');
}
