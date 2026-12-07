/// Packs and verifies the native worker files published with a release.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dart_monty/src/transport/worker/worker_manifest.dart';
import 'package:path/path.dart' as path;

const _targets = {
  'linux-arm64': _TargetFiles('dart_monty_worker', 'libdart_monty_worker.so'),
  'linux-x64': _TargetFiles('dart_monty_worker', 'libdart_monty_worker.so'),
  'macos-arm64': _TargetFiles(
    'dart_monty_worker',
    'libdart_monty_worker.dylib',
  ),
  'windows-x64': _TargetFiles(
    'dart_monty_worker.exe',
    'dart_monty_worker.dll',
  ),
  'ios-arm64': _TargetFiles(null, 'libdart_monty_worker.dylib'),
  'ios-arm64-simulator': _TargetFiles(null, 'libdart_monty_worker.dylib'),
  'ios-x64-simulator': _TargetFiles(null, 'libdart_monty_worker.dylib'),
};

/// Runs the release-asset command specified by [arguments].
void runWorkerRelease(List<String> arguments) {
  switch (arguments) {
    case []:
      throw const WorkerRelease(_usage);
    case [final command, ...final options]:
      _runWorkerReleaseCommand(command, options);
  }
}

void _runWorkerReleaseCommand(String command, List<String> arguments) {
  final options = _Options.parse(arguments);
  switch (command) {
    case 'pack':
      packWorkerRelease(
        options.require('target'),
        Directory(options.require('bin-dir')),
        Directory(options.require('out')),
      );
    case 'pack-host':
      _packHost(
        options.require('target'),
        Directory(options.require('stage-dir')),
        Directory(options.require('out')),
      );
    case 'manifest':
      writeWorkerReleaseManifest(
        options.require('tag'),
        Directory(options.require('fragments')),
        File(options.require('out')),
        allowPartial: options.has('allow-partial'),
      );
    case 'verify':
      verifyWorkerRelease(
        File(options.require('manifest')),
        Directory(options.require('assets')),
        tag: options.value('tag'),
        checkout: options.value('checkout'),
        allowPartial: options.has('allow-partial'),
      );
    default:
      throw WorkerRelease('unknown command "$command".\n$_usage');
  }
}

/// Packs [target]'s worker and host library from [binDir] into [out].
void packWorkerRelease(
  String target,
  Directory binDir,
  Directory out,
) {
  final names = _targets[target];
  if (names == null) {
    throw WorkerRelease('unsupported target "$target".');
  }
  final workerFile = names.worker;
  final worker = workerFile == null ? null : _readRequired(binDir, workerFile);
  final library = _readRequired(binDir, names.library);
  out.createSync(recursive: true);
  final entry = <String, Object?>{
    if (workerFile != null && worker != null)
      'worker': _packArtifact(target, workerFile, worker, out, false),
    'library': _packArtifact(target, names.library, library, out, true),
  };
  _writeJson(File(path.join(out.path, '$target.fragment.json')), entry);
}

void _packHost(String target, Directory stage, Directory out) {
  final staged = _jsonMap(
    File(path.join(stage.path, 'wasm-host-$target.json')).readAsStringSync(),
    target,
  );
  _checkValue(target, 'target', staged['target'] ?? '', target);
  _checkValue(target, 'file', staged['file'] ?? '', _hostLibraryFile(target));
  final host = <String, Object?>{
    'library': {
      for (final key in ['file', 'bytes', 'sha256']) key: staged[key],
    },
    'provenance': staged['provenance'],
  };
  final library = WorkerManifest.fromJson(
    jsonEncode({
      'schema': 1,
      'targets': <String, Object?>{},
      'wasm_hosts': {target: host},
    }),
  ).wasmHosts[target]!.library;
  final contents = _readRequired(stage, library.file);
  _checkValue(target, 'library bytes', contents.length, library.bytes);
  _checkValue(target, 'library sha256', _digest(contents), library.sha256);
  out.createSync(recursive: true);
  host['library'] = _packArtifact(
    target,
    library.file,
    contents,
    out,
    true,
    archiveName: 'dart_monty_wasm_host-$target.gz',
  );
  _writeJson(File(path.join(out.path, '$target.host-fragment.json')), host);
}

