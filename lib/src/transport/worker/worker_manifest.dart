/// Describes published worker artifacts for supported host targets.
library;

import 'dart:convert';

/// Describes published worker artifacts.
final class WorkerManifest {
  /// Creates a manifest description.
  // worker_hook_opt_in_test.dart constructs an empty manifest.
  // ignore: unnecessarily-public-code
  WorkerManifest({
    required Map<String, WorkerTarget> targets,
    // worker_hook_opt_in_test.dart constructs manifests without a version.
    // ignore: unnecessary-optional-parameters
    this.version,
    // worker_hook_opt_in_test.dart constructs manifests without a mirror.
    // ignore: unnecessary-optional-parameters
    this.mirror,
    // worker_hook_opt_in_test.dart constructs manifests without wasm hosts.
    // ignore: unnecessary-optional-parameters
    Map<String, WasmHost> wasmHosts = const {},
  }) : targets = Map.unmodifiable(targets),
       wasmHosts = Map.unmodifiable(wasmHosts);

  /// Parses a schema-1 manifest JSON string.
  factory WorkerManifest.fromJson(String source) {
    final decoded = _decode(source);
    final schema = decoded['schema'];
    if (schema != 1) {
      throw const WorkerManifestError._('schema must be 1.');
    }
    final version = _optionalString(decoded, 'version');
    final mirror = _optionalString(decoded, 'mirror');
    final rawTargets = decoded['targets'];
    if (rawTargets is! Map) {
      throw const WorkerManifestError._('targets must be a map.');
    }
    final targets = <String, WorkerTarget>{};
    for (final MapEntry(:key, :value) in rawTargets.entries) {
      if (key is! String) {
        throw const WorkerManifestError._('targets keys must be strings.');
      }
      if (!_supportedTargets.contains(key)) {
        throw WorkerManifestError._('targets.$key is unsupported.');
      }
      final target = _stringMap(value, 'targets.$key');
      targets[key] = _libraryOnlyTargets.contains(key)
          ? _libraryTarget(target, 'targets.$key')
          : _workerTarget(target, 'targets.$key');
    }

    return WorkerManifest(
      version: version,
      mirror: mirror,
      targets: targets,
      wasmHosts: _wasmHostsFromJson(decoded),
    );
  }

  /// Release tag, when a manifest provides one.
  final String? version;

  /// Mirror URL template, when a manifest provides one.
  final String? mirror;

  /// Artifacts by host target key.
  // worker_release.dart enumerates published target entries.
  // ignore: unnecessarily-public-code
  final Map<String, WorkerTarget> targets;

  /// Returns the target for [host], or null when none is published.
  WorkerTarget? targetFor(String host) => targets[host];

  /// Wasm host artifacts by target key.
  // worker_manifest_test.dart checks wasm host parsing.
  // ignore: unnecessarily-public-code
  final Map<String, WasmHost> wasmHosts;
}

/// A manifest validation failure.
// worker_release.dart catches manifest validation failures by type.
// ignore: unnecessarily-public-code
final class WorkerManifestError implements Exception {
  /// Creates a manifest validation failure with [_message].
  const WorkerManifestError._(this._message);

  /// Explains which manifest value is invalid.
  final String _message;

  @override
  String toString() => 'Invalid worker manifest: $_message';
}

/// Describes an optional archive containing an artifact.
// worker_install_probe.dart constructs archive metadata.
// ignore: unnecessarily-public-code
final class WorkerArchive {
  /// Creates an archive description.
  const WorkerArchive({
    required this.name,
    required this.bytes,
    required this.sha256,
  });

  /// Archive basename.
  final String name;

  /// Archive byte count.
  final int bytes;

  /// Archive SHA-256 digest.
  final String sha256;
}

/// Describes a published worker file.
// worker_install_probe.dart constructs installable artifact metadata.
// ignore: unnecessarily-public-code
final class WorkerArtifact {
  /// Creates an artifact description.
  const WorkerArtifact({
    required this.file,
    required this.bytes,
    required this.sha256,
    // worker_fingerprint_test.dart constructs artifacts without archives.
    // ignore: unnecessary-optional-parameters
    this.archive,
  });

  /// Artifact basename.
  final String file;

  /// Artifact byte count.
  final int bytes;

  /// Artifact SHA-256 digest.
  final String sha256;

