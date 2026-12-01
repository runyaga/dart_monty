import 'package:dart_monty/dart_monty.dart';
import 'package:dart_monty/src/core/host_answers.dart';
import 'package:dart_monty/src/core/proto_session.dart';
import 'package:dart_monty/src/protocol/proto/monty/v1/monty.pb.dart' as pb;
import 'package:test/test.dart';

void sourceMountDisposal(
  Future<void> Function(Future<void> Function(ProtoSession)) withInterpreter,
) {
  for (final terminal in [
    'completion',
    'Python error',
    'abandoned suspension',
  ]) {
    test('$terminal closes the retained feed table', () async {
      await withInterpreter((session) async {
        final source = DirectorySource.memory();
        final mount = MountDir.fromSource(source: source, virtualPath: '/data');
        addTearDown(source.close);
        addTearDown(mount.close);
        final request = session.prepareFeed(
          'from pathlib import Path\nPath("/data/a").write_text("x")\n'
          '${switch (terminal) {
            'Python error' => 'raise ValueError("stop")',
            'abandoned suspension' => 'print("stop")\nwait()',
            _ => 'Path("/data/a").read_text()',
          }}',
          const {},
        );
        var fallbackCalls = 0;
        final host = HostAnswers(
          mount: [mount],
          objects: session.objects,
          modules: session.modules,
          os: (name, args, kwargs) {
            fallbackCalls++;
            return const MontyString('fallback');
          },
        );
        source.close();
        mount.close();
        final result = session.drive(
          request,
          host,
          onPrint: terminal == 'abandoned suspension'
              ? (_, _) => throw StateError('abandon')
              : null,
        );
        if (terminal == 'completion') {
          expect((await result).value, const MontyString('x'));
        } else {
          await expectLater(
            result,
            throwsA(isA<MontyRuntimeError>()),
          );
        }
        expect(fallbackCalls, 0);
        await host.osCall(
          pb.OsCall(callId: 99, readText: '/data/a'),
          parentSleeps: false,
        );
        expect(fallbackCalls, 1);
        host.dispose();
        await host.osCall(
          pb.OsCall(callId: 100, readText: '/data/a'),
          parentSleeps: false,
        );
        expect(fallbackCalls, 2);
      });
    });
  }
}
