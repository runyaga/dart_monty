/// The channel factory where no worker channel exists.
///
/// Internal to the package; nothing here is exported.
library;

import 'package:dart_monty/src/protocol/monty_backend.dart';
import 'package:dart_monty/src/transport/channel_factory.dart'
    show ChannelFactory;

/// The transport for a platform with no worker channel.
ChannelFactory platformChannelFactory([
  MontyBackend backend = MontyBackend.platformDefault,
]) => throw MontyBackendException(
  backend,
  'Backend unavailable on this platform.',
);
