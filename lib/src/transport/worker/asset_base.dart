/// Where the browser worker's script and module are served from.
///
/// Pure Dart, so the search order is tested on every backend.
///
/// Internal to the package; nothing here is exported.
library;

import 'package:dart_monty/src/protocol/monty_error.dart';

/// The worker assets in a Flutter web build, which serves a package's
/// declared assets under `assets/packages/<package>/<path>`.
// worker_pool_test.dart checks the Flutter asset search order.
// ignore: unnecessarily-public-code
const String flutterAssetBase = 'assets/packages/dart_monty/lib/assets';

/// The worker assets as `dart test` and a plain Dart web build serve them:
/// the package's lib/ under `packages/<package>/`.
// worker_pool_test.dart checks the package asset fallback.
// ignore: unnecessarily-public-code
const String packageAssetBase = 'packages/dart_monty/assets';

/// The asset bases [resolveAssetBase] tries, in order.
// channel_factory_web_test.dart checks every attempted asset URL.
// ignore: unnecessarily-public-code
const List<String> assetBases = [flutterAssetBase, packageAssetBase];

/// The worker script under [base].
String workerScriptUrl(String base) => '$base/dart_monty_worker.js';

/// The worker module under [base].
String workerWasmUrl(String base) => '$base/dart_monty_worker.wasm';

/// The first of [assetBases] whose worker script [exists]; throws a spawn
/// failure ([spawnError]) naming every URL tried when none does.
Future<String> resolveAssetBase(
  Future<bool> Function(String url) exists,
) async {
  for (final base in assetBases) {
    if (await exists(workerScriptUrl(base))) return base;
  }

  throw spawnError(
    'No dart_monty worker assets found. Tried: '
    '${assetBases.map(workerScriptUrl).join(', ')}. Pass the asset base '
    'as workerLocation.',
  );
}
