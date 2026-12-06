// Examples print what they show. The number in the name is the reading order.
// ignore_for_file: avoid_print, file_names
//
// 14: open() and file I/O
//
// Python's open() builtin, with read, write and append modes, binary mode
// and `with open(...) as f:`, goes through the same OsHandler as pathlib.
// Here OSAccess serves it. OS errors reach Python as their
// real exception classes, so scripts catch errors such as
// FileNotFoundError or IsADirectoryError by name.
//
// Covers: open() read/write/append, `with open(...)`, binary mode, typed
//         OS exceptions, the MontyFileHandle value.
//
// Docs: https://runyaga.github.io/dart_monty/api/filesystem-and-os.html#read-write-and-append
// Setup and how results print:
// https://runyaga.github.io/dart_monty/getting-started/dart.html
// Run: dart run example/core/14_file_io.dart

import 'package:dart_monty/dart_monty.dart';

Future<void> main() async {
  await Monty.withPool(
    (monty) => monty.withSession((session) async {
      await _readWriteAppend(session);
      await _withBlock(session);
      await _binary(session);
      await _typedErrors(session);
      await _fileHandleValue(session);
    }),
  );
}

// ── open(): read, write, append ──────────────────────────────────────────────
Future<void> _readWriteAppend(MontySession session) async {
  print('\n── open(): read / write / append ──');

  final poem = MemoryFile(
    '/data/poem.txt',
    const TextFileContent('roses are red\n'),
  );
  // OSAccess builds a virtual filesystem from these files and their parent
  // directories. It reads no host files. Passing os: os.call connects a feed
  // to it. Writes update the supplied MemoryFile objects, so reusing os keeps
  // their contents across feeds.
  final os = OSAccess(files: [poem]);

  // feedRun returns the value of the last expression as a MontyValue, or
  // MontyNone() when the code ends in a statement. The switch below extracts
  // the wrapped string. MontyString and MontyBytes compare by content.
  final read = await session.feedRun(
    '''
f = open("/data/poem.txt")
text = f.read()
f.close()
text
''',
    os: os.call,
  );
  final readText = switch (read) {
    MontyString(:final value) => value,
    _ => throw StateError('expected a string, got $read'),
  };
  print('read:     ${readText.trim()}');
  if (read != const MontyString('roses are red\n')) {
    throw StateError('unexpected result: read');
  }

  // 'w' truncates, then each write appends within the same handle.
  await session.feedRun(
    r'''
f = open("/data/poem.txt", "w")
f.write("violets are blue\n")
f.write("monty runs python\n")
f.close()
''',
    os: os.call,
  );
  final rewritten = switch (poem.content) {
    TextFileContent(value: final text) => text,
    final other => throw StateError('expected text content, got $other'),
  };
  print('rewrote:  ${rewritten.trim().split('\n')}');
  if (rewritten != 'violets are blue\nmonty runs python\n') {
    throw StateError('unexpected result: w');
  }

  // 'a' keeps the existing content.
  await session.feedRun(
    r'''
f = open("/data/poem.txt", "a")
f.write("and so do you\n")
f.close()
''',
    os: os.call,
  );
  final appended = switch (poem.content) {
    TextFileContent(value: final text) => text,
    final other => throw StateError('expected text content, got $other'),
  };
  print('appended: ${appended.trim().split('\n').lastOrNull}');
  if (!appended.endsWith('and so do you\n')) {
    throw StateError('unexpected result: a');
  }
}

