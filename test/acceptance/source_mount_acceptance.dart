import 'dart:async';

import 'package:dart_monty/dart_monty.dart';
import 'package:test/test.dart';

import 'source_mount_pool.dart';

List<int> _bytes(String text) => text.codeUnits;

DirectorySource _source() {
  final source = DirectorySource.memory(
    files: {'hello.txt': _bytes('hello world')},
  );
  addTearDown(source.close);

  return source;
}

MountDir _mount(
  DirectorySource source, {
  required String virtualPath,
  MountMode mode = MountMode.overlay,
  int? writeBytesLimit,
}) {
  final mount = MountDir.fromSource(
    source: source,
    virtualPath: virtualPath,
    mode: mode,
    writeBytesLimit: writeBytesLimit,
  );
  addTearDown(mount.close);

  return mount;
}

Matcher _readOnly(String path) => isA<MontyRuntimeError>()
    .having((error) => error.exception.excType, 'type', 'PermissionError')
    .having(
      (error) => error.exception.message,
      'message',
      "[Errno 30] Read-only file system: '$path'",
    );

Matcher _writeLimit(int limit) => isA<MontyRuntimeError>()
    .having((error) => error.exception.excType, 'type', 'OSError')
    .having(
      (error) => error.exception.message,
      'message',
      'disk write limit of $limit bytes exceeded',
    );

Matcher _denied(String path) => isA<MontyRuntimeError>()
    .having((error) => error.exception.excType, 'type', 'PermissionError')
    .having(
      (error) => error.exception.message,
      'message',
      "Permission denied: '$path'",
    );

Matcher _crossDevice(String source, String destination) =>
    isA<MontyRuntimeError>()
        .having((error) => error.exception.excType, 'type', 'OSError')
        .having(
          (error) => error.exception.message,
          'message',
          "[Errno 18] Invalid cross-device link: '$source' -> '$destination'",
        );

Matcher _closedMount(String virtualPath) => isA<MontyRuntimeError>().having(
  (failure) => failure.toString(),
  'text',
  "ValueError: mount '$virtualPath' is closed",
);

String _read(String path) =>
    "from pathlib import Path\nPath('$path').read_text()";

String _write(String path, String text) =>
    "from pathlib import Path\nPath('$path').write_text('$text')";

String _exists(String path) =>
    "from pathlib import Path\nPath('$path').exists()";

final class _FallbackRecorder {
  final List<String> calls = <String>[];

  FutureOr<MontyValue> call(
    String name,
    List<MontyValue> args,
    Map<String, MontyValue> kwargs,
  ) {
    calls.add(name);
    throw const OsCallNotHandledException();
  }
}

