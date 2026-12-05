/// Provides the manifest bundled with this package.
library;

import 'package:dart_monty/src/transport/worker/worker_manifest.dart';

/// The manifest of the worker release assets this package version installs.
///
/// An empty `targets` map means no prebuilt worker is published.
///
/// Release publication fills this manifest with verified same-tag hashes.
// The manifest declaration carries the package release identity.
// ignore: unnecessarily-public-code
const workerManifestJson =
    '{"schema":1,"version":"v0.160.0-dev.1","targets":{}}';

/// The parsed manifest bundled with this package.
final bundledWorkerManifest = WorkerManifest.fromJson(workerManifestJson);

/// Default GitHub release mirror template for worker archives.
///
/// `{tag}` comes from [WorkerManifest.version], `{target}` names the host,
/// and `{archive}` names the archive file. A configured mirror overrides this
/// default.
// The mirror template identifies the default worker release location.
// ignore: unnecessarily-public-code, unused-code
const defaultWorkerMirrorTemplate =
    'https://github.com/runyaga/dart_monty/releases/download/{tag}/{archive}';