  /// Archive containing the artifact, when published that way.
  final WorkerArchive? archive;
}

/// Describes the artifacts for one host target.
// hook/build.dart names WorkerTarget in hook target records.
// ignore: unnecessarily-public-code
final class WorkerTarget {
  /// Creates a target description.
  const WorkerTarget({
    this.worker,
    // worker_install_hook_test.dart supplies a nullable library artifact.
    // ignore: unnecessary-optional-parameters
    this.library,
  });

  /// Worker executable artifact, absent on targets that run only in-process.
  final WorkerArtifact? worker;

  /// Optional host-library artifact.
  // worker_release.dart reads optional library release artifacts.
  // ignore: unnecessarily-public-code
  final WorkerArtifact? library;
}

/// Describes a wasm host library and its build provenance.
// worker_manifest_test.dart reads parsed wasm host entries.
// ignore: unnecessarily-public-code
typedef WasmHost = ({
  WorkerArtifact library,
  _WasmHostProvenance provenance,
});

typedef _WasmHostProvenance = ({
  String sourceCommit,
  String buildInputSha256,
  String bundleSha256,
  String wasmProvenanceSha256,
  String reactorSha256,
  int reactorBytes,
});

const _wasmHostLibraries = {
  'macos-arm64': 'libdart_monty_wasm_host.dylib',
  'macos-x64': 'libdart_monty_wasm_host.dylib',
  'linux-arm64': 'libdart_monty_wasm_host.so',
  'linux-x64': 'libdart_monty_wasm_host.so',
  'windows-x64': 'dart_monty_wasm_host.dll',
};

Map<String, WasmHost> _wasmHostsFromJson(Map<String, Object?> decoded) {
  if (!decoded.containsKey('wasm_hosts')) return const {};
  final hosts = _stringMap(decoded['wasm_hosts'], 'wasm_hosts');

  return hosts.map(
    (target, value) => MapEntry(target, _wasmHost(target, value)),
  );
}

WasmHost _wasmHost(String target, Object? value) {
  final key = 'wasm_hosts.$target';
  final expectedFile = _wasmHostLibraries[target];
  if (expectedFile == null) {
    throw WorkerManifestError._('$key is unsupported.');
  }
  final host = _stringMap(value, key);
  _checkKeys(host, {'library', 'provenance'}, key);
  final libraryKey = '$key.library';
  final libraryMap = _stringMap(host['library'], libraryKey);
  _checkKeys(libraryMap, {'file', 'bytes', 'sha256', 'archive'}, libraryKey);
  if (libraryMap.containsKey('archive')) {
    final archiveKey = '$libraryKey.archive';
    _checkKeys(
      _stringMap(libraryMap['archive'], archiveKey),
      {'name', 'bytes', 'sha256'},
      archiveKey,
    );
  }
  final library = _artifact(libraryMap, libraryKey);
  if (library.file != expectedFile) {
    throw WorkerManifestError._('$libraryKey.file must be $expectedFile.');
  }

  return (
    library: library,
    provenance: _wasmHostProvenance(host['provenance'], '$key.provenance'),
  );
}

_WasmHostProvenance _wasmHostProvenance(Object? value, String key) {
  final provenance = _stringMap(value, key);
  _checkKeys(provenance, {
    'source_commit',
    'build_input_sha256',
    'bundle_sha256',
    'wasm_provenance_sha256',
    'reactor_sha256',
    'reactor_bytes',
  }, key);
  String hex(String name, [int length = 64]) =>
      _requiredHex(provenance, name, key, length);

  return (
    sourceCommit: hex('source_commit', 40),
    buildInputSha256: hex('build_input_sha256'),
    bundleSha256: hex('bundle_sha256'),
    wasmProvenanceSha256: hex('wasm_provenance_sha256'),
    reactorSha256: hex('reactor_sha256'),
    reactorBytes: _requiredPositiveInt(provenance, 'reactor_bytes', key),
  );
}

String _requiredHex(
  Map<String, Object?> map,
  String name,
  String key,
  int length,
) {
  final value = map[name];
  if (value is! String ||
      (value.length != length || RegExp('[^0-9a-f]').hasMatch(value))) {
    throw WorkerManifestError._('$key.$name must be $length hex characters.');
  }

  return value;
}

void _checkKeys(Map<String, Object?> map, Set<String> allowed, String key) {
  for (final name in map.keys) {
    if (!allowed.contains(name)) {
      throw WorkerManifestError._('$key.$name is unknown.');
    }
  }
}

