// Docs: https://runyaga.github.io/dart_monty/concepts/type-checking.html#type-check-feeds
// Printing to stdout is expected in an example.
// ignore_for_file: avoid_print, lines_longer_than_80_chars
/// Static type checking: a session checked out with `typeCheck: true`.
///
/// Such a session type-checks each snippet before running it. A snippet
/// the check rejects throws [MontyTypingError] and does not run.
/// `typeCheckStubs` declares names the host provides (external functions,
/// inputs) so the checker knows their types.
///
/// Setup: https://runyaga.github.io/dart_monty/getting-started/dart.html
///
/// Host calls: https://runyaga.github.io/dart_monty/concepts/host-functions.html
/// Direct-call rule: https://runyaga.github.io/dart_monty/concepts/host-functions.html#undefined-names
///
/// Run from packages/dart_monty:
///   dart run example/type_check_demo.dart
///
/// Expected stdout. Each `_check` uses a fresh session, and the rejected feeds
/// are caught as [MontyTypingError], so the example exits with code 0.
/// `main.py` is the default diagnostic script name.
///
/// ```text
/// ── Clean code ──
///   OK — no diagnostics.
///
/// ── Type error ──
///   main.py:1:10: error[invalid-assignment] Object of type `Literal["not an int"]` is not assignable to `int`
///
/// ── typeCheckStubs: declare external function shape ──
///   OK — no diagnostics.
///
/// ── typeCheckStubs mismatch: result typed as int, not str ──
///   main.py:1:15: error[invalid-assignment] Object of type `str` is not assignable to `int`
/// ```
library;

import 'dart:io';

import 'package:dart_monty/dart_monty.dart';

Future<void> main() {
  // Optional path to a worker executable, read by this example. The library
  // does not read DART_MONTY_WORKER itself. Unset or empty selects default
  // worker discovery from the cache or the package.
  final worker = switch (Platform.environment['DART_MONTY_WORKER']) {
    final path? when path.isNotEmpty => path,
    _ => null,
  };
  // withPool and withSession await their callbacks and release their
  // resources.
  return Monty.withPool(
    (monty) async {
      print('── Clean code ──');
      await _check(
        monty,
        '''
x: int = 1
y: str = "hello"
''',
      );

      print('\n── Type error ──');
      await _check(monty, 'x: int = "not an int"');

      // typeCheckStubs supplies fetch's signature to the checker. It does not
      // install a Python implementation or validate host return values. The
      // externalLookup in _check supplies the runtime callback, which must
      // match the stub.
      const fetchStub = 'def fetch(url: str) -> str: ...';

      print('\n── typeCheckStubs: declare external function shape ──');
      await _check(
        monty,
        'result: str = fetch("https://example.com")',
        stubs: fetchStub,
      );

      print('\n── typeCheckStubs mismatch: result typed as int, not str ──');
      await _check(
        monty,
        'result: int = fetch("https://example.com")',
        stubs: fetchStub,
      );
    },
    workerLocation: worker,
  );
}

/// Type-checks [code] on a fresh session. A clean snippet also runs, with
/// `fetch` answered by the host.
///
/// Each call starts with fresh Python globals. Rejected snippets do not invoke
/// host callbacks.
Future<void> _check(Monty monty, String code, {String? stubs}) =>
    monty.withSession(
      (session) async {
        try {
          await session.feedRun(
            code,
            // A direct call to the undefined name fetch suspends to this feed's
            // lookup map. Only the third snippet reaches the call.
            // args holds positional MontyValue arguments and kwargs holds
            // named arguments.
            externalLookup: {
              'fetch': ExternalFunction('fetch', (args, kwargs) {
                if (args case [MontyString()] when kwargs.isEmpty) {
                  return const MontyString('<html>');
                }
                throw const ExternalException(
                  PythonException.typeError,
                  'fetch() expects one str argument',
                );
              }),
            },
          );
          print('  OK — no diagnostics.');
        } on MontyTypingError catch (e) {
          print('  ${e.display().trim().replaceAll('\n', '\n  ')}');
        }
      },
      typeCheck: true,
      typeCheckStubs: stubs,
      typeCheckFormat: DiagnosticFormat.concise,
    );
