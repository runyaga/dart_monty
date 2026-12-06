// The example checks a directory source tree and closes the source.
// ignore_for_file: avoid_print, file_names
// Docs: https://runyaga.github.io/dart_monty/api/filesystem-and-os.html#in-memory-directory-sources
// Run: dart run example/core/19_browser_directory_source.dart
// Output:
//   files: [notes/readme.txt]
//   directories: [, notes, scratch]
//   readme: read me

import 'dart:convert';

import 'package:dart_monty/dart_monty.dart';

void main() {
  final source = DirectorySource.memory(
    files: {'notes/readme.txt': utf8.encode('read me')},
    directories: {'scratch'},
  );
  try {
    // tree() returns a copied snapshot with root-relative file paths and bytes.
    // Directories include the root '', the inferred parent 'notes' and the
    // empty 'scratch', so the listing prints as [, notes, scratch].
    // This example uses only in-memory Dart storage and starts no worker.
    final tree = source.tree();
    print('files: ${tree.files.keys.toList()..sort()}');
    print('directories: ${tree.directories.toList()..sort()}');
    final readmeBytes = tree.files['notes/readme.txt'];
    if (readmeBytes == null) {
      throw StateError('missing seeded file: notes/readme.txt');
    }
    print('readme: ${utf8.decode(readmeBytes)}');
    if (!tree.files.containsKey('notes/readme.txt')) {
      throw StateError('unexpected result: seeded file');
    }
    if (!tree.directories.contains('notes')) {
      throw StateError('unexpected result: implicit parent');
    }
    if (!tree.directories.contains('scratch')) {
      throw StateError('unexpected result: empty directory');
    }
  } finally {
    // Closing prevents later tree() calls. Returned snapshots stay usable.
    source.close();
  }
}
