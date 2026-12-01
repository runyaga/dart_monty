// The facade surface includes typedefs and extension names.
@TestOn('vm')
library;

import 'dart:io';

import 'package:dart_monty/dart_monty.dart' as dm;
import 'package:test/test.dart';

import '../../legacy/core/integration/worker/_host_tools.dart';
import 'surface_inventory.dart';

void main() {
  final inventory = SurfaceInventory();
  final publicApi = File('lib/dart_monty.dart').absolute.uri;
  final expected = goldenNames('dart_monty.dart');

  for (final web in [false, true]) {
    test('public API exports exact names (${web ? "browser" : "native"})', () {
      final names = inventory.exported(publicApi, web: web).keys.toSet();
      final golden = {...expected};
      expect(names, golden);
    });
  }

  test('public declarations match the export golden', () async {
    final result = await Process.run(Platform.resolvedExecutable, [
      'tool/check_export_boundary.dart',
    ]);
    expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('MontyNone is usable through the facade', () {
    const dm.MontyValue none = dm.MontyNone();
    expect(none, isA<dm.MontyNone>());
    expect(none.dartValue, isNull);
  });

  test('the package exposes three public libraries', () {
    expect(
      Directory('lib').listSync().whereType<File>().map(
        (file) => file.path.split(Platform.pathSeparator).lastOrNull!,
      ),
      unorderedEquals([
        'dart_monty.dart',
        'dart_monty_testing.dart',
        'unsafe_callback_file.dart',
      ]),
    );
  });

  test('no private core imports', () async {
    final result = await Process.run(bashExecutable, [
      'tool/check_no_core_src_imports.sh',
    ]);
    expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
  });
}
