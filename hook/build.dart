import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:dart_monty/src/transport/worker/worker_cache.dart';
import 'package:dart_monty/src/transport/worker/worker_install.dart';
import 'package:dart_monty/src/transport/worker/worker_manifest.dart';
import 'package:dart_monty/src/transport/worker/worker_manifest_data.dart';
import 'package:hooks/hooks.dart';
import 'package:meta/meta.dart';

Future<void> main(List<String> args) async {
  await runBuild(args);
}

/// Runs the hook with injectable release data for VM-level hook tests.
@visibleForTesting
Future<void> runBuild(
  List<String> args, {
  WorkerManifest? manifest,
  Map<String, String>? environment,
  @visibleForTesting
  Future<WorkerInstall> Function(WorkerInstallRequest)? installWorkerForTesting,
  @visibleForTesting
  Future<void> Function({
    required File source,
    required File destination,
    required WorkerArtifact artifact,
  })?
  copyLibraryForTesting,
}) async {
  final workerManifest = manifest ?? bundledWorkerManifest;
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) return;
    await _installWasmHost(
      input,
      output,
      workerManifest,
      environment,
      installWorkerForTesting,
      copyLibraryForTesting,
    );
    final prebuiltLibrary = await _installPrebuilt(
      input,
      output,
      manifest: workerManifest,
      environment: environment,
    );
    // The worker cdylib, for `dart build cli` self-relaunch. Built ONLY when
    // the root package opts in; every other consumer gets no native code from
    // this hook and runs the worker executable at `workerLocation`.
    final code = input.config.code;
    final os = code.targetOS;
    final arch = code.targetArchitecture;
    // Android has no native asset yet.
    if (os == OS.android) return;
    if (!_wantsWorker(input)) return;
    if (prebuiltLibrary) return;

    final nativeDir = input.packageRoot.resolve('native/');
    final triple = _rustTriple(
      os,
      arch,
      simulator: os == OS.iOS && code.iOS.targetSdk == IOSSdk.iPhoneSimulator,
    );
    final targetArgs = triple != null ? ['--target', triple] : <String>[];
    if (triple != null) {
      await _ensureRustTarget(
        triple,
        Directory.fromUri(nativeDir.resolve('worker/')).path,
      );
    }
    await _buildWorker(input, output, nativeDir, os, triple, targetArgs);
  });
}

Future<void> _installWasmHost(
  BuildInput input,
  BuildOutputBuilder output,
  WorkerManifest manifest,
  Map<String, String>? environment,
  Future<WorkerInstall> Function(WorkerInstallRequest)? installWorkerForTesting,
  Future<void> Function({
    required File source,
    required File destination,
    required WorkerArtifact artifact,
  })?
  copyLibraryForTesting,
) async {
  if (!_wantsLibrary(input.userDefines['build_wasm_host'], 'build_wasm_host')) {
    return;
  }
  final code = input.config.code;
  final target = hookWorkerHostKey(
    code.targetOS.toString(),
    code.targetArchitecture.toString(),
  );
  final host = manifest.wasmHosts[target];
  if (host == null) {
    throw StateError(
      'dart_monty: build_wasm_host is enabled, but no prebuilt wasm host '
      'is published for $target in this release.',
    );
  }
  _declareManifestDependency(input, output);
  var archiveUrl = Uri.parse('<unavailable>');
  try {
    final mirrorOverride = _workerMirror(input);
    archiveUrl = workerArchiveUrl(
      manifest: manifest,
      target: target,
      artifact: host.library,
      mirrorOverride: mirrorOverride,
    );
    await _installPrebuiltLibrary(
      input,
      output,
      installation: (
        target: target,
        arch: code.targetArchitecture,
        cacheRoot: workerCacheRoot(environment: environment),
        mirrorOverride: mirrorOverride,
      ),
      library: host.library,
      manifest: manifest,
      assetName: 'src/transport/wasm_channel_factory.dart',
      installLabel: 'wasm host',
      installWorkerForTesting: installWorkerForTesting,
      copyLibraryForTesting: copyLibraryForTesting,
    );
  } on Object catch (error) {
    throw StateError(
      'dart_monty: wasm host install for $target from $archiveUrl failed: '
      '${_withoutTrailingPeriods(error)}.',
    );
  }
}

