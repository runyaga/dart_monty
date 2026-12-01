// The example checks source reads, overlay disposal and persistent writes.
// ignore_for_file: avoid_print, file_names
// Run: dart run example/core/13_browser_mounts.dart

import 'package:dart_monty/dart_monty.dart';

Future<void> main() async {
  // One source with a text file, a byte file and a directory.
  final source = DirectorySource.memory(
    files: {
      'notes/readme.txt': 'read me'.codeUnits,
      'data.bin': [0, 1, 2],
    },
    directories: {'scratch'},
  );
  try {
    final readOnly = MountDir.fromSource(
      source: source,
      virtualPath: '/readonly',
      mode: 'read-only',
    );
    final overlay = MountDir.fromSource(
      source: source,
      virtualPath: '/overlay',
    );
    final readWrite = MountDir.fromSource(
      source: source,
      virtualPath: '/data',
      mode: 'read-write',
    );
    try {
      // The mount holds the source it reads.
      print('source: ${identical(readOnly.source, source)}');
      print('virtual path: ${readOnly.virtualPath}');
      print('mode: ${readOnly.mode}');
      _check(identical(readOnly.source, source), 'the mount holds its source');

      await Monty.withPool(
        (monty) => monty.withSession((session) async {
          // A read-only mount serves the files of the source.
          final text = await session.feedRun(
            'from pathlib import Path\n'
            "Path('/readonly/notes/readme.txt').read_text()",
            mount: [readOnly],
          );
          print('read-only read: $text');
          _check(text == const MontyString('read me'), 'the read-only read');

          // An overlay write lives with the feed that wrote it.
          await session.feedRun(
            'from pathlib import Path\n'
            "Path('/overlay/scratch.txt').write_text('overlay')",
            mount: [overlay],
          );
          final gone = await session.feedRun(
            "from pathlib import Path\nPath('/overlay/scratch.txt').exists()",
            mount: [overlay],
          );
          print('overlay write: $gone');
          _check(
            gone == const MontyBool(false),
            'the overlay ends with its feed',
          );

          // A read-write write reaches the source.
          await session.feedRun(
            'from pathlib import Path\n'
            "Path('/data/notes/answer.txt').write_text('kept')",
            mount: [readWrite],
          );
          final kept = await session.feedRun(
            "from pathlib import Path\nPath('/data/notes/answer.txt').read_text()",
            mount: [readWrite],
          );
          print('read-write write: $kept');
          _check(
            kept == const MontyString('kept'),
            'the read-write write stays',
          );

          // The source holds the write of the read-write mount.
          final tree = source.tree();
          print('source files: ${tree.files.keys.toList()..sort()}');
          print(
            'answer.txt: '
            '${String.fromCharCodes(tree.files['notes/answer.txt']!)}',
          );
          _check(
            String.fromCharCodes(tree.files['notes/answer.txt']!) == 'kept',
            'the source holds the write',
          );
        }),
      );
    } finally {
      readOnly.close();
      overlay.close();
      readWrite.close();
    }
  } finally {
    source.close();
  }
}

void _check(bool ok, String what) {
  if (!ok) throw StateError('unexpected result: $what');
}