String _hostLibraryFile(String target) => switch (target) {
  'linux-arm64' || 'linux-x64' => 'libdart_monty_wasm_host.so',
  'macos-arm64' || 'macos-x64' => 'libdart_monty_wasm_host.dylib',
  'windows-x64' => 'dart_monty_wasm_host.dll',
  _ => throw WorkerRelease('unsupported target "$target".'),
};

/// Merges worker fragments from [fragments] into the manifest at [out].
void writeWorkerReleaseManifest(
  String tag,
  Directory fragments,
  File out, {
  required bool allowPartial,
}) {
  if (tag.isEmpty) throw const WorkerRelease('tag must not be empty.');
  final targets = _readFragments(fragments);
  final missing = _targets.keys.where((target) => !targets.containsKey(target));
  if (!allowPartial && missing.isNotEmpty) {
    throw WorkerRelease('missing fragments for: ${missing.join(', ')}.');
  }
  final manifest = <String, Object?>{
    'schema': 1,
    'version': tag,
    'targets': targets,
    if (_readFragments(fragments, host: true) case final hosts
        when hosts.isNotEmpty)
      'wasm_hosts': hosts,
  };
  final source = const JsonEncoder.withIndent('  ').convert(manifest);
  _addHostArchives({}, WorkerManifest.fromJson(source), null);
  _writeText(out, '$source\n');
}

/// Verifies every archive described by [manifestFile] against [assets].
void verifyWorkerRelease(
  File manifestFile,
  Directory assets, {
  String? tag,
  String? checkout,
  bool allowPartial = false,
}) {
  if (!manifestFile.existsSync()) {
    throw WorkerRelease('manifest is missing: ${manifestFile.path}.');
  }
  if (!assets.existsSync()) {
    throw WorkerRelease('assets directory is missing: ${assets.path}.');
  }
  final manifest = WorkerManifest.fromJson(manifestFile.readAsStringSync());
  if (tag != null && manifest.version != tag) {
    throw WorkerRelease('manifest version does not match tag "$tag".');
  }
  final archives = _archivesFor(manifest, allowPartial);
  _addHostArchives(archives, manifest, checkout);
  _verifyNoExtraFiles(assets, archives.keys);
  for (final name in archives.keys) {
    _verifyArchive(File(path.join(assets.path, name)), archives[name]!);
  }
}

/// A release-tool failure that names the invalid input or failed check.
final class WorkerRelease implements Exception {
  /// Creates an error with [message].
  const WorkerRelease(this.message);

  /// Explains the release-tool failure.
  final String message;

  @override
  String toString() => message;
}

List<int> _readRequired(Directory directory, String name) {
  final file = File(path.join(directory.path, name));
  if (!file.existsSync()) {
    throw WorkerRelease('required file is missing: ${file.path}.');
  }
  final bytes = file.readAsBytesSync();
  if (bytes.isEmpty) {
    throw WorkerRelease('required file is empty: ${file.path}.');
  }

  return bytes;
}

Map<String, Object?> _packArtifact(
  String target,
  String file,
  List<int> contents,
  Directory out,
  bool library, {
  String? archiveName,
}) {
  archiveName ??= _archiveName(target, library);
  final archive = GZipCodec().encode(contents);
  File(path.join(out.path, archiveName)).writeAsBytesSync(archive, flush: true);

  return {
    'file': file,
    'bytes': contents.length,
    'sha256': _digest(contents),
    'archive': <String, Object?>{
      'name': archiveName,
      'bytes': archive.length,
      'sha256': _digest(archive),
    },
  };
}

Map<String, Object?> _readFragments(Directory directory, {bool host = false}) {
  if (!directory.existsSync()) {
    throw WorkerRelease(
      'fragments directory is missing: ${directory.path}.',
    );
  }
  final suffix = host ? '.host-fragment.json' : '.fragment.json';
  final supported = host ? {..._targets.keys, 'macos-x64'} : _targets.keys;
  final entries = directory.listSync().whereType<File>();
  final fragments = entries.where((entry) => entry.path.endsWith(suffix));
  final targets = <String, Object?>{};
  for (final entry in fragments) {
    final target = path.basename(entry.path).replaceFirst(suffix, '');
    if (!supported.contains(target)) {
      throw WorkerRelease('fragment has unsupported target "$target".');
    }
    if (targets.containsKey(target)) {
      throw WorkerRelease('duplicate fragment for target "$target".');
    }
    targets[target] = _jsonMap(
      File(entry.path).readAsStringSync(),
      entry.path,
    );
  }

  return {
    for (final target in supported)
      if (targets.containsKey(target)) target: targets[target],
  };
}

