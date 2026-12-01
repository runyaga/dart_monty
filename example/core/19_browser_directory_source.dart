// The example checks a directory source tree and closes the source.
// ignore_for_file: avoid_print, file_names
// Run: dart run example/core/19_browser_directory_source.dart

import 'package:dart_monty/dart_monty.dart';

void main() {
  final source = DirectorySource.memory(
    files: {'notes/readme.txt': 'read me'.codeUnits},
    directories: {'scratch'},
  );
  try {
    final tree = source.tree();
    print('files: ${tree.files.keys.toList()..sort()}');
    print('directories: ${tree.directories.toList()..sort()}');
    print(
      'readme: ${String.fromCharCodes(tree.files['notes/readme.txt']!)}',
    );
    _check(tree.files.containsKey('notes/readme.txt'), 'seeded file');
    _check(tree.directories.contains('notes'), 'implicit parent');
    _check(tree.directories.contains('scratch'), 'empty directory');
  } finally {
    source.close();
  }
}

void _check(bool ok, String what) {
  if (!ok) throw StateError('unexpected result: $what');
}
