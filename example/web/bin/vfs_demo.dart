/// Multi-File VFS Script Runner & Plugin OS Demo.
///
/// Exposes `window.VfsDemo` (`run`, `mountFile`, `clearMounts`, `readFile`).
/// `run` and `readFile` return a Promise of a JSON string. `mountFile`
/// returns a Promise with no value, and `clearMounts` returns nothing. `web/vfs.html` holds the
/// mount and run controls and the multi-file plugin workspace, and
/// `web/examples.json` holds more Python presets. After the page is ready,
/// `JSON.parse(await window.VfsDemo.run('import tools\ntools.add(2, 3)')).value`
/// is `5`. Mount text files with `await window.VfsDemo.mountFile(path, text)`
/// before running code that reads them.
///
/// Supports:
/// - In-memory VFS (`OSAccess` + `MemoryFile`) with live logging of
///   successful Python filesystem calls routed through `_loggedOsCall`.
///   Failed calls, host-module imports and direct Dart VFS operations do not
///   appear in that log. A successful child feed logs `CHILD_RUN`, and a
///   child failure caught as a `MontyError` logs `CHILD_ERR`. A source-read
///   failure happens before either.
/// - `tools.add(a, b)` host module
/// - `vfs_runner.run("/sandbox/scripts/...", ...)` running `.py` files from
///   the VFS inside isolated child `MontySession`s with tighter resource limits
/// - One lazy `plugins` module factory: its first import scans
///   `/sandbox/plugins/*.py`, keeps names that match `[A-Za-z][A-Za-z0-9_]*`
///   and caches all submodules for that session. Each `plugins.<name>.run(...)`
///   reads and executes its file in a child session.
///
/// See https://github.com/runyaga/dart_monty/blob/main/docs/api/host-modules.md for module registration and factories.
library;

import 'dart:convert';
import 'dart:js_interop';

import 'package:dart_monty/dart_monty.dart';
import 'package:web_example/demo_bridge.dart';
import 'package:web_example/demo_pool.dart';
import 'package:web_example/demo_ready.dart';
import 'package:web_example/demo_vfs.dart';

/// The page's optional hooks. Headless runs omit them.
@JS('window._onOsCall')
external JSFunction? get _jsOnOsCall;

@JS('window._onReady')
external JSFunction? get _jsOnReady;

@JS('window._onFilesChanged')
external JSFunction? get _jsOnFilesChanged;

// Children stop after 2 seconds or 8 MiB and at recursion depth 120. The
// parent checkout in `_runWithVfs` sets no limits, so its duration and memory
// are uncapped and recursion depth and suspensions default to 1000.
const _childLimits = ResourceLimits(
  maxFeedDuration: Duration(seconds: 2),
  maxMemory: 8 * 1024 * 1024,
  maxRecursionDepth: 120,
);

final _validModuleName = RegExp(r'^[A-Za-z][A-Za-z0-9_]*$');

String _summarize(Object? value) {
  if (value == null) return 'null';
  final text = value.toString();

  return text.length > 80 ? '${text.substring(0, 77)}...' : text;
}

final _toolsModule = ExternalModule({
  'add': ExternalFunction('add', (args, _) {
    if (args case [MontyInt(value: final left), MontyInt(value: final right)]) {
      return MontyInt(left + right);
    }

    throw const ExternalException(
      PythonException.typeError,
      'add() takes two integers',
    );
  }),
});

String _truncatePreview(String text) =>
    text.length > 200 ? '${text.substring(0, 197)}...' : text;

String _previewOf(List<int> bytes) {
  try {
    return _truncatePreview(utf8.decode(bytes));
  } on FormatException {
    return '<binary ${bytes.length}B>';
  }
}

/// Whether [error] reports a directory that cannot be listed because it is
/// missing or is not a directory.
bool _isNotListable(ExternalException error) =>
    error.excType == PythonException.fileNotFoundError ||
    error.excType == PythonException.notADirectoryError;