/// Installs published host artifacts and adds a copied prebuilt library.
///
///
/// Returns true when a prebuilt library replaces the contributor cargo build.
Future<bool> _installPrebuilt(
  BuildInput input,
  BuildOutputBuilder output, {
  required WorkerManifest manifest,
  Map<String, String>? environment,
}) async {
  final targetData = _prebuiltTarget(input, manifest);
  if (targetData == null) return false;
  _declareManifestDependency(input, output);
  var root = '<unavailable>';
  var workerUrl = Uri.parse('<unavailable>');
  var artifactName = 'worker';
  try {
    final override = _workerMirror(input);
    root = workerCacheRoot(environment: environment);
    final manifestTarget = targetData.manifestTarget;
    if (manifestTarget.worker case final artifact?) {
      workerUrl = workerArchiveUrl(
        manifest: manifest,
        target: targetData.target,
        artifact: artifact,
        mirrorOverride: override,
      );
      _logInstall(
        await _installArtifact(artifact, root, workerUrl, manifest.version),
      );
    }

    final library = manifestTarget.library;
    if (_wantsWorker(input) && library != null) {
      artifactName = 'worker library';
      workerUrl = workerArchiveUrl(
        manifest: manifest,
        target: targetData.target,
        artifact: library,
        mirrorOverride: override,
      );
    }

    return await _installLibraryIfWanted(
      input,
      output,
      targetData,
      root,
      override,
      manifest,
    );
  } on Object catch (error) {
    throw StateError(
      'dart_monty: prebuilt $artifactName install for ${targetData.target} '
      'from $workerUrl '
      'into $root failed: ${_withoutTrailingPeriods(error)}. '
      'Check the release asset, grant write access '
      'or set HOME, or configure worker_mirror.',
    );
  }
}

void _declareManifestDependency(BuildInput input, BuildOutputBuilder output) {
  output.dependencies.add(
    input.packageRoot.resolve(
      'lib/src/transport/worker/worker_manifest_data.dart',
    ),
  );
}

Future<bool> _installLibraryIfWanted(
  BuildInput input,
  BuildOutputBuilder output,
  ({String target, Architecture arch, WorkerTarget manifestTarget}) targetData,
  String cacheRoot,
  String? mirrorOverride,
  WorkerManifest manifest,
) async {
  final library = targetData.manifestTarget.library;
  if (!_wantsWorker(input) || library == null) return false;
  await _installPrebuiltLibrary(
    input,
    output,
    installation: (
      target: targetData.target,
      arch: targetData.arch,
      cacheRoot: cacheRoot,
      mirrorOverride: mirrorOverride,
    ),
    library: library,
    manifest: manifest,
  );

  return true;
}

({String target, Architecture arch, WorkerTarget manifestTarget})?
_prebuiltTarget(BuildInput input, WorkerManifest manifest) {
  final code = input.config.code;
  final os = code.targetOS;
  if (os != OS.macOS && os != OS.linux && os != OS.windows && os != OS.iOS) {
    return null;
  }
  final arch = code.targetArchitecture;
  final simulator =
      os == OS.iOS && code.iOS.targetSdk == IOSSdk.iPhoneSimulator;
  final target =
      '${hookWorkerHostKey(os.toString(), arch.toString())}'
      '${simulator ? '-simulator' : ''}';
  final manifestTarget = manifest.targetFor(target);
  if (manifestTarget == null) return null;

  return (target: target, arch: arch, manifestTarget: manifestTarget);
}

Future<WorkerInstall> _installArtifact(
  WorkerArtifact artifact,
  String cacheRoot,
  Uri archiveUrl,
  String? manifestVersion,
) => installWorker(
  WorkerInstallRequest(
    artifact: artifact,
    cacheRoot: cacheRoot,
    archiveUrl: archiveUrl,
    manifestVersion: manifestVersion,
  ),
);

