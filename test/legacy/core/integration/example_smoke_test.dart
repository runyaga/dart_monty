@Tags(['integration', 'example'])
@TestOn('vm')
library;

import 'dart:io';

import 'package:test/test.dart';

// Browser-only examples run under a browser runner, not on the VM.
const _browserOnly = {
  'example/core/13_browser_mounts.dart',
  'example/core/19_browser_directory_source.dart',
};

// These examples have behavioural tests in integration/demos.
const _dedicated = {
  'example/core/10_dataclasses.dart',
  'example/core/15_host_module.dart',
  'example/core/16_step_debugger.dart',
  'example/core/17_restore_limits.dart',
  'example/core/18_durable_agent.dart',
  'example/core/20_host_dataclasses.dart',
};

void main() {
  final examples = [
    for (final directory in ['example', 'example/core', 'example/native/bin'])
      ...Directory(directory)
          .listSync()
          .whereType<File>()
          .where((file) => file.path.endsWith('.dart'))
          .map((file) => file.path.replaceAll(r'\', '/'))
          .where((path) => !_dedicated.contains(path))
          .where((path) => !_browserOnly.contains(path)),
  ]..sort();

  test('the browser-only list names existing browser examples', () {
    for (final path in _browserOnly) {
      expect(File(path).existsSync(), isTrue, reason: path);
      expect(path, contains('_browser_'));
    }
  });

  group('example smoke', () {
    for (final ex in examples) {
      test(ex, () async {
        final package = ex.startsWith('example/core/')
            ? 'example/core'
            : ex.startsWith('example/native/')
            ? 'example/native'
            : 'example';
        final result = await Process.run(Platform.resolvedExecutable, [
          'run',
          ex.substring(package.length + 1),
        ], workingDirectory: package);
        expect(
          result.exitCode,
          equals(0),
          reason:
              'exit=${result.exitCode}\n'
              '--- stdout ---\n${result.stdout}\n'
              '--- stderr ---\n${result.stderr}',
        );
      }, timeout: const Timeout(Duration(minutes: 2)));
    }
  });
}
