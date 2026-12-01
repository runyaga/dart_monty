/// The turn transport between the driver and one worker.
///
/// The only backend-conditional part of the worker stack: a process pipe on
/// native, a Web Worker on the web. Both carry the same monty-proto messages,
/// one turn at a time, and both report a dead worker the same way.
///
/// Internal to the package; nothing here is exported.
library;

import 'dart:async';

import 'package:dart_monty/src/protocol/monty_error.dart';
import 'package:dart_monty/src/protocol/proto/monty/v1/monty.pb.dart' as pb;

// The crash every channel reports, and the factories that make it.
export 'package:dart_monty/src/protocol/monty_error.dart'
    show
        CrashCause,
        MontyCrashedError,
        crashedError,
        sendingRequest,
        spawnError;

/// Receives one `Print` during a turn. The turn awaits it before it reads
/// the next event, so prints are delivered one at a time, in order.
typedef PrintHandler = FutureOr<void> Function(pb.Print print);

/// One request in; zero or more `Print`s out, then exactly one turn-ending
/// event.
abstract interface class MontyChannel {
  /// Sends [request] and completes with the event that ends its turn.
  ///
  /// Each `Print` before it goes to [onPrint], whose future is awaited
  /// before the next event is read. A `FatalError`, the worker ending, or
  /// [kill] during the turn throws [MontyCrashedError], as does any later
  /// turn. One turn at a time: a second concurrent call, one from inside
  /// [onPrint] included, throws [StateError].
  Future<pb.ChildEvent> turn(pb.ParentRequest request, {PrintHandler? onPrint});

  /// Requests shutdown idempotently and kills during a turn.
  /// Close may complete before resource release.
  /// `ChannelReleaseEvidence` reports release through a separate signal.
  /// A timeout never confirms release.
  Future<void> close();

  /// Requests immediate termination idempotently on the deadline path.
  /// `InProcessChannel` does not escalate a graceful close.
  /// A turn in flight throws [MontyCrashedError] with [CrashCause.killed].
  void kill();

  /// Whether a turn can still be sent.
  bool get isAlive;
}

/// [crash] again, for a later call on a channel it ended: the same error,
/// a fresh object, so each call has its own stack trace.
MontyCrashedError repeatCrash(MontyCrashedError crash) => crashedError(
  crash.cause,
  detail: crash.detail,
  exitCode: crash.exitCode,
  stderrTail: crash.stderrTail,
  timedOut: crash.timedOut,
  context: crash.context,
);
