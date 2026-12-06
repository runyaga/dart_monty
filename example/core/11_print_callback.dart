// Examples print what they show. The number in the name is the reading order.
// ignore_for_file: avoid_print, file_names
//
// 11: Printed output: printCallback and the collectors
//
// Native output goes to process stdout and stderr by default. Browser output
// goes to the console. A feed's printCallback receives ordered (stream, text)
// fragments instead. Process workers can stream output during a turn.
// Browser and FFI workers buffer output until the turn completes, so a long
// uninterrupted turn cannot report live progress through this callback.
//
// CollectString and CollectStreams are ready-made callbacks that keep the
// output under a byte cap: one string, or the (stream, text) records. Both
// default to 10 MiB (10 << 20 bytes), counted as UTF-8 bytes. CollectStreams
// also charges 64 bytes per record.
//
// Covers: printCallback, CollectString, CollectStreams, maxBytes.
//
// Docs: https://runyaga.github.io/dart_monty/api/sessions.html#capture-python-output
// Run: dart run example/core/11_print_callback.dart

import 'package:dart_monty/dart_monty.dart';

Future<void> main() async {
  await Monty.withPool(
    (monty) => monty.withSession((session) async {
      // ── Default: straight to this process's stdout ────────────────────────
      print('\n── default ──');
      await session.feedRun('print("printed by Python")');

      // ── A callback ────────────────────────────────────────────────────────
      print('\n── printCallback ──');
      // A fragment may hold several lines: the worker batches printed text.
      // The stream is 'stdout' or 'stderr'. This loop shows fragments, not
      // logical lines, and their boundaries can vary. Awaiting a successful
      // feed also waits for its output callbacks.
      final fragments = <(String, String)>[];
      await session.feedRun('''
import sys
for i in range(3):
    print("line", i)
print("oops", file=sys.stderr)
''', printCallback: (stream, text) => fragments.add((stream, text)));
      for (final (stream, text) in fragments) {
        print('  $stream: ${text.trimRight().replaceAll('\n', r'\n')}');
      }
      if (!fragments.map((f) => f.$2).join().contains('line 2')) {
        throw StateError('unexpected result: stdout fragments');
      }
      if (!fragments.any((f) => f.$1 == 'stderr')) {
        throw StateError('unexpected result: stderr fragment');
      }

      // ── CollectString ─────────────────────────────────────────────────────
      print('\n── CollectString ──');
      final collector = CollectString();
      await session.feedRun(
        'print("hello"); print("world")',
        printCallback: collector.call,
      );
      // Prints CollectString(output='hello\nworld\n'), with escaped newlines.
      // snapshotOutput() holds the captured text itself, with real newlines.
      print(collector);
      if (collector.snapshotOutput() != 'hello\nworld\n') {
        throw StateError('unexpected result: CollectString');
      }

      // ── CollectStreams ────────────────────────────────────────────────────
      print('\n── CollectStreams ──');
      final streams = CollectStreams();
      await session.feedRun(
        '''
import sys
print("out")
print("err", file=sys.stderr)
''',
        printCallback: streams.call,
      );
      for (final (stream, text) in streams.snapshotOutput()) {
        print('  $stream: ${text.trimRight()}');
      }
      if (streams.snapshotOutput().length < 2) {
        throw StateError('unexpected result: CollectStreams');
      }

      // ── Collector overflow is reported as MemoryError ─────────────────────
      print('\n── maxBytes ──');
      // In the observed run, all 1100 bytes arrive in one fragment and the
      // collector refuses it whole. It prints:
      //   raised: MemoryError: memory limit exceeded: 1100 bytes > 64 bytes
      //   kept 0 characters
      // Other fragmentation can change how much earlier output is kept.
      final capped = CollectString(maxBytes: 64);
      try {
        await session.feedRun(
          '''
for i in range(100):
    print("x" * 10)
''',
          printCallback: capped.call,
        );
        throw StateError('the cap was not enforced');
      } on MontyRuntimeError catch (e) {
        print('raised: $e');
        print('kept ${capped.output.length} characters');
        if (e.exception.excType != 'MemoryError') {
          throw StateError('unexpected result: cap');
        }
      }
    }),
  );
}
