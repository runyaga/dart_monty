/// A worker that is starting, and the one way to abandon it.
///
/// Pure Dart: the pool holds these on every backend.
///
/// Internal to the package. Nothing here is exported.
library;

import 'dart:async';

import 'package:dart_monty/src/protocol/interpreter_lifecycle_limits.dart';
import 'package:dart_monty/src/transport/monty_channel.dart';

/// A worker being started.
abstract interface class SpawnHandle {
  /// Completes with the worker's channel once it can take a turn.
  ///
  /// Fails if the worker cannot start, and with [MontyCrashedError]
  /// ([CrashCause.killed]) if [cancel] ran first.
  Future<MontyChannel> get ready;

  /// Abandons the worker: one not yet ready is stopped and [ready] fails;
  /// one already ready is killed. Idempotent.
  void cancel();
}

/// Supplies release evidence independently of bounded channel cleanup.
abstract interface class ChannelReleaseEvidence implements MontyChannel {
  /// Completes when the interpreter resource is confirmed released.
  Future<void> get resourceRelease;

  /// Bounds cleanup by the enclosing time left.
  @override
  Future<void> close({Duration? timeout});
}

/// The [SpawnHandle] for an asynchronous channel start.
///
/// A channel that becomes ready after [cancel] is killed as it arrives, so a
/// cancelled start never leaves a worker running, whether or not the start
/// itself could be interrupted.
final class PendingSpawn implements SpawnHandle {
  /// Runs [start] now.
  PendingSpawn(Future<MontyChannel> Function(Future<void> cancelled) start) {
    // A cancelled start's failure is reported through [ready]'s own error;
    // nothing else may surface it.
    _ready.future.ignore();
    unawaited(_run(start));
  }

  final _released = Completer<void>();
  final _cancelled = Completer<void>();
  final _ready = Completer<MontyChannel>();
  MontyChannel? _channel;

  @override
  Future<MontyChannel> get ready => _ready.future;

  /// Completes when startup fails or the cancelled worker is released.
  Future<void> get resourceRelease => _released.future;

  @override
  void cancel() {
    if (_cancelled.isCompleted) return;
    _cancelled.complete();
    if (_ready.isCompleted) {
      _retire(_channel);

      return;
    }
    _ready.completeError(
      crashedError(CrashCause.killed, detail: 'the worker start was cancelled'),
      StackTrace.current,
    );
  }

  Future<void> _run(
    Future<MontyChannel> Function(Future<void> cancelled) start,
  ) async {
    final MontyChannel channel;
    try {
      channel = await start(_cancelled.future);
    } on Object catch (error, stack) {
      _released.complete();
      if (_ready.isCompleted) {
        return;
      }
      _ready.completeError(error, stack);

      return;
    }
    if (_cancelled.isCompleted) {
      _retire(channel);

      return;
    }
    _channel = channel;
    _ready.complete(channel);
  }

  void _retire(MontyChannel? channel) {
    if (channel == null) return;
    _killSafely(channel);
    unawaited(_observeRelease(channel));
  }

  Future<void> _observeRelease(MontyChannel channel) async {
    try {
      final cleanup =
          (channel is ChannelReleaseEvidence
                ? channel.close(timeout: sessionCloseLimit)
                : channel.close())
            ..ignore();
      await (channel is ChannelReleaseEvidence
          ? channel.resourceRelease
          : cleanup);
      if (!_released.isCompleted) _released.complete();
    } on Object {
      return;
    }
  }
}

void _killSafely(MontyChannel channel) {
  try {
    channel.kill();
  } on Object {
    return;
  }
}
