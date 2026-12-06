// Examples print what they show. The number in the name is the reading order.
// ignore_for_file: avoid_print, file_names
//
// 03: External functions and OS calls
//
// Python code calls back into Dart two ways:
//
//  1. externalLookup: named host functions (ExternalFunction) given to a
//     feed. Python calls them like any function. Each receives the
//     positional and keyword arguments as MontyValues and returns
//     FutureOr<Object?>. Supported Dart values convert to MontyValue, and
//     a MontyValue result passes through. A returned Future is awaited.
//     Python integers and strings arrive as MontyInt and MontyString.
//
//  2. os: an OsHandler that answers the sandbox's OS calls: pathlib,
//     os.getenv, os.environ and the like. Each call arrives with a dotted
//     name such as "Path.read_text" or "os.getenv". A synchronous
//     OsCallNotHandledException declines the call. A future rejected with
//     that exception raises TypeError. ExternalException raises a chosen
//     Python exception of that type, and str() of it is the message.
//
// A MontyValue prints as its wrapper, such as MontyInt(42) or
// MontyString(Hello), with no quotes around the string payload. dartValue
// unwraps it, and lists and tuples become Dart lists. Wrappers compare equal
// when their payloads are equal.
//
// Covers: externalLookup, ExternalException, OsHandler,
//         OsCallNotHandledException, MontyPath.
//
// Docs: https://runyaga.github.io/dart_monty/concepts/host-functions.html#validate-positional-and-keyword-arguments
// Run: dart run example/core/03_externals_and_os.dart

import 'package:dart_monty/dart_monty.dart';

Future<void> main() async {
  await Monty.withPool((monty) async {
    // Each withSession call uses its own session. Python state persists
    // within one.
    await monty.withSession(_externalFunctions);
    await monty.withSession(_osCallsVirtualFs);
    await monty.withSession(_osCallErrors);
  });
}

// ── External functions ───────────────────────────────────────────────────────
Future<void> _externalFunctions(MontySession session) async {
  print('\n── externalLookup ──');

  // feedRun returns the final expression's value. An assignment-only feed
  // returns MontyNone().
  // max and the exception classes are Python builtins.
  await session.feedRun(
    '''
result = add(3, 4)
greeting = greet(name="World")
''',
    externalLookup: {
      // Positional arguments arrive in the list.
      'add': ExternalFunction(
        'add',
        (args, _) => switch (args) {
          [MontyInt(value: final a), MontyInt(value: final b)] => MontyInt(
            a + b,
          ),
          _ => throw const ExternalException(
            PythonException.typeError,
            'add takes two integers',
          ),
        },
      ),
      // Keyword arguments arrive in the map.
      'greet': ExternalFunction(
        'greet',
        (_, kwargs) => switch (kwargs['name']) {
          MontyString(:final value) => MontyString('Hello, $value!'),
          _ => throw const ExternalException(
            PythonException.typeError,
            'greet needs a string name',
          ),
        },
      ),
    },
  );
  // result and greeting were assigned by the preceding feed.
  final result = await session.feedRun('result');
  final greeting = await session.feedRun('greeting');
  print('add(3,4) = $result');
  print('greet = $greeting');
  if (result != const MontyInt(7)) {
    throw StateError('unexpected result: add');
  }
  if (greeting != const MontyString('Hello, World!')) {
    throw StateError('unexpected result: greet');
  }

  // MontyValue.fromDart converts the Dart map and list to a Python dict
  // and list.
  // feedRun awaits this unmarked async callback, so Python calls
  // fetch_data() without await.
  // Use coroutine(...) when Python needs an awaitable. See docs/concepts/async-host-calls.md.
  await session.feedRun(
    'data = fetch_data()',
    externalLookup: {
      'fetch_data': ExternalFunction(
        'fetch_data',
        (_, _) async => MontyValue.fromDart({
          'name': 'alice',
          'scores': [98, 87, 92],
        }),
      ),
    },
  );
  final scores = await session.feedRun('max(data["scores"])');
  print('best score: $scores');
  if (scores != const MontyInt(98)) {
    throw StateError('unexpected result: scores');
  }

  // A host function raises a Python exception by throwing ExternalException.
  final caught = await session.feedRun(
    '''
try:
    lookup("missing")
    out = "no error"
except KeyError as e:
    out = "caught KeyError"
out
''',
    externalLookup: {
      'lookup': ExternalFunction(
        'lookup',
        (_, _) =>
            throw const ExternalException(PythonException.keyError, 'missing'),
      ),
    },
  );
  print('lookup: $caught');
  if (caught != const MontyString('caught KeyError')) {
    throw StateError('unexpected result: KeyError');
  }
}