/// The demo's pool, filesystem, staged files and OS call log.
final class _VfsController {
  _VfsController(this._pool);

  final Monty _pool;
  // An `OSAccess` with no files holds only `/`. `createDemoVfs` builds the
  // filesystem of a run from the staged files. Nothing reads host files.
  OSAccess _vfs = OSAccess();
  final _osCallLog = <Map<String, Object?>>[];
  final _stagedFiles = <String, String>{};

  late final _runnerModule = ExternalModule({
    'run': ExternalFunction('run', (args, kwargs) async {
      if (args case [MontyString(value: final scriptPath)]) {
        return _runChildScript(scriptPath, kwargs);
      }
      throw const ExternalException(
        PythonException.typeError,
        'vfs_runner.run(path, **inputs) expects a path string',
      );
    }),
  });

  void _recordEvent(
    String op,
    List<String> args,
    String result,
    int durationMs,
  ) {
    final entry = <String, Object?>{
      'op': op,
      'args': args,
      'result': result,
      'durationMs': durationMs,
    };
    _osCallLog.add(entry);
    _jsOnOsCall?.callAsFunction(null, jsonEncode(entry).toJS);
  }

  Future<MontyValue> _loggedOsCall(
    String op,
    List<MontyValue> args,
    Map<String, MontyValue> kwargs,
  ) async {
    final sw = Stopwatch()..start();
    final result = await _vfs.call(op, args, kwargs);
    sw.stop();
    _recordEvent(
      op,
      args.map((a) => '${a.dartValue}').toList(),
      _summarize(result.dartValue),
      sw.elapsedMilliseconds,
    );

    return result;
  }

  Future<String> _readVfsText(String path) async {
    final raw = await _vfs.call('Path.read_text', [MontyPath(path)], const {});
    if (raw is MontyString) return raw.value;
    throw ExternalException(
      PythonException.fileNotFoundError,
      'Cannot read $path',
    );
  }

