@Tags(['integration', 'example'])
@TestOn('vm')
library;

import 'dart:async';

import 'package:dart_monty/dart_monty.dart';
import 'package:test/test.dart';

import '../../../../../example/core/20_host_dataclasses.dart' as example;

void main() {
  test(
    'host class example reads, calls, constructs and preserves identity',
    () async {
      final lines = <String>[];
      await runZoned(
        example.main,
        zoneSpecification: ZoneSpecification(
          print: (self, parent, zone, line) => lines.add(line),
        ),
      );
      expect(
        lines,
        containsAllInOrder([
          'user.name = MontyString(Alice)',
          'type, is_dataclass, age = [User, true, 30]',
          'user.birthday(), user.age = [31, 31]',
          'User("Bob", 7).name = MontyString(Bob)',
          '\nDEMO OK host_dataclasses',
        ]),
      );
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test('a disallowed Dart method never runs', () async {
    final alice = example.User('Alice', 30);
    final type = ClassType<example.User>(
      HostClass(
        'User',
        instance: (
          fields: const {},
          properties: const {},
          methods: {
            'birthday': (user, args, kwargs) => MontyInt(user.birthday()),
          },
        ),
      ),
    );
    final instance = ClassInstance(alice, classType: type);
    await Monty.withPool(
      (pool) => pool.withSession((session) async {
        final result = await session.feedRun(
          'try:\n'
          '    user.birthday()\n'
          'except AttributeError:\n'
          '    blocked = True\n'
          'else:\n'
          '    blocked = False\n'
          'blocked',
          inputs: {'user': instance},
        );
        expect(result, const MontyBool(true));
        expect(alice.age, 30);
      }),
    );
  }, timeout: const Timeout(Duration(minutes: 2)));
}
