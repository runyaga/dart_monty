// Examples print what they show.
// ignore_for_file: avoid_print
//
// dart_monty: featured example
//
// Covers the five main usage patterns:
//
//  1. Pool and session: Monty.withPool, Monty.withSession, feedRun
//  2. Inputs          : feed one result into the next as a Python variable
//  3. Externals       : Dart functions Python calls, sync and async
//  4. State           : globals and functions persist in a session
//  5. VFS             : sandboxed in-memory filesystem via Python pathlib
//
// Setup: https://runyaga.github.io/dart_monty/contributor/setup.html
// Usage and errors: https://runyaga.github.io/dart_monty/getting-started/dart.html
// Values: https://runyaga.github.io/dart_monty/concepts/values.html
// Run from packages/dart_monty after preparing the checkout:
//   dart run example/core/example.dart

import 'package:dart_monty/dart_monty.dart';

Future<void> main(List<String> args) async {
  // In an AOT executable (`dart build cli`), the parent relaunches itself with
  // `--dart-monty-core-worker`. This call serves that child and then exits.
  // With ordinary application arguments, it arms this isolate and returns.
  // Setup: https://runyaga.github.io/dart_monty/reference/native-worker.html#self-relaunch
  runMontyWorkerIfChild(args);

  // A pool of worker processes. Each session holds one worker for itself.
  // Native Dart defaults to the process backend. The helpers close the
  // session and pool after their callbacks finish.
  await Monty.withPool(
    (pool) => pool.withSession((session) async {
      // ── 1. Run code ───────────────────────────────────────────────────────
      // feedRun returns the value of the last expression as a MontyValue, not
      // captured Python stdout. dartValue converts it to a Dart value, and the
      // checks below compare the wrapped values with expected ones.
      final pow = await session.feedRun('2 ** 10');
      print('2**10 = ${pow.dartValue}');
      if (pow != const MontyInt(1024)) {
        throw StateError('unexpected result: 2 ** 10');
      }

      // ── 2. Inputs: chain programs ─────────────────────────────────────────
      // A value from one run becomes a Python variable in the next. inputs
      // binds Python globals before the feed, and those bindings persist in
      // this session. Existing globals take precedence over externalLookup,
      // so avoid reusing a host-function name as an input.
      final squares = await session.feedRun('[x**2 for x in range(10)]');
      final total = await session.feedRun(
        'sum(squares)',
        inputs: {'squares': squares},
      );
      print('sum of squares 0-9 = ${total.dartValue}');
      if (total != const MontyInt(285)) {
        throw StateError('unexpected result: sum(squares)');
      }

      // ── 3. Externals ──────────────────────────────────────────────────────
      // Calling an undefined Python name directly suspends execution. feedRun
      // resolves it from this feed's externalLookup and invokes the
      // ExternalFunction with positional values and keyword arguments.
      // Each returned Future is awaited before Python resumes. Async alone
      // does not create a Python coroutine or run the calls in parallel.
      // See https://runyaga.github.io/dart_monty/concepts/host-functions.html
      final shout = await session.feedRun(
        'shout(msg)',
        inputs: {'msg': const MontyString('hello')},
        externalLookup: {
          'shout': ExternalFunction(
            'shout',
            (values, kwargs) => switch (values) {
              [MontyString(:final value)] when kwargs.isEmpty => MontyString(
                value.toUpperCase(),
              ),
              _ => throw const ExternalException(
                PythonException.typeError,
                'shout takes one string',
              ),
            },
          ),
        },
      );
      print(shout.dartValue);
      if (shout != const MontyString('HELLO')) {
        throw StateError('unexpected result: shout');
      }

      final fetched = await session.feedRun(
        'fetch(1) + fetch(2)',
        externalLookup: {
          'fetch': ExternalFunction('fetch', (values, kwargs) async {
            await Future<void>.delayed(const Duration(milliseconds: 1));

            return switch (values) {
              [MontyInt(:final value)] when kwargs.isEmpty => MontyInt(
                value * 10,
              ),
              _ => throw const ExternalException(
                PythonException.typeError,
                'fetch takes one integer',
              ),
            };
          }),
        },
      );
      print('fetch(1) + fetch(2) = ${fetched.dartValue}');
      if (fetched != const MontyInt(30)) {
        throw StateError('unexpected result: fetch');
      }

      // ── 4. State persists across feeds ────────────────────────────────────
      // These definition and assignment feeds return MontyNone, which is
      // discarded.
      await session.feedRun(
        'def fib(n): return n if n < 2 else fib(n-1) + fib(n-2)',
      );
      await session.feedRun('result = fib(10)');
      final fib = await session.feedRun('result');
      print('fib(10) = ${fib.dartValue}');
      if (fib != const MontyInt(55)) {
        throw StateError('unexpected result: fib(10)');
      }

      // ── 5. VFS: sandboxed in-memory filesystem ────────────────────────────
      // Writes update the MemoryFile instances passed in, so Dart reads
      // the text value directly after the feed without another Python call.
      final input = MemoryFile(
        '/data/input.txt',
        const TextFileContent('hello from Dart'),
      );
      final output = MemoryFile('/data/output.txt', const TextFileContent(''));
      // Monty's built-in pathlib supplies Path. For this feed, os: handler.call
      // routes its read and write calls to these MemoryFile paths. No physical
      // /data directory is needed.
      // VFS options: https://runyaga.github.io/dart_monty/api/filesystem-and-os.html
      final handler = OSAccess(files: [input, output]);
      // The final write_text call returns the 15 characters written, and that
      // feed result is discarded. The updated MemoryFile is read below.
      await session.feedRun(
        '''
from pathlib import Path
text = Path("/data/input.txt").read_text()
Path("/data/output.txt").write_text(text.upper())
''',
        os: handler.call,
      );
      final outputText = switch (output.content) {
        TextFileContent(:final value) => value,
        BytesFileContent() => throw StateError('expected text file content'),
      };
      print(outputText);
      if (outputText != 'HELLO FROM DART') {
        throw StateError('unexpected result: VFS write');
      }
    }),
  );
}