const Set<String> _supportedTargets = {
  'macos-arm64',
  'linux-x64',
  'linux-arm64',
  'windows-x64',
  ..._libraryOnlyTargets,
};

/// Targets that cannot start a worker process and publish only the library.
const _libraryOnlyTargets = {
  'ios-arm64',
  'ios-arm64-simulator',
  'ios-x64-simulator',
};

/// Parses the library-only target at [key]: a library and no worker.
WorkerTarget _libraryTarget(Map<String, Object?> target, String key) {
  if (target.containsKey('worker')) {
    throw WorkerManifestError._(
      '$key.worker must be absent: the target runs only in-process.',
    );
  }
  final library = target['library'];
  if (library is! Map) {
    throw WorkerManifestError._('$key.library must be a map.');
  }

  return WorkerTarget(library: _artifact(library, '$key.library'));
}

/// Parses the worker target at [key]: a worker and an optional library.
WorkerTarget _workerTarget(Map<String, Object?> target, String key) {
  final worker = target['worker'];
  if (worker is! Map) {
    throw WorkerManifestError._('$key.worker must be a map.');
  }
  final library = target['library'];
  if (target.containsKey('library') && library is! Map) {
    throw WorkerManifestError._('$key.library must be a map.');
  }

  return WorkerTarget(
    worker: _artifact(worker, '$key.worker'),
    library: library is Map ? _artifact(library, '$key.library') : null,
  );
}

Map<String, Object?> _decode(String source) {
  try {
    final decoded = jsonDecode(source);
    if (decoded is! Map) {
      throw const WorkerManifestError._('root must be a map.');
    }

    return _stringMap(decoded, 'root');
  } on FormatException {
    throw const WorkerManifestError._('JSON is malformed.');
  }
}

Map<String, Object?> _stringMap(Object? value, String key) {
  if (value is! Map) {
    throw WorkerManifestError._('$key must be a map.');
  }
  final mapped = <String, Object?>{};
  for (final MapEntry(key: mapKey, value: field) in value.entries) {
    if (mapKey is! String) {
      throw WorkerManifestError._('$key keys must be strings.');
    }
    mapped[mapKey] = field;
  }

  return mapped;
}

String? _optionalString(Map<String, Object?> map, String key) {
  if (!map.containsKey(key)) return null;
  final value = map[key];
  if (value is! String) {
    throw WorkerManifestError._('$key must be a string.');
  }

  return value;
}

WorkerArtifact _artifact(Object value, String key) {
  final artifact = _stringMap(value, key);
  final file = _requiredBasename(artifact, 'file', key);
  final bytes = _requiredPositiveInt(artifact, 'bytes', key);
  final digest = _requiredDigest(artifact, 'sha256', key);
  WorkerArchive? archive;
  if (artifact.containsKey('archive')) {
    final archiveMap = _stringMap(artifact['archive'], '$key.archive');
    archive = WorkerArchive(
      name: _requiredBasename(archiveMap, 'name', '$key.archive'),
      bytes: _requiredPositiveInt(archiveMap, 'bytes', '$key.archive'),
      sha256: _requiredDigest(archiveMap, 'sha256', '$key.archive'),
    );
  }

  return WorkerArtifact(
    file: file,
    bytes: bytes,
    sha256: digest,
    archive: archive,
  );
}

String _requiredBasename(Map<String, Object?> map, String name, String key) {
  final value = map[name];
  if (value is! String ||
      value.isEmpty ||
      value == '.' ||
      value == '..' ||
      value.contains('/') ||
      value.contains(r'\')) {
    throw WorkerManifestError._('$key.$name must be a plain basename.');
  }

  return value;
}

int _requiredPositiveInt(Map<String, Object?> map, String name, String key) {
  final value = map[name];
  if (value is! int || value <= 0) {
    throw WorkerManifestError._('$key.$name must be a positive integer.');
  }

  return value;
}

String _requiredDigest(Map<String, Object?> map, String name, String key) {
  final value = map[name];
  if (value is! String || !_digestPattern.hasMatch(value)) {
    throw WorkerManifestError._(
      '$key.$name must be 64 lowercase hex characters.',
    );
  }

  return value;
}

final _digestPattern = RegExp(r'^[0-9a-f]{64}$');
