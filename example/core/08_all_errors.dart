// Examples print what they show. The number in the name is the reading order.
// ignore_for_file: avoid_print, file_names
//
// 08: Errors
//
// Every failure of the sandbox is a MontyError, a sealed class:
//
//  MontyError (sealed)
//   ├── MontySyntaxError : the code did not parse. Nothing ran
//   ├── MontyRuntimeError: Python raised an exception the code did not
//   │                       catch (resource limits arrive this way too)
//   ├── MontyTypingError : a type-checking session rejected the code
//   └── MontyCrashedError: the worker is gone, and the session with it
//
// Ordinary Python errors leave a healthy session usable. A worker memory
// kill raises MontyRuntimeError with MemoryError and ends the session.
// Every MontyError carries `exception` (a MontyExceptionValue). For a
// MontyTypingError it is an empty TypeError placeholder. Syntax and runtime
// errors carry traceback Frames and render with display([format]).
// MontyTypingError renders its diagnostics with display().
//
// Covers: the four MontyError subtypes, exception, traceback, Frame,
//         display formats, timedOut, exitStatus, an exhaustive switch.
//
// Docs: https://runyaga.github.io/dart_monty/api/errors.html#catch-and-format-python-errors
// Setup: https://runyaga.github.io/dart_monty/getting-started/dart.html
// Run: dart run example/core/08_all_errors.dart

import 'package:dart_monty/dart_monty.dart';

Future<void> main() async {
  await Monty.withPool((pool) async {
    await pool.withSession(_syntaxError);
    await pool.withSession(_runtimeError);
    await pool.withSession(
      _typingError,
      typeCheck: true,
    );
  });
  await _crashedError();
}

// ── MontySyntaxError ─────────────────────────────────────────────────────────
Future<void> _syntaxError(MontySession session) async {
  print('\n── MontySyntaxError ──');
  try {
    await session.feedRun(
      '''
def f(:
    pass
''',
    );
    throw StateError('expected MontySyntaxError');
  } on MontySyntaxError catch (error) {
    print(_describe(error));
    print(error.display(.typeMsg));
    if (await session.feedRun('1 + 1') != const MontyInt(2)) {
      throw StateError('unexpected result: survives syntax');
    }
  }
}

// ── MontyRuntimeError ────────────────────────────────────────────────────────
Future<void> _runtimeError(MontySession session) async {
  print('\n── MontyRuntimeError ──');
  await session.feedRun('''
def parse(text):
    return int(text)

def load(rows):
    return [parse(r) for r in rows]
''');
  try {
    await session.feedRun('load(["1", "two"])');
    throw StateError('expected MontyRuntimeError');
  } on MontyRuntimeError catch (runtime) {
    print(_describe(runtime));
    // Three frames: the calling feed, load, then parse. The list
    // comprehension adds no frame.
    print('frames, outermost first:');
    for (final frame in runtime.traceback) {
      final source = frame.sourceLine?.trim();
      print(
        '  ${frame.filename}:${frame.line}:${frame.column} '
        'in ${frame.functionName}${source == null ? '' : ': $source'}',
      );
    }
    if (runtime.exception.excType != 'ValueError') {
      throw StateError('unexpected result: excType');
    }
    if (runtime.traceback.length < 3) {
      throw StateError('unexpected result: traceback depth');
    }
    print('msg: ${runtime.display(.msg)}');
    print('--- display() ---\n${runtime.display()}');
  }

  // The session survives: earlier definitions are still there.
  if (!(await session.feedRun('load(["4", "5"])') ==
      MontyValue.fromDart([4, 5]))) {
    throw StateError('unexpected result: session survives');
  }
}

// ── MontyTypingError ─────────────────────────────────────────────────────────
Future<void> _typingError(MontySession session) async {
  print('\n── MontyTypingError ──');
  try {
    await session.feedRun('x: int = "not an int"');
    throw StateError('expected MontyTypingError');
  } on MontyTypingError catch (typing) {
    print(_describe(typing));
    if (typing.display() != typing.toString()) {
      throw StateError('unexpected result: typing display');
    }
    if (!(await session.feedRun('''
x: int = 1
x
''') ==
        const MontyInt(1))) {
      throw StateError('unexpected result: survives typing');
    }
  }
}

// ── MontyCrashedError ────────────────────────────────────────────────────────
// This pool has no interpreter feed-duration limit. A turn that outlives its
// requestTimeout has its worker killed: timedOut=true and exitStatus=null.
Future<void> _crashedError() async {
  print('\n── MontyCrashedError ──');
  await Monty.withPool(
    (pool) => pool.withSession((session) async {
      try {
        await session.feedRun(
          '''
while True:
    pass
''',
        );
        throw StateError('expected MontyCrashedError');
      } on MontyCrashedError catch (crashed) {
        print(_describe(crashed));
        print('timedOut=${crashed.timedOut} exitStatus=${crashed.exitStatus}');
        if (!crashed.timedOut) {
          throw StateError('unexpected result: timedOut');
        }
      }
    }),
    requestTimeout: const Duration(milliseconds: 500),
  );
}

/// What a supervisor might do with each kind of failure.
String _describe(MontyError error) => switch (error) {
  MontySyntaxError() => 'fix the code: $error',
  MontyRuntimeError() => 'the code raised: $error',
  MontyTypingError() => 'the type check failed:\n$error',
  MontyCrashedError() => 'restart the work: $error',
};
