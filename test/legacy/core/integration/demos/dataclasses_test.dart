@Tags(['integration', 'example'])
@TestOn('vm')
library;

import 'dart:io';

import 'package:test/test.dart';

void main() {
  test(
    'sandbox dataclasses expose attributes and hydrate Dart objects',
    () async {
      final result = await Process.run(Platform.resolvedExecutable, [
        'run',
        '10_dataclasses.dart',
      ], workingDirectory: 'example/core');
      final diagnostics = '${result.stdout}\n${result.stderr}';
      expect(result.exitCode, 0, reason: diagnostics);
      final output = result.stdout as String;
      for (final line in [
        'class: User (dataclass: true)',
        '  name = MontyString(Alice)',
        '  age = MontyInt(30)',
        '  active = MontyBool(true)',
        'User(Bob, 41)',
        'Order(#7, 19.5)',
        'User(Cy, 25)',
      ]) {
        expect(output, contains(line), reason: diagnostics);
      }
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
