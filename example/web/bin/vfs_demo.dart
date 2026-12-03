// Standalone browser demo entrypoint.
// ignore_for_file: avoid_print
/// Multi-File VFS Script Runner & Plugin OS Demo.
///
/// Exposes `window.VfsDemo` (`run`, `mountFile`, `clearMounts`, `readFile`).
/// Supports:
/// - In-memory VFS (`OSAccess` + `MemoryFile`) with live OS call logging
/// - `vfs_runner.run("/sandbox/scripts/...", ...)` running `.py` files from
///   the VFS inside isolated child `MontySession`s with tighter resource limits
/// - Lazy `import plugins.<name>` module factories automatically built from
///   `/sandbox/plugins/*.py` files in the VFS
library;

import 'dart:convert';
import 'dart:js_interop';

import 'package:dart_monty/dart_monty.dart';
import 'package:web_example/demo_bridge.dart';
import 'package:web_example/demo_pool.dart';
import 'package:web_example/demo_ready.dart';
import 'package:web_example/demo_vfs.dart';

@JS('window._onOsCall')
external void _jsOnOsCall(JSString jsonPayload);

@JS('window._onReady')
external void _jsOnReady();

@JS('window._onFilesChanged')
external void _jsOnFilesChanged(JSString filesJson);

Monty? _pool;
OSAccess _vfs = OSAccess();
OsHandler _fs = _vfs.call;
final List<Map<String, Object?>> _osCallLog = <Map<String, Object?>>[];
final Map<String, String> _stagedFiles = <String, String>{};

const _childLimits = ResourceLimits(
  maxFeedDuration: Duration(seconds: 2),
  maxMemory: 8 * 1024 * 1024,
  maxRecursionDepth: 120,
);

void _recordEvent(String op, List<String> args, String result, int durationMs) {
  final entry = <String, Object?>{
    'op': op,
    'args': args,
    'result': result,
    'durationMs': durationMs,
  };
  _osCallLog.add(entry);
  try {
    _jsOnOsCall(jsonEncode(entry).toJS);
  } on Object catch (_) {
    // Headless mode may omit _onOsCall.
  }
}

Future<Object?> _loggedOsCall(
  String op,
  List<MontyValue> args,
  Map<String, MontyValue> kwargs,
) async {
  final sw = Stopwatch()..start();
  final result = await _fs(op, args, kwargs);
  sw.stop();
  _recordEvent(
    op,
    args.map((a) => '${a.dartValue}').toList(),
    _summarize(result is MontyValue ? result.dartValue : result),
    sw.elapsedMilliseconds,
  );

  return result;
}

String _summarize(Object? value) {
  if (value == null) return 'null';
  final text = value.toString();

  return text.length > 80 ? '${text.substring(0, 77)}...' : text;
}

final ExternalModule _toolsModule = ExternalModule({
  'add': MontyHostFunction('add', (args, _) {
    if (args case [final MontyInt left, final MontyInt right]) {
      return MontyInt(left.value + right.value);
    }

    throw const ExternalException('TypeError', 'add() takes two integers');
  }),
});

Future<String> _readVfsText(String path) async {
  final raw = await _vfs.call('Path.read_text', [MontyPath(path)], const {});
  if (raw is MontyString) return raw.value;
  throw ExternalException('FileNotFoundError', 'Cannot read $path');
}

Future<MontyValue> _runChildScript(
  String path,
  Map<String, MontyValue> inputs,
) async {
  final pool = _pool;
  if (pool == null) {
    throw const ExternalException('RuntimeError', 'Worker pool unavailable');
  }
  final source = await _readVfsText(path);
  final sw = Stopwatch()..start();
  try {
    final value = await pool.withSession(
      limits: _childLimits,
      (child) => child.feedRun(source, inputs: inputs, os: _loggedOsCall),
    );
    sw.stop();
    _recordEvent(
      'CHILD_RUN',
      [path],
      _summarize(value.dartValue),
      sw.elapsedMilliseconds,
    );

    return value;
  } on MontyError catch (error) {
    sw.stop();
    final exc = error.exception;
    final msg = exc.message ?? '';
    _recordEvent(
      'CHILD_ERR',
      [path],
      '${exc.excType}: $msg',
      sw.elapsedMilliseconds,
    );
    throw ExternalException(exc.excType, '[$path] $msg');
  }
}

final ExternalModule _runnerModule = ExternalModule({
  'run': MontyHostFunction('run', (args, kwargs) async {
    if (args case [final MontyString scriptPath]) {
      return _runChildScript(scriptPath.value, kwargs);
    }
    throw const ExternalException(
      'TypeError',
      'vfs_runner.run(path, **inputs) expects a path string',
    );
  }),
});

Future<ExternalModule> _buildPluginsModule() async {
  final entries = await _listDir('/sandbox/plugins');
  final submodules = <String, Object?>{};
  for (final entry in entries) {
    if (!entry.endsWith('.py')) continue;
    final slash = entry.lastIndexOf('/');
    final base = slash >= 0 ? entry.substring(slash + 1) : entry;
    final name = base.substring(0, base.length - 3);
    if (!RegExp(r'^[A-Za-z][A-Za-z0-9_]*$').hasMatch(name)) continue;
    submodules[name] = ExternalModule({
      'PATH': entry,
      'run': MontyHostFunction('run', (args, kwargs) {
        final inputs = <String, MontyValue>{
          ...kwargs,
          if (args case [final first, ...]) 'data': first,
        };

        return _runChildScript(entry, inputs);
      }),
    });
  }

  return ExternalModule(submodules);
}