  // `inputs` supplies named Python values: keyword arguments of the runner
  // become child globals, such as `csv_path`. A child has separate Python
  // state and does not inherit the parent's host modules, so it cannot import
  // `tools`, `vfs_runner` or `plugins`. Parent and child share this VFS.
  Future<MontyValue> _runChildScript(
    String path,
    Map<String, MontyValue> inputs,
  ) async {
    final source = await _readVfsText(path);
    final sw = Stopwatch()..start();
    try {
      final value = await _pool.withSession(
        limits: _childLimits,
        // No `printCallback` is installed for parent or child feeds, so Python
        // printing goes to the platform default sink, the browser console on
        // web, and not to the returned page output.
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
      // An `ExternalException` raises a Python exception in the parent. The
      // child failure is rethrown with its type and the script path. See
      // https://github.com/runyaga/dart_monty/blob/main/docs/api/errors.md.
      throw ExternalException(
        PythonException.values.singleWhere((type) => type.name == exc.excType),
        '[$path] $msg',
      );
    }
  }

  Future<ExternalModule> _buildPluginsModule() async {
    final entries = await _listDir('/sandbox/plugins');
    final submodules = <String, Object?>{};
    for (final entry in entries) {
      if (!entry.endsWith('.py')) continue;
      final slash = entry.lastIndexOf('/');
      final base = slash >= 0 ? entry.substring(slash + 1) : entry;
      final name = base.substring(0, base.length - 3);
      if (!_validModuleName.hasMatch(name)) continue;
      submodules[name] = ExternalModule({
        'PATH': entry,
        'run': ExternalFunction('run', (args, kwargs) {
          // The first positional argument becomes the Python global `data`
          // and overrides a keyword named `data`. Further positional arguments
          // are ignored.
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

  // Each top-level run rebuilds the VFS from the staged files. Files that
  // Python creates or changes stay readable after the run and are discarded
  // when the next run rebuilds the VFS. `feedRun` returns the value of the last
  // expression as a `MontyValue`, or `MontyNone()` when the code ends in a
  // statement. `jsonSafeValue` converts it for the page.
  Future<({Object? value, String? error})> _runWithVfs(String code) async {
    _osCallLog.clear();
    _vfs = await createDemoVfs(_stagedFiles);

    try {
      // `withSession` supplies a separate Python session and closes it when
      // the callback finishes. The parent keeps one worker while a child checks
      // out another.
      final value = await _pool.withSession(
        (session) => session.feedRun(code, os: _loggedOsCall),
        externalModules: {
          'tools': .module(_toolsModule),
          'vfs_runner': .module(_runnerModule),
          'plugins': .factory(_buildPluginsModule),
        },
      );

      return (value: jsonSafeValue(value), error: null);
    } on MontyError catch (error) {
      return (value: null, error: formatDemoError(error));
    }
  }

  Future<void> _writeVfsFile(String path, String content) async {
    final slash = path.lastIndexOf('/');
    final parent = slash > 0 ? path.substring(0, slash) : '/';
    await _vfs.call(
      'Path.mkdir',
      [MontyPath(parent)],
      const {'parents': MontyBool(true), 'exist_ok': MontyBool(true)},
    );
    await _vfs.call('Path.write_text', [
      MontyPath(path),
      MontyString(content),
    ], const {});
  }

  Future<void> mountFile(String path, String content) async {
    _stagedFiles[path] = content;
    await _writeVfsFile(path, content);
    final files = await _collectFiles();
    _jsOnFilesChanged?.callAsFunction(null, jsonEncode(files).toJS);
  }

  // Clears the staged files for the next run. The current VFS and `readFile`
  // results stay available until that run.
  void clearMounts() {
    _stagedFiles.clear();
  }

  Future<Map<String, Object?>> readFile(String path) async {
    try {
      final text = await _readVfsText(path);

      return {'ok': true, 'path': path, 'content': text};
    } on ExternalException {
      final staged = _stagedFiles[path];
      if (staged != null) return {'ok': true, 'path': path, 'content': staged};

      return {'ok': false, 'error': 'Cannot read $path'};
    }
  }

  Future<Map<String, Object?>> run(String code) async {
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
    final raw = await _vfs.call('Path.read_bytes', [
      MontyPath(entry),
    ], const {});
    if (raw is! MontyBytes) {
      throw StateError(
        'Expected MontyBytes for $entry, got ${raw.runtimeType}',
      );
    }
    final bytes = raw.value;

    return {
      'path': entry,
      'type': 'file',
      'size': bytes.length,
      'preview': _previewOf(bytes),
    };
  }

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
    } on ExternalException catch (error) {
      // Sandbox directory not yet created.
      if (error.excType != PythonException.fileNotFoundError) rethrow;
    }

    return files;
  }

  Future<List<String>> _listDir(String path) async {
    try {
      final result = await _vfs.call('Path.iterdir', [
        MontyPath(path),
      ], const {});
      if (result is MontyList) {
        return [
          for (final entry in result.items)
            if (entry is MontyPath) entry.value else '${entry.dartValue}',
        ];
      }

      return const [];
    } on ExternalException catch (error) {
      if (!_isNotListable(error)) rethrow;

      return const [];
    }
  }
}

Future<void> main() async {
  final Monty pool;
  try {
    // A parent retains one worker while a child checks out another, so nested
    // execution needs at least two slots.
    pool = await startDemoPool(maxProcesses: 3);
  } on Exception catch (error) {
    montyDemoFailed('vfs_demo', 'Monty.start failed: $error');

    return;
  }

  final vfs = _VfsController(pool);
  exposeDemoApi('VfsDemo', {
    'run': asyncJsonAction1(vfs.run),
    'mountFile':
        ((JSString path, JSString content) =>
                vfs.mountFile(path.toDart, content.toDart).toJS)
            .toJS,
    'clearMounts': vfs.clearMounts.toJS,
    'readFile': asyncJsonAction1(vfs.readFile),
  });

  montyDemoReady('vfs_demo');
  _jsOnReady?.callAsFunction();
}
