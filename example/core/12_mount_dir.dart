// Examples print what they show. Prerequisite comments give reading order.
// ignore_for_file: avoid_print, file_names
//
// 12: MountDir: a real host directory in the sandbox
//
// MountDir opens a host directory and maps it to a virtual path through
// upstream monty-fs. Native only: the constructor throws
// NativeMountUnavailableException on
// the web and wherever the mount library is missing. The library comes from
// the build hook's `build_worker: true` code asset or the native library build
// beside the package worker in lib/src/bin/<os>-<arch>/.
//
// Covers: MountDir's default MountMode.overlay mode, writeBytesLimit,
//         absolute virtual paths, mounts before os:, overlay discard, close().
//
// Docs: https://runyaga.github.io/dart_monty/concepts/filesystem.html#a-mount-reads-a-host-directory
// Run: dart run example/core/12_mount_dir.dart
// Output:
//   mount read: MontyString(from the host disk)
//   os answer:  MontyString(test)
//   next feed:  MontyString(from the host disk)
//   host file:  from the host disk
// The pool and session lifecycle is in docs/getting-started/dart.md. Monty
// supplies Python's built-in open function and os module, so no host module
// is registered.

import 'dart:io';

import 'package:dart_monty/dart_monty.dart';

Future<void> main() async {
  // A real directory on the host, with one file in it.
  final hostDir = await Directory.systemTemp.createTemp('mount_dir_example');
  try {
    final note = File('${hostDir.path}/note.txt');
    await note.writeAsString('from the host disk');

    final MountDir mount;
    try {
      // mode defaults to MountMode.overlay: writes live inside one feed only
      mount = MountDir(
        hostPath: hostDir.path,
        virtualPath: '/data',
        writeBytesLimit: 1000000,
      );
      // The constructor throws NativeMountUnavailableException when the
      // service is unavailable.
    } on NativeMountUnavailableException catch (e) {
      print('skipping: $e');
      return;
    }

    try {
      await Monty.withPool(
        (monty) => monty.withSession((session) async {
          // The mount handles /data paths before the os: fallback.
          // OSAccess handles os.getenv here. Use absolute virtual paths: a
          // relative one resolves against the session's working directory,
          // which the first mount supplies only before that directory is
          // established.
          final os = OSAccess(environ: {'APP_ENV': 'test'});
          // feedRun returns the value of the last expression as a MontyValue,
          // here a MontyTuple of two MontyString values.
          final result = await session.feedRun(
            '''
import os
(open('/data/note.txt').read(), os.getenv('APP_ENV'))
''',
            mount: [mount],
            os: os.call,
          );
          final (text, env) = switch (result) {
            MontyTuple(items: [final text, final env]) => (text, env),
            _ => throw StateError('expected a 2-tuple, got $result'),
          };
          print('mount read: $text');
          print('os answer:  $env');
          if (text != const MontyString('from the host disk')) {
            throw StateError('unexpected result: mount read');
          }
          if (env != const MontyString('test')) {
            throw StateError('unexpected result: os.getenv via os:');
          }

          // Overlay writes vanish when their feed ends...
          // open() returns a sandbox file handle and the feed returns the
          // byte count 12, which is discarded. Disposing the feed discards
          // the overlay.
          await session.feedRun(
            "open('/data/note.txt', 'w').write('scratch copy')",
            mount: [mount],
          );
          final after = await session.feedRun(
            "open('/data/note.txt').read()",
            mount: [mount],
          );
          print('next feed:  $after');
          if (after != text) {
            throw StateError(
              'unexpected result: overlay writes end with their feed',
            );
          }

          // ...so the host file keeps its original content.
          final hostText = await note.readAsString();
          print('host file:  ${hostText.trim()}');
          if (hostText != 'from the host disk') {
            throw StateError('unexpected result: host file untouched');
          }
        }),
      );
    } finally {
      mount.close(); // Idempotent. New feeds can no longer use the mount.
    }
  } finally {
    await hostDir.delete(recursive: true);
  }
}
