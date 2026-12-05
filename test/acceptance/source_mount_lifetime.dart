import 'dart:async';
import 'dart:typed_data';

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
  MountMode mode = MountMode.readOnly,
  int? writeBytesLimit,
  int memoryUsageLimit = 100000000,
}) {
  final mount = MountDir.fromSource(
    source: source,
    virtualPath: virtualPath,
    mode: mode,
    writeBytesLimit: writeBytesLimit,
    memoryUsageLimit: memoryUsageLimit,
  );
  addTearDown(mount.close);

  return mount;
}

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

Future<MontySnapshot> _resume(MontySnapshot snapshot) async {
  if (snapshot is! FunctionSnapshot) {
    throw StateError('the feed is not suspended on a call: $snapshot');
  }

  return snapshot.resumeAuto();
}

void sourceMountLifetime(SourceMountPool withPool) {
  for (final reason in ['closed mount', 'closed source', 'overlap']) {
    for (final operation in ['run', 'start', 'restore']) {
      test('$operation reports $reason as a typed Python ValueError', () async {
        await withPool((pool) async {
          final source = _source();
          final mount = _mount(source, virtualPath: '/data');
          final mounts = [mount];
          if (reason == 'closed mount') mount.close();
          if (reason == 'closed source') source.close();
          if (reason == 'overlap') {
            mounts.add(_mount(source, virtualPath: '/nested'));
          }
          final session = await pool();
          try {
            final result = switch (operation) {
              'run' => session.feedRun(
                '1',
                mount: mounts,
              ),
              'start' => session.feedStart(
                '1',
                mount: mounts,
              ),
              _ => session.loadSnapshot(Uint8List(0), mount: mounts),
            };
            await expectLater(
              result,
              throwsA(
                isA<MontyRuntimeError>().having(
                  (error) => error.exception.excType,
                  'Python type',
                  'ValueError',
                ),
              ),
            );
          } finally {
            await session.close();
          }
        }, maxProcesses: 1);
      }, timeout: const Timeout(Duration(seconds: 120)));
    }
  }

  test(
    'a suspended feed keeps its mount after the mount and the source close',
    () async {
      await withPool((pool) async {
        final source = _source();
        final mount = _mount(
          source,
          virtualPath: '/data',
          mode: MountMode.readWrite,
        );
        final session = await pool();
        try {
          final snapshot = await session.feedStart(
            _read('/data/hello.txt'),
            mount: [mount],
          );
          expect(snapshot, isA<FunctionSnapshot>());
          final call = snapshot as FunctionSnapshot;
          expect(call.isOsFunction, isTrue);
          expect(call.functionName, 'Path.read_text');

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
    },
    timeout: const Timeout(Duration(seconds: 120)),
  );

  test(
    'the overlay and the counters of a feed end with it',
    () async {
      await withPool((pool) async {
        final source = _source();
        final mount = _mount(
          source,
          virtualPath: '/data',
          mode: MountMode.overlay,
          writeBytesLimit: 1,
          memoryUsageLimit: 400,
        );
        final session = await pool();
        try {
          expect(
            await session.feedRun(
              'from pathlib import Path\n'
              "Path('/data/a.txt').write_text('x')\n"
              "Path('/data/a.txt').read_text()",
              mount: [mount],
            ),
            const MontyString('x'),
          );

          expect(
            await session.feedRun(
              _exists('/data/a.txt'),
              mount: [mount],
            ),
            const MontyBool(false),
          );

          expect(
            await session.feedRun(
              _write('/data/b.txt', 'y'),
              mount: [mount],
            ),
            const MontyInt(1),
          );
        } finally {
          await session.close();
        }
      }, maxProcesses: 1);
    },
    timeout: const Timeout(Duration(seconds: 120)),
  );

  test(
    'a read-write mount writes through to its source',
    () async {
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
              _write('/data/rw.txt', 'written'),
              mount: [mount],
            ),
            const MontyInt(7),
          );

          expect(
            await session.feedRun(
              _read('/data/rw.txt'),
              mount: [mount],
            ),
            const MontyString('written'),
          );

          final snapshot = source.tree();
          expect(snapshot.files.keys, contains('rw.txt'));
          expect(snapshot.files['rw.txt'], _bytes('written'));
        } finally {
          await session.close();
        }
      }, maxProcesses: 1);
    },
    timeout: const Timeout(Duration(seconds: 120)),
  );

  test(
    'two sessions see the writes of one source in order',
    () async {
      await withPool((pool) async {
        final source = _source();
        final first = _mount(
          source,
          virtualPath: '/data',
          mode: MountMode.readWrite,
        );
        final second = _mount(
          source,
          virtualPath: '/data',
          mode: MountMode.readWrite,
        );
        final checkout = pool;
        final writer = await checkout();
        final reader = await checkout();
        try {
          expect(
            await writer.feedRun(
              _write('/data/shared.txt', 'from A'),
              mount: [first],
            ),
            const MontyInt(6),
          );
          expect(
            await reader.feedRun(
              _read('/data/shared.txt'),
              mount: [second],
            ),
            const MontyString('from A'),
          );
        } finally {
          await writer.close();
          await reader.close();
        }
      }, maxProcesses: 2);
    },
    timeout: const Timeout(Duration(seconds: 120)),
  );

  test(
    'two tables over one source overlay it independently',
    () async {
      await withPool((pool) async {
        final source = _source();
        final first = _mount(
          source,
          virtualPath: '/data',
          mode: MountMode.overlay,
        );
        final second = _mount(
          source,
          virtualPath: '/data',
          mode: MountMode.overlay,
        );
        final checkout = pool;
        final writer = await checkout();
        final reader = await checkout();
        final suspended = isA<FunctionSnapshot>();
        try {
          final started = await writer.feedStart(
            'from pathlib import Path\n'
            "Path('/data/only-a.txt').write_text('a')\n"
            "Path('/data/hello.txt').read_text()",
            mount: [first],
          );
          expect(started, suspended);
          final waiting = await _resume(started);
          expect(waiting, suspended);

          expect(
            await reader.feedRun(
              _exists('/data/only-a.txt'),
              mount: [second],
            ),
            const MontyBool(false),
          );

          expect(source.tree().files.keys, isNot(contains('only-a.txt')));

          final done = await _resume(waiting);
          expect(done, isA<MontyComplete>());
          expect(
            (done as MontyComplete).output,
            const MontyString('hello world'),
          );
        } finally {
          await writer.close();
          await reader.close();
        }
      }, maxProcesses: 2);
    },
    timeout: const Timeout(Duration(seconds: 120)),
  );

  test(
    'a close during a waiting callback fails the feed and drops the answer',
    () async {
      await withPool((pool) async {
        final entered = Completer<void>();
        final release = Completer<int>();
        final observed = Completer<void>();
        final session = await pool();
        try {
          final feed = session.feedRun(
            'wait()',
            externalLookup: {
              'wait': ExternalFunction('wait', (args, kwargs) async {
                entered.complete();

                try {
                  return await release.future;
                } finally {
                  observed.complete();
                }
              }),
            },
          );
          final settled = expectLater(
            feed,
            throwsA(
              isA<StateError>().having(
                (error) => error.message,
                'message',
                'the session is finished',
              ),
            ),
          );

          await entered.future;
          await session.close();

          release.complete(7);
          await settled.catchError((Object error) {
            fail('the feed did not fail as finished: $error');
          });
          await observed.future;
        } finally {
          await session.close();
        }
      }, maxProcesses: 1);
    },
    timeout: const Timeout(Duration(seconds: 120)),
  );

  test(
    'a feed that outlasts the request timeout fails with the timeout',
    () async {
      await withPool(
        (pool) async {
          final source = _source();
          final mount = _mount(source, virtualPath: '/data');
          final session = await pool();
          try {
            const timeout =
                'monty worker killed after exceeding request '
                'timeout of 500ms';
            await expectLater(
              session.feedRun(
                'total = 0\nfor i in range(100000000):\n'
                '    total = total + i\ntotal',
                mount: [mount],
              ),
              throwsA(
                isA<MontyCrashedError>().having(
                  (error) => error.toString(),
                  'message',
                  timeout,
                ),
              ),
            );

            expect(source.tree().files.keys, ['hello.txt']);
          } finally {
            await session.close();
          }
        },
        maxProcesses: 1,
        requestTimeout: const Duration(milliseconds: 500),
      );
    },
    timeout: const Timeout(Duration(seconds: 120)),
  );

  test(
    'a feed refused by a closed source leaves the first source usable',
    () async {
      await withPool((pool) async {
        final first = _source();
        final second = DirectorySource.memory(
          files: {'other.txt': _bytes('other')},
        );
        final firstMount = _mount(first, virtualPath: '/first');
        final secondMount = _mount(second, virtualPath: '/data');
        second.close();
        final session = await pool();
        try {
          await expectLater(
            session.feedRun(
              '1 + 1',
              mount: [firstMount, secondMount],
            ),
            throwsA(_closedMount('/data')),
          );

          final snapshot = first.tree();
          expect(snapshot.files.keys, ['hello.txt']);
          expect(snapshot.files['hello.txt'], _bytes('hello world'));

          expect(
            await session.feedRun(
              _read('/first/hello.txt'),
              mount: [firstMount],
            ),
            const MontyString('hello world'),
          );
        } finally {
          await session.close();
        }
      }, maxProcesses: 1);
    },
    timeout: const Timeout(Duration(seconds: 120)),
  );
}
