import 'package:dart_monty/dart_monty.dart';

/// A fresh demo filesystem with the staged files and a writable sandbox.
/// `bin/vfs_demo.dart` uses it. Callers attach the result with
/// `os: vfs.call`.
Future<OSAccess> createDemoVfs(Map<String, String> stagedFiles) async {
  final vfs = OSAccess(
    files: [
      for (final MapEntry(:key, :value) in stagedFiles.entries)
        MemoryFile(key, TextFileContent(value)),
    ],
  );
  // OSAccess creates parents of seeded files, but an empty seed has only /.
  await vfs.call(
    'Path.mkdir',
    [MontyPath('/sandbox')],
    const {'parents': MontyBool(true), 'exist_ok': MontyBool(true)},
  );

  return vfs;
}