Future<void> _installPrebuiltLibrary(
  BuildInput input,
  BuildOutputBuilder output, {
  required ({
    String target,
    Architecture arch,
    String cacheRoot,
    String? mirrorOverride,
  })
  installation,
  required WorkerArtifact library,
  required WorkerManifest manifest,
  String assetName = 'src/transport/worker/self_relaunch.dart',
  String installLabel = 'worker library',
  Future<WorkerInstall> Function(WorkerInstallRequest)? installWorkerForTesting,
  Future<void> Function({
    required File source,
    required File destination,
    required WorkerArtifact artifact,
  })?
  copyLibraryForTesting,
}) async {
  final libraryUrl = workerArchiveUrl(
    manifest: manifest,
    target: installation.target,
    artifact: library,
    mirrorOverride: installation.mirrorOverride,
  );
  final request = WorkerInstallRequest(
    artifact: library,
    cacheRoot: installation.cacheRoot,
    archiveUrl: libraryUrl,
    manifestVersion: manifest.version,
  );
  final installedLibrary = installWorkerForTesting == null
      ? await installWorker(request)
      : await installWorkerForTesting(request);
  _logInstall(installedLibrary, artifactName: installLabel);
  await _copyLibraryAsset(
    input,
    output,
    installation.target,
    installedLibrary,
    library,
    assetName,
    copyLibraryForTesting,
  );
}

Future<void> _copyLibraryAsset(
  BuildInput input,
  BuildOutputBuilder output,
  String target,
  WorkerInstall installedLibrary,
  WorkerArtifact library,
  String assetName,
  Future<void> Function({
    required File source,
    required File destination,
    required WorkerArtifact artifact,
  })?
  copyLibraryForTesting,
) async {
  // The shared directory serves every configuration, and an iOS device and
  // an arm64 simulator share an architecture, so the path names the target.
  final outputFile = File.fromUri(
    input.outputDirectoryShared.resolve('$target/${library.file}'),
  );
  final source = File(installedLibrary.path);
  if (copyLibraryForTesting == null) {
    await copyVerifiedLibrary(
      source: source,
      destination: outputFile,
      artifact: library,
    );
  } else {
    await copyLibraryForTesting(
      source: source,
      destination: outputFile,
      artifact: library,
    );
  }
  await verifyWorkerFile(outputFile, library);
  output.assets.code.add(
    CodeAsset(
      package: input.packageName,
      name: assetName,
      linkMode: DynamicLoadingBundled(),
      file: outputFile.uri,
    ),
  );
}

/// Reads the optional release-mirror override from the hook configuration.
String? _workerMirror(BuildInput input) {
  final value = input.userDefines['worker_mirror'];
  if (value == null) return null;
  if (value is String) return value;
  throw StateError(
    'dart_monty: the user_define worker_mirror must be a string, got '
    '${value.runtimeType} $value.',
  );
}

/// Logs one concise result for one worker cache installation.
void _logInstall(WorkerInstall install, {String artifactName = 'worker'}) {
  final outcome = install.alreadyInstalled ? 'already installed' : 'installed';
  stderr.writeln('dart_monty: $artifactName $outcome at ${install.path}');
}

String _withoutTrailingPeriods(Object error) =>
    error.toString().replaceFirst(RegExp(r'\.+$'), '');

/// The root package's opt-in to the worker cdylib, from its pubspec:
///
/// ```yaml
/// hooks:
///   user_defines:
///     dart_monty:
///       build_worker: true
/// ```
///
/// Absent or `false` means no worker library. Any other value is a mistake
/// in that pubspec, reported rather than read as either answer.
bool _wantsWorker(BuildInput input) =>
    _wantsLibrary(input.userDefines['build_worker'], 'build_worker');

bool _wantsLibrary(Object? value, String define) {
  if (value == null || value == false) return false;
  if (value == true) return true;
  throw StateError(
    'dart_monty: the user_define $define must be true or false, '
    'got ${value.runtimeType} $value.',
  );
}