Future<({Object? value, String? error})> _runWithVfs(String code) async {
  _osCallLog.clear();
  _vfs = await createDemoVfs(_stagedFiles);
  _fs = _vfs.call;
  final pool = _pool;
  if (pool == null) return (value: null, error: 'Pool is not started');

  try {
    final value = await pool.withSession(
      (session) => session.feedRun(code, os: _loggedOsCall),
      externalModules: {
        'tools': _toolsModule,
        'vfs_runner': _runnerModule,
        'plugins': _buildPluginsModule,
      },
    );

    return (value: jsonSafeValue(value), error: null);
  } on MontyError catch (error) {
    return (value: null, error: formatDemoError(error));
  }
}

Future<void> _writeVfsFile(String path, String content) async {
  final parent = path.substring(0, path.lastIndexOf('/'));
  await _vfs.call(
    'Path.mkdir',
    [MontyPath(parent.isEmpty ? '/' : parent)],
    const {'parents': MontyBool(true), 'exist_ok': MontyBool(true)},
  );
  await _vfs.call(
    'Path.write_text',
    [MontyPath(path), MontyString(content)],
    const {},
  );
}

Future<void> _mountFile(String path, String content) async {
  _stagedFiles[path] = content;
  await _writeVfsFile(path, content);
  final files = await _collectFiles();
  try {
    _jsOnFilesChanged(jsonEncode(files).toJS);
  } on Object catch (_) {}
}

void _clearMounts() {
  _stagedFiles.clear();
}

Future<Map<String, Object?>> _apiReadFile(String path) async {
  try {
    final text = await _readVfsText(path);

    return {'ok': true, 'path': path, 'content': text};
  } on Object catch (_) {
    final staged = _stagedFiles[path];
    if (staged != null) return {'ok': true, 'path': path, 'content': staged};

    return {'ok': false, 'error': 'Cannot read $path'};
  }
}

Future<Map<String, Object?>> _apiRun(String code) async {
  final result = await _runWithVfs(code);
  final files = await _collectFiles();

  return {
    'ok': result.error == null,
    if (result.value != null) 'value': result.value,
    if (result.error != null) 'error': result.error,
    'osCallLog': _osCallLog,
    'files': files,
  };
}

Future<Map<String, Object?>> _describeVfsFile(String entry) async {
  final raw = await _vfs.call('Path.read_bytes', [MontyPath(entry)], const {});
  final bytes = (raw as MontyBytes).value;
  String? text;
  try {
    text = utf8.decode(bytes);
  } on FormatException {
    text = null;
  }
  final preview = text == null
      ? '<binary ${bytes.length}B>'
      : _truncatePreview(text);

  return {
    'path': entry,
    'type': 'file',
    'size': bytes.length,
    'preview': preview,
  };
}

String _truncatePreview(String text) =>
    text.length > 200 ? '${text.substring(0, 197)}...' : text;

Future<void> _walkDir(
  String dirPath,
  List<Map<String, Object?>> files,
) async {
  final entries = await _listDir(dirPath);
  for (final entry in entries) {
    final isFile = await _vfs.call(
      'Path.is_file',
      [MontyPath(entry)],
      const {},
    );
    if (isFile == const MontyBool(true)) {
      files.add(await _describeVfsFile(entry));
    } else {
      files.add({'path': entry, 'type': 'dir'});
      await _walkDir(entry, files);
    }
  }
}

Future<List<Map<String, Object?>>> _collectFiles() async {
  final files = <Map<String, Object?>>[];
  try {
    await _walkDir('/sandbox', files);
  } on Object catch (_) {}

  return files;
}

Future<List<String>> _listDir(String path) async {
  try {
    final result = await _fs('Path.iterdir', [MontyPath(path)], const {});
    if (result is MontyList) {
      return [
        for (final entry in result.items)
          if (entry is MontyPath) entry.value else '${entry.dartValue}',
      ];
    }

    return const [];
  } on Object catch (_) {
    return const [];
  }
}

Future<void> main() async {
  exposeDemoApi('VfsDemo', {
    'run': asyncJsonAction1(_apiRun),
    'mountFile': ((JSString path, JSString content) => _mountFile(
      path.toDart,
      content.toDart,
    ).toJS).toJS,
    'clearMounts': _clearMounts.toJS,
    'readFile': asyncJsonAction1(_apiReadFile),
  });

  try {
    _pool = await startDemoPool(maxProcesses: 3);
  } on Object catch (error) {
    print('VFS_DEMO_ERROR: worker start failed: $error');
    montyDemoFailed('vfs_demo', 'Monty.start failed: $error');

    return;
  }

  print('VFS Demo ready');
  montyDemoReady('vfs_demo');
  try {
    _jsOnReady();
  } on Object catch (_) {}
}