Map<String, Object?> _jsonMap(String source, String file) {
  try {
    final decoded = jsonDecode(source);
    if (decoded is! Map) throw const FormatException();

    return {
      for (final entry in decoded.entries)
        if (entry.key is String) entry.key as String: entry.value,
    };
  } on FormatException {
    throw WorkerRelease('fragment is not a JSON object: $file.');
  }
}

Map<String, _ArchivedArtifact> _archivesFor(
  WorkerManifest manifest,
  bool allowPartial,
) {
  final found = <String, _ArchivedArtifact>{};
  for (final target in _targets.keys) {
    final entry = manifest.targets[target];
    if (entry == null) {
      if (!allowPartial) {
        throw WorkerRelease('manifest is missing target "$target".');
      }
      continue;
    }
    final names = _targets[target]!;
    final worker = entry.worker;
    final workerFile = names.worker;
    if (worker != null && workerFile != null) {
      _addArchive(found, worker, target, workerFile, false);
    }
    final library = entry.library;
    if (library == null) {
      if (!allowPartial) {
        throw WorkerRelease('manifest is missing library for "$target".');
      }
      continue;
    }
    _addArchive(found, library, target, names.library, true);
  }

  return found;
}

void _addArchive(
  Map<String, _ArchivedArtifact> found,
  WorkerArtifact artifact,
  String target,
  String expectedFile,
  bool library, {
  String? expectedArchive,
}) {
  if (artifact.file != expectedFile) {
    throw WorkerRelease(
      '$target: artifact file must be "$expectedFile".',
    );
  }
  final archive = artifact.archive;
  if (archive == null) {
    throw WorkerRelease('${artifact.file}: archive is required.');
  }
  expectedArchive ??= _archiveName(target, library);
  if (archive.name != expectedArchive) {
    throw WorkerRelease(
      '$target: archive name must be "$expectedArchive".',
    );
  }
  if (found.containsKey(archive.name)) {
    throw WorkerRelease(
      '${archive.name}: archive is listed more than once.',
    );
  }
  found[archive.name] = _ArchivedArtifact(artifact, archive);
}

void _addHostArchives(
  Map<String, _ArchivedArtifact> archives,
  WorkerManifest manifest,
  String? checkout,
) {
  for (final entry in manifest.wasmHosts.entries) {
    final target = entry.key;
    final host = entry.value;
    _addArchive(
      archives,
      host.library,
      target,
      host.library.file,
      true,
      expectedArchive: 'dart_monty_wasm_host-$target.gz',
    );
    if (checkout != null) _verifyHostCheckout(target, host, checkout);
  }
}

void _verifyHostCheckout(String target, WasmHost host, String checkout) {
  final p = host.provenance;
  final package = Directory(path.join(checkout, 'packages', 'dart_monty'));
  final files = {
    'build_input_sha256': (
      'native/wasm_host/build-input.json',
      p.buildInputSha256,
    ),
    'wasm_provenance_sha256': (
      'tool/wasm-provenance.json',
      p.wasmProvenanceSha256,
    ),
    'reactor_sha256': ('lib/assets/dart_monty_worker.wasm', p.reactorSha256),
  };
  for (final entry in files.entries) {
    final contents = _readRequired(package, entry.value.$1);
    _checkValue(target, entry.key, _digest(contents), entry.value.$2);
    if (entry.key == 'reactor_sha256') {
      _checkValue(target, 'reactor_bytes', contents.length, p.reactorBytes);
    }
  }
  _verifyHostBundle(target, host, package);
  final git = Process.runSync('git', ['-C', checkout, 'rev-parse', 'HEAD']);
  _checkValue(target, 'source_commit git exit', git.exitCode, 0);
  final commit = git.stdout.toString().trim();
  _checkValue(target, 'source_commit', commit, p.sourceCommit);
}

void _verifyHostBundle(String target, WasmHost host, Directory package) {
  final contents = _readRequired(package, 'native/wasm_host/build-input.json');
  final input = _jsonMap(utf8.decode(contents), target);
  _checkValue(
    target,
    'bundle_sha256',
    host.provenance.bundleSha256,
    input['bundle_sha256'] ?? '',
  );
}