/// Builds native/worker's cdylib and adds it as the code asset that
/// `lib/src/transport/worker/self_relaunch.dart` binds `dart_monty_worker_main` from.
Future<void> _buildWorker(
  BuildInput input,
  BuildOutputBuilder output,
  Uri nativeDir,
  OS os,
  String? triple,
  List<String> targetArgs,
) async {
  final libName = switch (os) {
    OS.macOS || OS.iOS => 'libdart_monty_worker.dylib',
    OS.windows => 'dart_monty_worker.dll',
    _ => 'libdart_monty_worker.so',
  };
  final workerDir = nativeDir.resolve('worker/');
  await _cargoBuildLib(workerDir, triple, targetArgs);
  final built = _firstBuilt(
    _cargoTargetDir(workerDir),
    _cargoPaths(triple, libName),
  );
  if (built == null) {
    throw StateError(
      'cargo build succeeded but $libName not found in target directories.',
    );
  }
  final outFile = File.fromUri(
    input.outputDirectoryShared.resolve('${triple ?? 'host'}/$libName'),
  );
  outFile.parent.createSync(recursive: true);
  _publishAtomically(built, outFile);
  _addWorkerAsset(input, output, outFile);
  _declareWorkerInputs(
    output,
    workerDir,
    toolchain: nativeDir.resolve('rust-toolchain.toml'),
  );
}

void _addWorkerAsset(
  BuildInput input,
  BuildOutputBuilder output,
  File outFile,
) {
  output.assets.code.add(
    CodeAsset(
      package: input.packageName,
      name: 'src/transport/worker/self_relaunch.dart',
      linkMode: DynamicLoadingBundled(),
      file: outFile.uri,
    ),
  );
}

/// Runs `cargo build --lib` in [workerDir]. `--lib` builds the cdylib (and the
/// rlib the executable links), with the release profile the executable ships
/// with. `--locked`: native/worker/Cargo.lock is seeded from upstream's and a
/// fresh resolve is known to fail.
Future<void> _cargoBuildLib(
  Uri workerDir,
  String? triple,
  List<String> targetArgs,
) async {
  if (!File.fromUri(workerDir.resolve('Cargo.toml')).existsSync()) {
    throw StateError(
      'native/worker/Cargo.toml not found — the worker library '
      '(build_worker: true) builds from source in the full repository.',
    );
  }
  final result = await Process.run(
    'cargo',
    ['build', '--locked', '--release', '--lib', ...targetArgs],
    workingDirectory: Directory.fromUri(workerDir).path,
    environment: cargoEnvironment(Platform.environment, triple),
    includeParentEnvironment: false,
  );
  if (result.exitCode != 0) {
    throw StateError(
      'cargo build of the worker library failed.\n'
      'stdout:\n${result.stdout}\n'
      'stderr:\n${result.stderr}',
    );
  }
}

/// The environment cargo runs in for [triple].
///
/// Under Xcode, PATH puts the toolchain's raw clang ahead of /usr/bin and
/// the hook gets no SDKROOT, so a host build script compiled with that clang
/// finds no macOS SDK. Apple builds compile host code with the xcrun shims.
/// For a macOS target the target is the host, so every compile uses them.
@visibleForTesting
Map<String, String> cargoEnvironment(
  Map<String, String> parent,
  String? triple,
) => triple != null && triple.contains('-apple-')
    ? {'HOST_CC': '/usr/bin/cc', 'HOST_CXX': '/usr/bin/c++', ...parent}
    : parent;

/// What the worker library is built from: native/worker's manifest, lock and
/// build script, the Cargo configuration it inherits, every Rust source under
/// `src/`, `upstream/` and native/dart_port/src/, and [toolchain],
/// native/rust-toolchain.toml.
void _declareWorkerInputs(
  BuildOutputBuilder output,
  Uri workerDir, {
  required Uri toolchain,
}) {
  final deps = [
    workerDir.resolve('Cargo.toml'),
    workerDir.resolve('Cargo.lock'),
    workerDir.resolve('build.rs'),
    toolchain,
  ];
  // Cargo reads `.cargo/config.toml` (or the older `.cargo/config`) from
  // native/worker/ and every directory above it: native/'s and the package
  // root's change the worker's rustflags and linker as much as its own does.
  // Only when present: the hooks runner re-runs a hook on every invocation
  // when a declared dependency is absent.
  for (final up in const ['', '../', '../../']) {
    for (final name in const ['.cargo/config.toml', '.cargo/config']) {
      final config = workerDir.resolve('$up$name');
      if (File.fromUri(config).existsSync()) {
        deps.add(config);
      }
    }
  }
  for (final sub in const ['src/', 'upstream/', '../dart_port/src/']) {
    final dir = Directory.fromUri(workerDir.resolve(sub));
    for (final e in dir.listSync(recursive: true)) {
      if (e is File && e.path.endsWith('.rs')) {
        deps.add(e.uri);
      }
    }
  }
  output.dependencies.addAll(deps);
}

