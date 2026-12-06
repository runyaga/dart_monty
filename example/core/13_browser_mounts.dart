// The example checks source reads, overlay disposal and persistent writes.
// ignore_for_file: avoid_print, file_names
// Read 19_browser_directory_source.dart first for DirectorySource.memory
// and tree().
// Docs: https://runyaga.github.io/dart_monty/api/filesystem-and-os.html#in-memory-directory-sources
// Run: dart run example/core/13_browser_mounts.dart
// Output:
//   source: true
//   virtual path: /readonly
//   mode: MountMode.readOnly
//   read-only read: MontyString(read me)
//   overlay write: MontyBool(false)
//   read-write write: MontyString(kept)
//   source files: [data.bin, notes/answer.txt, notes/readme.txt]
//   answer.txt: kept
// The pool and session lifecycle is in docs/getting-started/dart.md. Monty
// supplies the built-in pathlib module, so no host module is registered.
// Printed values include their wrapper type, for example MontyString(...).

import 'dart:convert';

import 'package:dart_monty/dart_monty.dart';

Future<void> main() async {
  // One source with a text file, a byte file and a directory.
  final source = DirectorySource.memory(
    files: {
      'notes/readme.txt': utf8.encode('read me'),
      'data.bin': [0, 1, 2],
    },
    directories: {'scratch'},
  );
  try {
    // These mounts share one source, so each feed below receives only one.
    // Every mount closes even when a later one fails to build.
    final mounts = <MountDir>[];
    try {
      final readOnly = MountDir.fromSource(
        source: source,
        virtualPath: '/readonly',
        mode: MountMode.readOnly,
      );
      mounts.add(readOnly);
      // Omitting mode selects MountMode.overlay.
      final overlay = MountDir.fromSource(
        source: source,
        virtualPath: '/overlay',
      );
      mounts.add(overlay);
      final readWrite = MountDir.fromSource(
        source: source,
        virtualPath: '/data',
        mode: MountMode.readWrite,
      );
      mounts.add(readWrite);

      // The mount holds the source it reads.
      print('source: ${identical(readOnly.source, source)}');
      print('virtual path: ${readOnly.virtualPath}');
      print('mode: ${readOnly.mode}');
      if (!identical(readOnly.source, source)) {
        throw StateError('unexpected result: the mount holds its source');
      }

      await Monty.withPool(
        (monty) => monty.withSession((session) async {
          // A read-only mount serves the files of the source. Monty routes
          // Path filesystem calls through this feed's mounts, so no os:
          // callback is needed. feedRun returns the value of the last
          // expression as a MontyValue: a Python str is a MontyString and a
          // bool is a MontyBool.
          final text = await session.feedRun(
            '''
from pathlib import Path
Path('/readonly/notes/readme.txt').read_text()
''',
            mount: [readOnly],
          );
          print('read-only read: $text');
          if (text != const MontyString('read me')) {
            throw StateError('unexpected result: the read-only read');
          }

          // Path stays in this session's globals, so the repeated imports are
          // redundant. Each feed still receives its mount list explicitly.
          // An overlay write lives with the feed that wrote it.
          await session.feedRun(
            '''
from pathlib import Path
Path('/overlay/scratch.txt').write_text('overlay')
''',
            mount: [overlay],
          );
          final gone = await session.feedRun(
            '''
from pathlib import Path
Path('/overlay/scratch.txt').exists()
''',
            mount: [overlay],
          );
          print('overlay write: $gone');
          if (gone != const MontyBool(false)) {
            throw StateError(
              'unexpected result: the overlay ends with its feed',
            );
          }

          // A read-write write reaches the source. For an in-memory source,
          // persistence means retention in that source, not a save to disk.
          await session.feedRun(
            '''
from pathlib import Path
Path('/data/notes/answer.txt').write_text('kept')
''',
            mount: [readWrite],
          );
          final kept = await session.feedRun(
            '''
from pathlib import Path
Path('/data/notes/answer.txt').read_text()
''',
            mount: [readWrite],
          );
          print('read-write write: $kept');
          if (kept != const MontyString('kept')) {
            throw StateError('unexpected result: the read-write write stays');
          }

          // The source holds the write of the read-write mount.
          final tree = source.tree();
          print('source files: ${tree.files.keys.toList()..sort()}');
          final answerBytes = tree.files['notes/answer.txt'];
          if (answerBytes == null) {
            throw StateError('missing notes/answer.txt');
          }
          final answer = utf8.decode(answerBytes);
          print('answer.txt: $answer');
          if (answer != 'kept') {
            throw StateError('unexpected result: the source holds the write');
          }
        }),
      );
    } finally {
      for (final mount in mounts) {
        mount.close();
      }
    }
  } finally {
    source.close();
  }
}
