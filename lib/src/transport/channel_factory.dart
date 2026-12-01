/// Selects process, browser or in-process channels for a pool.
///
/// The file declares the `ChannelFactory` interface and holds the
/// conditional export.
/// Each platform file offers one `platformChannelFactory` factory that
/// returns it.
///
/// Internal to the package. Nothing here is exported.
library;

import 'package:dart_monty/src/protocol/monty_backend.dart';
import 'package:dart_monty/src/transport/monty_channel.dart';
import 'package:dart_monty/src/transport/spawn_handle.dart';

export 'channel_factory_stub.dart'
    if (dart.library.io) 'channel_factory_io.dart'
    if (dart.library.js_interop) 'channel_factory_web.dart';

/// How one platform starts workers and reports their capacity.
abstract interface class ChannelFactory {
  /// The isolation provided by this factory's workers.
  abstract final Isolation isolation;

  /// Starts a worker: the one at [workerLocation], or the platform's own.
  SpawnHandle open({String? workerLocation});

  /// The worker's process id, or null when the platform has none.
  int? pid(MontyChannel channel);

  /// The number of workers this platform may run at once.
  int defaultMaxProcesses();
}