/// Cargo's target directory for the crate in [crateDir]: `CARGO_TARGET_DIR`,
/// resolved against [crateDir] as cargo does, else `target/` inside it.
Uri _cargoTargetDir(Uri crateDir) {
  final configured = Platform.environment['CARGO_TARGET_DIR'];
  if (configured == null || configured.isEmpty) {
    return crateDir.resolve('target/');
  }
  final dir = Directory(configured).isAbsolute
      ? Directory(configured).uri
      : crateDir.resolveUri(Directory(configured).uri);

  return dir.path.endsWith('/') ? dir : Uri.parse('$dir/');
}

/// The first non-empty file among [candidates], relative to [targetDir].
File? _firstBuilt(Uri targetDir, List<String> candidates) {
  for (final sub in candidates) {
    final f = File.fromUri(targetDir.resolve(sub));
    if (f.existsSync() && f.lengthSync() > 0) return f;
  }

  return null;
}

/// Installs the std library for [triple] via rustup, if rustup is present.
///
/// native/rust-toolchain.toml lists no `targets`, so only the host's std is
/// guaranteed. The host case is a fast no-op; a cross-arch desktop build (an
/// x64 slice on an arm64 Mac, say) gets its target here. Failures are ignored
/// on purpose: without rustup, cargo's own missing-target error is the clearer
/// message.
Future<void> _ensureRustTarget(String triple, String workingDirectory) async {
  try {
    await Process.run('rustup', [
      'target',
      'add',
      triple,
    ], workingDirectory: workingDirectory);
  } on ProcessException {
    // rustup not on PATH (distro cargo); let cargo report the problem.
  }
}

List<String> _cargoPaths(String? triple, String libName) => [
  if (triple != null) '$triple/release/$libName',
  'release/$libName',
];

String? _rustTriple(OS os, Architecture? arch, {bool simulator = false}) {
  final a = arch?.toString() ?? 'arm64';

  return switch ((os, a)) {
    (OS.macOS, 'arm64') => 'aarch64-apple-darwin',
    (OS.macOS, 'x64') => 'x86_64-apple-darwin',
    (OS.linux, 'arm64') => 'aarch64-unknown-linux-gnu',
    (OS.linux, 'x64') => 'x86_64-unknown-linux-gnu',
    (OS.windows, 'arm64') => 'aarch64-pc-windows-msvc',
    (OS.windows, 'x64') => 'x86_64-pc-windows-msvc',
    (OS.iOS, 'arm64') when simulator => 'aarch64-apple-ios-sim',
    (OS.iOS, 'arm64') => 'aarch64-apple-ios',
    (OS.iOS, 'x64') => 'x86_64-apple-ios',
    _ => null,
  };
}

/// Publishes [src] to [dest] without truncating [dest] in place.
///
/// `File.copySync` opens the destination `O_TRUNC`, shortening the EXISTING
/// inode. Linux allows that even for a `dlopen`ed library — `ETXTBSY` guards
/// only the running executable — so a concurrent reader of [dest] can see a
/// half-written file. `rename(2)` swaps the directory entry instead, so a
/// reader gets either the whole old file or the whole new one.
///
/// Atomic publication protects the source copy; the VM maintains its own
/// loaded copy under `.dart_tool/lib/…`.
void _publishAtomically(File src, File dest) {
  final tmp = File(
    '${dest.path}.tmp-$pid-${DateTime.now().microsecondsSinceEpoch}',
  );
  try {
    src.copySync(tmp.path);
    tmp.renameSync(dest.path);
  } on Object {
    if (tmp.existsSync()) {
      tmp.deleteSync();
    }
    rethrow;
  }
}