void _verifyNoExtraFiles(Directory assets, Iterable<String> archives) {
  final known = {...archives, 'worker-manifest.json'};
  final entries = assets.listSync().whereType<File>();
  for (final entry in entries) {
    final name = path.basename(entry.path);
    if (!known.contains(name)) {
      throw WorkerRelease('$name: file is not listed in the manifest.');
    }
  }
}

void _verifyArchive(File file, _ArchivedArtifact expected) {
  final name = expected.archive.name;
  if (!file.existsSync()) {
    throw WorkerRelease('$name: archive is missing.');
  }
  final archive = file.readAsBytesSync();
  _checkValue(name, 'archive bytes', archive.length, expected.archive.bytes);
  _checkValue(
    name,
    'archive sha256',
    _digest(archive),
    expected.archive.sha256,
  );
  final contents = _gunzip(name, archive);
  _checkValue(name, 'worker bytes', contents.length, expected.artifact.bytes);
  _checkValue(
    name,
    'worker sha256',
    _digest(contents),
    expected.artifact.sha256,
  );
  stdout.writeln('$name ${archive.length} ${_digest(archive)}');
}

List<int> _gunzip(String name, List<int> archive) {
  try {
    return GZipCodec().decode(archive);
  } on FormatException {
    throw WorkerRelease('$name: gzip decode failed.');
  }
}

void _checkValue(String name, String check, Object actual, Object expected) {
  if (actual != expected) {
    throw WorkerRelease('$name: $check mismatch.');
  }
}

String _digest(List<int> bytes) => sha256.convert(bytes).toString();

String _archiveName(String target, bool library) {
  final prefix = library ? 'dart_monty_worker_library' : 'dart_monty_worker';

  return '$prefix-$target.gz';
}

void _writeJson(File file, Object value) =>
    _writeText(file, '${const JsonEncoder.withIndent('  ').convert(value)}\n');

void _writeText(File file, String contents) {
  file.parent.createSync(recursive: true);
  file.writeAsStringSync(contents, flush: true);
}

final class _TargetFiles {
  const _TargetFiles(this.worker, this.library);

  /// The worker executable, or null for a target that runs only in-process.
  final String? worker;
  final String library;
}

final class _ArchivedArtifact {
  const _ArchivedArtifact(this.artifact, this.archive);

  final WorkerArtifact artifact;
  final WorkerArchive archive;
}

final class _Options {
  const _Options(this._values);

  factory _Options.parse(Iterable<String> arguments) {
    final values = <String, String?>{};
    final iterator = arguments.iterator;
    while (iterator.moveNext()) {
      final argument = iterator.current;
      if (!argument.startsWith('--')) {
        throw WorkerRelease('unexpected argument "$argument".\n$_usage');
      }
      final name = argument.substring(2);
      if (name == 'allow-partial') {
        values[name] = null;
      } else if (!iterator.moveNext()) {
        throw WorkerRelease('--$name needs a value.');
      } else {
        final value = iterator.current;
        if (value.startsWith('--')) {
          throw WorkerRelease('--$name needs a value.');
        }
        values[name] = value;
      }
    }

    return _Options(values);
  }

  final Map<String, String?> _values;

  bool has(String name) => _values.containsKey(name);

  String? value(String name) => _values[name];

  String require(String name) {
    final value = _values[name];
    if (value == null || value.isEmpty) {
      throw WorkerRelease('missing required --$name.');
    }

    return value;
  }
}

const _usage =
    'usage:\n'
    '  dart run tool/worker_release.dart pack --target <key> --bin-dir <dir> --out <dir>\n'
    '  dart run tool/worker_release.dart pack-host --target <key> --stage-dir <dir> --out <dir>\n'
    '  dart run tool/worker_release.dart manifest --tag <tag> --fragments <dir> --out <file> [--allow-partial]\n'
    '  dart run tool/worker_release.dart verify --manifest <file> --assets <dir> [--tag <tag>] [--allow-partial] [--checkout <dir>]';

void main(List<String> arguments) {
  try {
    runWorkerRelease(arguments);
  } on WorkerRelease catch (error) {
    stderr.writeln('worker_release: $error');
    exitCode = 1;
  } on WorkerManifestError catch (error) {
    stderr.writeln('worker_release: $error');
    exitCode = 1;
  }
}
