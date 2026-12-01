/// The browser channel factory: a Web Worker per channel, all sharing one
/// compiled module per asset base.
///
/// The module cache lives for the page and is keyed by asset base. Every Web
/// Worker uses the cached module for its base, including Workers from other
/// pools. Module and Worker lifetimes are separate. Each channel owns one
/// Worker, while the module remains cached for the next start.
///
/// Nothing in this library is exported from the package.
library;

import 'dart:js_interop';

import 'package:dart_monty/src/protocol/monty_backend.dart';
import 'package:dart_monty/src/transport/channel_factory.dart'
    show ChannelFactory;
import 'package:dart_monty/src/transport/monty_channel.dart';
import 'package:dart_monty/src/transport/spawn_handle.dart';
import 'package:dart_monty/src/transport/worker/asset_base.dart';
import 'package:dart_monty/src/transport/worker_channel.dart';

final _caches = <String, WasmModuleCache>{};
Future<String>? _found;

/// The browser transport: one Web Worker per channel.
ChannelFactory platformChannelFactory([
  MontyBackend backend = MontyBackend.platformDefault,
]) => switch (backend) {
  MontyBackend.platformDefault ||
  MontyBackend.browser => const _ChannelFactoryWeb(Isolation.webWorker),
  _ => throw MontyBackendException(
    backend,
    'Backend unavailable on this platform.',
  ),
};

final class _ChannelFactoryWeb implements ChannelFactory {
  const _ChannelFactoryWeb(this.isolation);

  @override
  final Isolation isolation;

  /// Starts a Web Worker from the selected asset base.
  ///
  /// A null [workerLocation] resolves the asset base once per page. If a
  /// caller cancels before the Worker greeting, that Worker terminates. A
  /// closed channel leaves its compiled module in the page cache.
  @override
  SpawnHandle open({String? workerLocation}) => PendingSpawn((cancelled) async {
    final base = workerLocation ?? await (_found ??= _findBase());
    final cache = _caches.putIfAbsent(
      base,
      () => WasmModuleCache(workerWasmUrl(base)),
    );

    return WorkerChannel.spawn(
      cache,
      workerUrl: workerScriptUrl(base),
      // Tests force the fallback through the same parameter.
      forceNoJspi: false,
      cancelled: cancelled,
    );
  });

  /// Null: a Web Worker has no process id.
  @override
  int? pid(MontyChannel _) => null;

  /// `navigator.hardwareConcurrency`, or 4 when the browser hides it.
  @override
  int defaultMaxProcesses() {
    final count = _hardwareConcurrency;

    return count == null || count < 1 ? 4 : count;
  }
}

Future<String> _findBase() async {
  try {
    return await resolveAssetBase(workerScriptServed);
  } on Object {
    // A failed search is not cached: a later start tries again.
    _found = null;
    rethrow;
  }
}

@JS('navigator.hardwareConcurrency')
external int? get _hardwareConcurrency;