void sourceMountAcceptance(SourceMountPool withPool) {
  test('source mounts isolate overlay feeds', () async {
    await withPool((pool) async {
      final source = _source();
      final mount = _mount(source, virtualPath: '/data');
      final session = await pool();
      try {
        expect(
          await session.feedRun(
            'from pathlib import Path\n'
            "Path('/data/scratch.txt').write_text('mine')\n"
            "Path('/data/scratch.txt').read_text()",
            mount: [mount],
          ),
          const MontyString('mine'),
        );

        expect(
          await session.feedRun(
            _exists('/data/scratch.txt'),
            mount: [mount],
          ),
          const MontyBool(false),
        );

        expect(source.tree().files.keys, ['hello.txt']);
      } finally {
        await session.close();
      }
    }, maxProcesses: 1);
  }, timeout: const Timeout(Duration(seconds: 120)));

  test('source mounts persist read-write files', () async {
    await withPool((pool) async {
      final source = _source();
      final mount = _mount(
        source,
        virtualPath: '/data',
        mode: MountMode.readWrite,
      );
      final session = await pool();
      try {
        expect(
          await session.feedRun(
            _write('/data/persisted.txt', 'kept'),
            mount: [mount],
          ),
          const MontyInt(4),
        );

        expect(
          await session.feedRun(
            _read('/data/persisted.txt'),
            mount: [mount],
          ),
          const MontyString('kept'),
        );

        final snapshot = source.tree();
        expect(snapshot.files['persisted.txt'], _bytes('kept'));
        expect(snapshot.files.keys, containsAll(<String>['hello.txt']));
      } finally {
        await session.close();
      }
    }, maxProcesses: 1);
  }, timeout: const Timeout(Duration(seconds: 120)));

  test('source mounts reject read-only mutations', () async {
    await withPool((pool) async {
      final source = _source();
      final mount = _mount(
        source,
        virtualPath: '/data',
        mode: MountMode.readOnly,
      );
      final session = await pool();
      try {
        await expectLater(
          session.feedRun(
            _write('/data/new.txt', 'x'),
            mount: [mount],
          ),
          throwsA(_readOnly('/data/new.txt')),
        );
        await expectLater(
          session.feedRun(
            "from pathlib import Path\nPath('/data/hello.txt').unlink()",
            mount: [mount],
          ),
          throwsA(_readOnly('/data/hello.txt')),
        );

        expect(source.tree().files.keys, ['hello.txt']);
      } finally {
        await session.close();
      }
    }, maxProcesses: 1);
  }, timeout: const Timeout(Duration(seconds: 120)));

  test('source mounts preserve budget failures', () async {
    await withPool((pool) async {
      final source = _source();
      final mount = _mount(
        source,
        virtualPath: '/data',
        writeBytesLimit: 11,
      );
      final session = await pool();
      try {
        expect(
          await session.feedRun(
            _write('/data/a.txt', 'hello world'),
            mount: [mount],
          ),
          const MontyInt(11),
        );

        await expectLater(
          session.feedRun(
            _write('/data/b.txt', 'hello worlds'),
            mount: [mount],
          ),
          throwsA(_writeLimit(11)),
        );

        expect(
          await session.feedRun(
            _write('/data/c.txt', 'hello world'),
            mount: [mount],
          ),
          const MontyInt(11),
        );
      } finally {
        await session.close();
      }
    }, maxProcesses: 1);
  }, timeout: const Timeout(Duration(seconds: 120)));

  test('source mounts confine routing and rename', () async {
    await withPool((pool) async {
      final source = _source();
      final mount = _mount(source, virtualPath: '/data');
      final recorder = _FallbackRecorder();
      final session = await pool();
      try {
        expect(
          await session.feedRun(
            _read('/data/hello.txt'),
            mount: [mount],
            os: recorder.call,
          ),
          const MontyString('hello world'),
        );
        expect(recorder.calls, isEmpty);

        await expectLater(
          session.feedRun(
            _read('/outside/other.txt'),
            mount: [mount],
            os: recorder.call,
          ),
          throwsA(_denied('/outside/other.txt')),
        );
        expect(recorder.calls, ['Path.read_text']);

        await expectLater(
          session.feedRun(
            'from pathlib import Path\n'
            "Path('/data/hello.txt').rename('/outside/renamed.txt')",
            mount: [mount],
            os: recorder.call,
          ),
          throwsA(_crossDevice('/data/hello.txt', '/outside/renamed.txt')),
        );
        expect(recorder.calls, ['Path.read_text']);
      } finally {
        await session.close();
      }
    }, maxProcesses: 1);
  }, timeout: const Timeout(Duration(seconds: 120)));

  test('source mounts retain admitted closed roots', () async {
    await withPool((pool) async {
      final source = _source();
      final mount = _mount(source, virtualPath: '/data');
      final session = await pool();
      try {
        final started = await session.feedStart(
          _read('/data/hello.txt'),
          mount: [mount],
        );
        expect(started, isA<FunctionSnapshot>());
        final call = started as FunctionSnapshot;
        expect(call.isOsFunction, isTrue);

        mount.close();
        source.close();

        final resumed = await call.resumeAuto();
        expect(resumed, isA<MontyComplete>());
        expect(
          (resumed as MontyComplete).output,
          const MontyString('hello world'),
        );

        await expectLater(
          session.feedRun(
            '1 + 1',
            mount: [mount],
          ),
          throwsA(_closedMount('/data')),
        );

        final other = DirectorySource.memory(
          files: {'other.txt': _bytes('other')},
        );
        addTearDown(other.close);
        final otherMount = _mount(other, virtualPath: '/other');
        expect(
          await session.feedRun(
            _read('/other/other.txt'),
            mount: [otherMount],
          ),
          const MontyString('other'),
        );
      } finally {
        await session.close();
      }
    }, maxProcesses: 1);
  }, timeout: const Timeout(Duration(seconds: 120)));
}
