// Subject: public API compilation. Authority: approved export inventory.
@TestOn('vm')
@Timeout(Duration(minutes: 10))
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import 'package:test/test.dart';

import 'surface_inventory.dart';

Future<ProcessResult> _compile(File source, Directory temp, String compiler) =>
    Process.run(
      Platform.resolvedExecutable,
      [
        '--suppress-analytics',
        'compile',
        compiler,
        // The scratch source sits outside the package, so name its config.
        '--packages=${Isolate.packageConfigSync!.toFilePath()}',
        source.path,
        '-o',
        p.join(temp.path, 'output.${compiler == "kernel" ? "dill" : compiler}'),
      ],
      environment: {'CI': 'true'},
    );

String _diagnosticPath(String path) {
  if (!Platform.isWindows) return path;
  final drivePath = path.replaceFirst(RegExp('^/(?=[a-zA-Z]:)'), '');

  return p.normalize(drivePath).toLowerCase();
}

void main() {
  late Directory temp;
  setUp(() => temp = Directory.systemTemp.createTempSync('dm-surface-'));
  tearDown(() => temp.deleteSync(recursive: true));

  for (final compiler in ['kernel', 'js', 'wasm']) {
    test('all public API names compile with $compiler', () async {
      final names = goldenNames('dart_monty.dart');
      final references = names.map((name) => 'dm.$name');
      final source = File(p.join(temp.path, 'positive.dart'))
        ..writeAsStringSync('''
import 'package:dart_monty/dart_monty.dart' as dm;
Future<void> checkSession() => dm.Monty.withPool(
  (pool) => pool.withSession((session) async {
    final int? workerPid = session.workerPid;
    final dm.Isolation isolation = pool.isolation;
    print([workerPid, isolation]);
    print(await session.feedRun('1'));
  }),
);
void main() {
  print(checkSession);
  final dm.MontyValue none = const dm.MontyNone();
  final dm.MontyValue value = const dm.MontyInt(42);
  print([none.dartValue, value, ${references.join(', ')}]);
}
''');
      final result = await _compile(source, temp, compiler);
      expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
    });
  }

  group('removed names, members, and libraries fail to compile', () {
    setUpAll(() async {
      final controlDir = Directory.systemTemp.createTempSync('dm-control-');
      try {
        final control = File(p.join(controlDir.path, 'control.dart'))
          ..writeAsStringSync('''
import 'package:dart_monty/dart_monty.dart';
void main() { final MontyValue value = const MontyNone(); print(value); }
''');
        final positive = await _compile(control, controlDir, 'kernel');
        expect(
          positive.exitCode,
          0,
          reason: '${positive.stdout}${positive.stderr}',
        );
      } finally {
        controlDir.deleteSync(recursive: true);
      }
    });

    final cases =
        jsonDecode(
              File(
                'test/unit/surface/negative_cases.json',
              ).readAsStringSync(),
            )
            as List<dynamic>;
    for (final entry in cases.cast<Map<String, dynamic>>()) {
      test('rejects ${entry['id']}', () async {
        final source = File(p.join(temp.path, "${entry['id']}.dart"))
          ..writeAsStringSync('''
import 'package:dart_monty/dart_monty.dart';
${entry['imports'] ?? ''}
void main() { ${entry['body']} }
''');
        final result = await _compile(source, temp, 'kernel');
        final output = '${result.stdout}${result.stderr}';
        expect(result.exitCode, isNot(0), reason: '${entry['id']} compiled');
        final errors = const LineSplitter()
            .convert(output)
            .where(
              (line) => line.contains('Error:'),
            );
        expect(errors, isNotEmpty, reason: output);
        for (final error in errors) {
          final location = RegExp(r'^(.*):\d+:\d+: Error:').firstMatch(error);
          expect(location, isNotNull, reason: output);
          expect(
            p.equals(
              _diagnosticPath(location!.group(1)!),
              _diagnosticPath(source.path),
            ),
            isTrue,
            reason:
                'expected ${source.path}, got ${location.group(1)}\n$output',
          );
          if (error.contains('Error when reading') ||
              error.contains('Not found:')) {
            expect(entry['missing_library'], isNotNull, reason: output);
            expect(error, contains(entry['missing_library'] as String));
          }
        }
      });
    }
  });
}
