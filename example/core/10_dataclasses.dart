// Examples print what they show. The number in the name is the reading order.
// ignore_for_file: avoid_print, file_names
//
// 10: Class instances from the sandbox
//
// An instance of a class defined in the sandbox, such as a @dataclass,
// reaches Dart as a MontyClassProxy: its class (name, id, whether it is a
// dataclass) and its attributes as MontyValues. Dart reads the attributes
// directly, or builds its own objects from them. A registry keyed by class
// name handles several classes.
//
// Covers: MontyClassProxy (classType, id, attrs),
//         MontyClassTypeProxy (name, isDataclass), hydrating Dart objects.
//
// feedRun returns the value of the last expression as a MontyValue, or
// MontyNone() when the code ends in a statement, such as the class
// definitions below. The interpreter provides the dataclasses module, so no
// host function registration is needed.
//
// Setup: https://runyaga.github.io/dart_monty/getting-started/dart.html
// Docs: https://runyaga.github.io/dart_monty/concepts/host-objects.html#read-python-class-instances
// Run: dart run example/core/10_dataclasses.dart

import 'package:dart_monty/dart_monty.dart';

// ── Dart classes the example builds from sandbox instances ───────────────────
final class User {
  const User(this.name, this.age);
  final String name;
  final int age;
  @override
  String toString() => 'User($name, $age)';
}

final class Order {
  const Order(this.id, this.total);
  final int id;
  final double total;
  @override
  String toString() => 'Order(#$id, $total)';
}

// User hydration selects name and age and drops active. Dispatch uses the
// class name. Unlike the values page, _hydrate does not require
// classType.isDataclass.
/// Builds a Dart object from a sandbox instance, by class name.
final Map<String, Object Function(Map<String, MontyValue> attrs)> _registry = {
  'User': (attrs) => switch (attrs) {
    {
      'name': MontyString(value: final name),
      'age': MontyInt(value: final age),
    } =>
      User(name, age),
    _ => throw StateError('malformed User attributes: $attrs'),
  },
  'Order': (attrs) => switch (attrs) {
    {
      'id': MontyInt(value: final id),
      'total': MontyFloat(value: final total),
    } =>
      Order(id, total),
    _ => throw StateError('malformed Order attributes: $attrs'),
  },
};

Object _hydrate(MontyValue value) => switch (value) {
  MontyClassProxy(:final classType, :final attrs) =>
    switch (_registry[classType.name]) {
      final build? => build(attrs),
      null => throw StateError('no Dart class for ${classType.name}'),
    },
  _ => throw ArgumentError.value(value, 'value', 'not a class instance'),
};

Future<void> main() async {
  await Monty.withPool(
    (monty) => monty.withSession((session) async {
      // Imports and definitions remain available to later feeds in the
      // same session.
      await session.feedRun('''
from dataclasses import dataclass

@dataclass
class User:
    name: str
    age: int
    active: bool = True

@dataclass
class Order:
    id: int
    total: float
''');

      // ── Reading attributes directly ───────────────────────────────────────
      print('\n── reading attributes ──');
      final user = switch (await session.feedRun('User("Alice", 30)')) {
        final MontyClassProxy proxy => proxy,
        final other => throw StateError(
          'expected a class instance, got $other',
        ),
      };
      print(
        'class: ${user.classType.name} '
        '(dataclass: ${user.classType.isDataclass})',
      );
      // The instance ID is a generated UUID v4 that varies by run. It is
      // separate from user.classType.id.
      print('instance id: ${user.id}');
      // Direct printing shows wrappers, for example name = MontyString(Alice).
      for (final MapEntry(:key, :value) in user.attrs.entries) {
        print('  $key = $value');
      }
      if (!user.classType.isDataclass) {
        throw StateError('unexpected result: isDataclass');
      }
      if (user.attrs['active'] != const MontyBool(true)) {
        throw StateError('unexpected result: default field');
      }

      // ── Building Dart objects ─────────────────────────────────────────────
      print('\n── hydrating ──');
      final mixed = switch (await session.feedRun(
        '[User("Bob", 41), Order(7, 19.5), User("Cy", 25)]',
      )) {
        MontyList(:final items) => items,
        final other => throw StateError('expected a list, got $other'),
      };
      final objects = mixed.map(_hydrate).toList();
      print(objects.join('\n'));
      if (objects.whereType<User>().length != 2) {
        throw StateError('unexpected result: two users');
      }
      if (objects.whereType<Order>().single.total != 19.5) {
        throw StateError('unexpected result: order total');
      }
    }),
  );
}
