// Subject: the transport refusal inside a real Python session.
// Authority: docs/specs/spec-193.md, "Wire values and errors".
@Tags(['unit', 'vm-only'])
@TestOn('vm')
library;

import 'package:dart_monty/dart_monty.dart';
import 'package:test/test.dart';

import '../support/source_mount_native_pool.dart';

/// The Python that calls the host function and reads the refusal text.
const _source = '''
from tools import pending_feature
text = None
try:
    pending_feature()
except NotImplementedError as error:
    text = str(error)
text
''';

/// The refusal text Python reads for [transport] and [feature].
String _refusalText(String transport, String feature) =>
    'Transport $transport does not yet support $feature.';

void main() {
  for (final transport in ['process', 'ffi']) {
    test(
      'the refusal reaches Python as NotImplementedError ($transport)',
      () async {
        await Monty.withPool((monty) async {
          final session = await monty.checkout(
            externalModules: {
              'tools': .module(
                ExternalModule({
                  'pending_feature': ExternalFunction('pending_feature', (
                    args,
                    kwargs,
                  ) {
                    throw TransportFeatureNotYetSupportedException(
                      backend: transport == 'process'
                          ? MontyBackend.process
                          : MontyBackend.ffi,
                      feature: 'pending-feature',
                    );
                  }),
                }),
              ),
            },
          );
          addTearDown(session.close);

          expect(
            await session.feedRun(_source),
            MontyString(_refusalText(transport, 'pending-feature')),
          );
          expect(await session.feedRun('1 + 1'), const MontyInt(2));
        });
      },
    );
  }

  for (final transport in ['process', 'ffi', 'auto', 'ffiWasm']) {
    test('a source mount reaches Python ($transport)', () async {
      final source = DirectorySource.memory(
        files: {
          'seed': [120],
        },
      );
      final mount = MountDir.fromSource(source: source, virtualPath: '/data');
      addTearDown(source.close);
      addTearDown(mount.close);
      await withSourceMountPool(
        transport,
        (pool) => pool.withSession((session) async {
          expect(
            await session.feedRun(
              'from pathlib import Path\nPath("/data/seed").read_text()',
              mount: [mount],
            ),
            const MontyString('x'),
          );
          expect(await session.feedRun('1 + 1'), const MontyInt(2));
        }),
      );
    }, tags: transport == 'ffiWasm' ? ['wasm-host'] : null);
  }
}