// ── OS calls: a virtual filesystem ───────────────────────────────────────────
Future<void> _osCallsVirtualFs(MontySession session) async {
  print('\n── virtual filesystem ──');

  final vfs = <String, String>{
    '/data/hello.txt': 'Hello from VFS!',
    '/data/config.ini': 'debug=true\nversion=2',
  };
  // pathlib and os are Python modules the snippets below import.
  const env = {'APP_ENV': 'production', 'DEBUG': 'false'};

  // Arguments by call: Path.read_text [MontyPath(path)], Path.write_text
  // [MontyPath(path), MontyString(text)],
  // os.getenv [MontyString(key), default] with MontyNone() when the call
  // has no default.
  MontyValue os(String name, List<MontyValue> args, Map<String, MontyValue> _) {
    switch (name) {
      case 'Path.read_text':
        return switch (args) {
          [MontyPath(:final value)] => MontyString(vfs[value] ?? ''),
          _ => throw const ExternalException(
            PythonException.typeError,
            'Path.read_text takes a path',
          ),
        };
      case 'Path.write_text':
        if (args case [
          MontyPath(value: final path),
          MontyString(value: final text),
        ]) {
          vfs[path] = text;
          return MontyInt(text.length);
        }
        throw const ExternalException(
          PythonException.typeError,
          'Path.write_text takes a path and text',
        );
      case 'os.getenv':
        // The second argument is the default the call carried (`None`
        // without one): answer a missing key with it, as Python's os.getenv
        // does.
        return switch (args) {
          [MontyString(:final value), final fallback] => switch (env[value]) {
            final found? => MontyString(found),
            null => fallback,
          },
          _ => throw const ExternalException(
            PythonException.typeError,
            'os.getenv takes a key and default',
          ),
        };
      default:
        // Decline: the sandbox raises the call's own default error.
        throw const OsCallNotHandledException();
    }
  }

  final content = await session.feedRun(
    '''
import pathlib
pathlib.Path("/data/hello.txt").read_text()
''',
    os: os,
  );
  print('file content: $content');
  if (content != const MontyString('Hello from VFS!')) {
    throw StateError('unexpected result: read_text');
  }

  await session.feedRun(
    'pathlib.Path("/data/new.txt").write_text("written from Python")',
    os: os,
  );
  print('wrote to VFS: ${vfs['/data/new.txt']}');
  if (vfs['/data/new.txt'] != 'written from Python') {
    throw StateError('unexpected result: write_text');
  }

  final appEnv = await session.feedRun(
    '''
import os
os.getenv("APP_ENV")
''',
    os: os,
  );
  print('APP_ENV = $appEnv');
  if (appEnv != const MontyString('production')) {
    throw StateError('unexpected result: getenv');
  }

  // This missing key returns the explicit "unset" default.
  // Without a default, a missing key returns None.
  final missing = await session.feedRun(
    '''
import os
os.getenv("MISSING", "unset")
''',
    os: os,
  );
  print('MISSING default = $missing');
  if (missing != const MontyString('unset')) {
    throw StateError('unexpected result: getenv default');
  }

  // Joining paths needs no OS call. The result comes back to Dart as MontyPath.
  final path = switch (await session.feedRun(
    'pathlib.Path("/data") / "hello.txt"',
  )) {
    MontyPath(:final value) => value,
    final other => throw StateError('expected a MontyPath, got $other'),
  };
  print('path object: $path');
  if (path != '/data/hello.txt') {
    throw StateError('unexpected result: MontyPath');
  }
}

// ── OS call errors ───────────────────────────────────────────────────────────
Future<void> _osCallErrors(MontySession session) async {
  print('\n── os call errors ──');

  MontyValue os(String name, List<MontyValue> args, Map<String, MontyValue> _) {
    if (name == 'Path.read_text') {
      // The first argument selects the exception type. The second becomes
      // str(e) in Python.
      throw switch (args) {
        [MontyPath(:final value)] => ExternalException(
          PythonException.permissionError,
          'Permission denied: $value',
        ),
        _ => const ExternalException(
          PythonException.typeError,
          'Path.read_text takes a path',
        ),
      };
    }
    throw const OsCallNotHandledException();
  }

  final result = await session.feedRun(
    '''
import pathlib
try:
    pathlib.Path("/secret").read_text()
except PermissionError as e:
    result = f"caught: {e}"
result
''',
    os: os,
  );
  print(result.dartValue);
  if (result != const MontyString('caught: Permission denied: /secret')) {
    throw StateError('unexpected result: r');
  }

  // pathlib persists from the preceding feed, but its os handler does not.
  // With no handler here, the read is declined.
  // An uncaught Python exception reaches Dart as MontyRuntimeError, and
  // exception.excType identifies its Python type.
  try {
    await session.feedRun('pathlib.Path("/etc/passwd").read_text()');
    throw StateError('read without a handler did not raise');
  } on MontyRuntimeError catch (e) {
    // Prints: no handler: PermissionError: Permission denied: '/etc/passwd'
    print('no handler: $e');
    if (e.exception.excType != 'PermissionError') {
      throw StateError('unexpected result: declined');
    }
  }

  // The caught runtime error above leaves the session usable.
  // An async handler cannot decline: its throw rejects the future it
  // returns, and a future that fails with OsCallNotHandledException
  // raises TypeError in the sandbox instead of declining. One that
  // declines some calls and answers the rest with futures stays a plain
  // function, throwing its declines and returning futures for the rest.
  Future<MontyValue> asyncDecliner(
    String _,
    List<MontyValue> _,
    Map<String, MontyValue> _,
  ) async {
    throw const OsCallNotHandledException();
  }

  try {
    await session.feedRun(
      '''
import os
os.getenv("APP_ENV")
''',
      os: asyncDecliner,
    );
    throw StateError('an async decline did not raise');
  } on MontyRuntimeError catch (e) {
    // Prints one line: async decline: TypeError: Cannot convert
    // OsCallNotHandledException to Monty value — wrap class instances in
    // ClassInstance(...)
    print('async decline: $e');
    if (e.exception.excType != 'TypeError') {
      throw StateError('unexpected result: async decline');
    }
  }
}
