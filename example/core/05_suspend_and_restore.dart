// Examples print what they show. The number in the name is the reading order.
// ignore_for_file: avoid_print, file_names
//
// 05: Suspending a feed and resuming it elsewhere
//
// A feed suspended on a host call can be dumped as bytes and resumed later,
// in another session, another worker or another process: loadSnapshot
// restores the dump into a fresh session and returns the same suspension,
// ready for its answer. A long-running workflow can park on a slow host call
// this way without holding a worker.
//
// Covers: feedStart, FunctionSnapshot.dump, MontySession.dump while
//         suspended, loadSnapshot, resume.
//
// Docs: https://runyaga.github.io/dart_monty/api/suspend-and-resume.html#release-the-worker-while-a-workflow-waits
// Run: dart run example/core/05_suspend_and_restore.dart
//
// Observed output:
// suspended on approve[MontyString(a)]
// parked: 2711 bytes
// approve(a) -> 1
// approve(bb) -> 2
// approve(ccc) -> 3
// total: MontyInt(6)
// replayed with other answers: MontyInt(3)
//
// The byte count is from one run and is not a fixed size.

import 'package:dart_monty/dart_monty.dart';

// The final `total` expression becomes MontyComplete.output.
const _workflow = '''
total = 0
for item in ["a", "bb", "ccc"]:
    total += approve(item)
total
''';

Future<void> main() async {
  await Monty.withPool((monty) async {
    // ── Start a workflow and park it on its first host call ─────────────────
    final parked = await monty.withSession((session) async {
      // approve has no definition: the call suspends for the host to answer.
      final first = switch (await session.feedStart(_workflow)) {
        final FunctionSnapshot s => s,
        final other => throw StateError('expected a host call, got $other'),
      };
      print('suspended on ${first.functionName}${first.args}');
      if (first.args.single != const MontyString('a')) {
        throw StateError('unexpected result: first call');
      }

      final bytes = await first.dump();
      print('parked: ${bytes.length} bytes');
      // The session closes here. The suspension lives on in `bytes`.
      return bytes;
    });

    // ── Resume it in a new session ──────────────────────────────────────────
    final total = await monty.withSession((session) async {
      var snapshot = await session.loadSnapshot(parked);
      while (snapshot is! MontyComplete) {
        switch (snapshot) {
          case FunctionSnapshot(:final args):
            final item = switch (args) {
              [MontyString(:final value)] => value,
              _ => throw StateError('expected one string, got $args'),
            };
            print('approve($item) -> ${item.length}');
            snapshot = await snapshot.resume(
              ExternalReturnValue(MontyInt(item.length)),
            );
          case NameLookupSnapshot() || FutureSnapshot():
            throw StateError('unexpected suspension: $snapshot');
          case MontyComplete():
            break;
        }
      }

      return snapshot.output;
    });
    print('total: $total');
    if (total != const MontyInt(6)) {
      throw StateError('unexpected result: total');
    }

    // ── Dump the session itself while it waits ─────────────────────────────
    await monty.withSession((session) async {
      final waiting = switch (await session.feedStart(_workflow)) {
        final FunctionSnapshot s => s,
        final other => throw StateError('expected a host call, got $other'),
      };
      final whole = await session.dump();
      // `whole` preserves this suspension independently of later answers here.
      // Answer here with an arbitrary value for the first item.
      const originalFirstAnswer = MontyInt(100);
      final ahead = await waiting.resume(
        const ExternalReturnValue(originalFirstAnswer),
      );
      if (ahead is! FunctionSnapshot) {
        throw StateError('unexpected result: second call');
      }

      // This checkout needs a second worker while the outer session is open.
      // Restore the same moment elsewhere and return 1 for each of the 3 items.
      const replayPerItemAnswer = MontyInt(1);
      final replay = await monty.withSession((other) async {
        var snapshot = await other.loadSnapshot(whole);
        while (snapshot is! MontyComplete) {
          switch (snapshot) {
            case FunctionSnapshot():
              snapshot = await snapshot.resume(
                const ExternalReturnValue(replayPerItemAnswer),
              );
            case NameLookupSnapshot() || FutureSnapshot():
              throw StateError('unexpected suspension: $snapshot');
            case MontyComplete():
              break;
          }
        }

        return snapshot.output;
      });
      print('replayed with other answers: $replay');
      if (replay != const MontyInt(3)) {
        throw StateError('unexpected result: replay');
      }
      // Closing this session discards its unanswered second call.
      // The separately restored replay has already completed.
    });
  }, maxProcesses: 2);
}