// ── with open(...) as f: closes the file ─────────────────────────────────────
Future<void> _withBlock(MontySession session) async {
  print('\n── with open(...) as f: ──');

  final log = MemoryFile('/data/log.txt', const TextFileContent(''));
  final os = OSAccess(files: [log]);

  // write returns the number of characters written: 11, with the newline.
  final result = await session.feedRun(
    r'''
with open("/data/log.txt", "w") as f:
    n = f.write("first line\n")
    inside = f.closed
(n, inside, f.closed)
''',
    os: os.call,
  );
  final (count, inside, closed) = switch (result) {
    MontyTuple(
      items: [
        MontyInt(value: final count),
        MontyBool(value: final inside),
        MontyBool(value: final closed),
      ],
    ) =>
      (count, inside, closed),
    _ => throw StateError('expected (int, bool, bool), got $result'),
  };
  print('wrote $count chars; closed inside=$inside after=$closed');
  final logText = switch (log.content) {
    TextFileContent(value: final text) => text,
    final other => throw StateError('expected text content, got $other'),
  };
  print('file:     ${logText.trim()}');
  if (inside || !closed) {
    throw StateError('unexpected result: closed after the block');
  }
}

// ── Binary mode (rb / wb) ────────────────────────────────────────────────────
// Bytes are stored as they are, so bytes that are not UTF-8 (0xFF) survive.
Future<void> _binary(MontySession session) async {
  print('\n── binary (rb / wb) ──');

  // Opening with 'wb' replaces this text seed with empty byte content.
  final blob = MemoryFile('/data/blob.bin', const TextFileContent(''));
  final os = OSAccess(files: [blob]);

  final data = await session.feedRun(
    r'''
with open("/data/blob.bin", "wb") as f:
    f.write(b"\x00\x01\xffPNG")
with open("/data/blob.bin", "rb") as f:
    data = f.read()
data
''',
    os: os.call,
  );
  print('round trip: $data');
  final stored = switch (blob.content) {
    BytesFileContent(:final value) => value,
    TextFileContent() => throw StateError('expected byte content, got text'),
  };
  print('stored:     $stored');
  // round trip: MontyBytes(6 bytes)
  // stored:     [0, 1, 255, 80, 78, 71]
  if (data != MontyBytes(const [0, 1, 255, 80, 78, 71])) {
    throw StateError('unexpected result: binary round trip');
  }
}

// ── Typed OS exceptions ──────────────────────────────────────────────────────
Future<void> _typedErrors(MontySession session) async {
  print('\n── typed exceptions ──');

  // No files are supplied, so this filesystem holds only the root '/'.
  final os = OSAccess();

  final missing = await session.feedRun(
    '''
try:
    open("/data/missing.txt")
    out = "no error"
except FileNotFoundError as e:
    out = f"caught FileNotFoundError: {e}"
out
''',
    os: os.call,
  );
  print('missing:  ${missing.dartValue}');
  // missing:  caught FileNotFoundError: [Errno 2] No such file or directory: '/data/missing.txt'

  // Uncaught, it reaches Dart with its Python type.
  try {
    await session.feedRun(
      'open("/data/nope.txt")',
      os: os.call,
    );
    throw StateError('opening a missing file did not raise');
  } on MontyRuntimeError catch (e) {
    final type = e.exception.excType;
    print('uncaught: $type');
    if (type != 'FileNotFoundError') {
      throw StateError('unexpected result: uncaught');
    }
  }
}

// ── The MontyFileHandle value ────────────────────────────────────────────────
// Returning an open file gives a MontyFileHandle (path, mode, position).
// This is a virtual value, not a live host OS handle.
// With no mode supplied, this example returns mode=r and position=0.
Future<void> _fileHandleValue(MontySession session) async {
  print('\n── MontyFileHandle ──');

  final os = OSAccess(
    files: [MemoryFile('/data/poem.txt', const TextFileContent('hello'))],
  );

  final handle = await session.feedRun(
    'open("/data/poem.txt")',
    os: os.call,
  );
  switch (handle) {
    case MontyFileHandle(:final path, :final mode, :final position):
      print('handle:   path=$path mode=$mode position=$position');
      if (path != '/data/poem.txt') {
        throw StateError('unexpected result: handle path');
      }
    default:
      throw StateError('expected a MontyFileHandle, got $handle');
  }
}
