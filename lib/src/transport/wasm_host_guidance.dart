import 'package:dart_monty/src/transport/worker/worker_manifest.dart';

/// Selects wasm host guidance from the published host keys in [manifest].
String wasmHostMissingMessage(WorkerManifest manifest, String hostKey) =>
    manifest.wasmHosts.containsKey(hostKey)
    ? 'The wasm host is not installed. Set build_wasm_host: true under '
          'hooks.user_defines.dart_monty in the root pubspec.yaml.'
    : 'No prebuilt wasm host is published for this target in this release. '
          'Set DMW_HOST_LIBRARY to the path of a locally built host.';
