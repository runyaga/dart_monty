import 'package:dart_monty/dart_monty.dart';
import 'package:test/test.dart';

import 'source_mount_pool.dart';

void sourceMountTerminal(SourceMountPool withPool) {
  for (final terminal in [
    'completion',
    'Python error',
    'abandoned suspension',
  ]) {
    test('$terminal discards overlay and write counter', () async {
      await withPool((pool) async {
        final source = DirectorySource.memory();
        final mount = MountDir.fromSource(
          source: source,
          virtualPath: '/data',
          writeBytesLimit: 1,
          memoryUsageLimit: 400,
        );
        addTearDown(source.close);
        addTearDown(mount.close);
        var session = await pool();
        try {
          const write =
              'from pathlib import Path\n'
              'Path("/data/a").write_text("x")\n';
          if (terminal == 'Python error') {
            await expectLater(
              session.feedRun(
                '${write}raise ValueError("stop")',
                mount: [mount],
              ),
              throwsA(isA<MontyRuntimeError>()),
            );
          } else if (terminal == 'abandoned suspension') {
            final first =
                await session.feedStart(
                      '${write}Path("/data/a").read_text()',
                      mount: [mount],
                    )
                    as FunctionSnapshot;
            expect(await first.resumeAuto(), isA<FunctionSnapshot>());
            await session.close();
            session = await pool();
          } else {
            expect(
              await session.feedRun(
                '${write}1',
                mount: [mount],
              ),
              const MontyInt(1),
            );
          }
          expect(source.tree().files, isEmpty);
          expect(
            await session.feedRun(
              'from pathlib import Path\n'
              'assert not Path("/data/a").exists()\n'
              'Path("/data/b").write_text("y")',
              mount: [mount],
            ),
            const MontyInt(1),
          );
        } finally {
          await session.close();
        }
      }, maxProcesses: 1);
    });
  }

  test('snapshot restore uses supplied mounts', () async {
    await withPool((pool) async {
      final originalSource = DirectorySource.memory(
        files: {
          'seed': [97],
        },
      );
      final restoredSource = DirectorySource.memory(
        files: {
          'seed': [98],
        },
      );
      final originalMount = MountDir.fromSource(
        source: originalSource,
        virtualPath: '/data',
      );
      final restoredMount = MountDir.fromSource(
        source: restoredSource,
        virtualPath: '/data',
      );
      addTearDown(originalSource.close);
      addTearDown(restoredSource.close);
      addTearDown(originalMount.close);
      addTearDown(restoredMount.close);
      final original = await pool();
      try {
        final pending =
            await original.feedStart(
                  'from pathlib import Path\nPath("/data/seed").read_text()',
                  mount: [originalMount],
                )
                as FunctionSnapshot;
        final dump = await pending.dump();
        final done = await pending.resumeAuto() as MontyComplete;
        expect(done.output, const MontyString('a'));
        await original.close();
        final restored = await pool();
        try {
          final loaded =
              await restored.loadSnapshot(dump, mount: [restoredMount])
                  as FunctionSnapshot;
          final resumed = await loaded.resumeAuto() as MontyComplete;
          expect(resumed.output, const MontyString('b'));
        } finally {
          await restored.close();
        }
      } finally {
        await original.close();
      }
    }, maxProcesses: 1);
  });

  test('session close abandons an overlay suspension', () async {
    await withPool((pool) async {
      final source = DirectorySource.memory();
      final mount = MountDir.fromSource(
        source: source,
        virtualPath: '/data',
        writeBytesLimit: 1,
      );
      addTearDown(source.close);
      addTearDown(mount.close);
      final session = await pool();
      try {
        final first =
            await session.feedStart(
                  'from pathlib import Path\nPath("/data/a").write_text("x")\nPath("/data/a").read_text()',
                  mount: [mount],
                )
                as FunctionSnapshot;
        final pending = await first.resumeAuto() as FunctionSnapshot;
        await session.close();
        await expectLater(pending.resumeAuto(), throwsStateError);
        final next = await pool();
        try {
          expect(
            await next.feedRun(
              'from pathlib import Path\nassert not Path("/data/a").exists()\nPath("/data/b").write_text("y")',
              mount: [mount],
            ),
            const MontyInt(1),
          );
          expect(source.tree().files, isEmpty);
        } finally {
          await next.close();
        }
      } finally {
        await session.close();
      }
    }, maxProcesses: 1);
  });
}
