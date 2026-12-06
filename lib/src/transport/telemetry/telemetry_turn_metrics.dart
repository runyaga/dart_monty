/// Independent metric state machine from upstream telemetry/metrics.rs.
library;

import 'dart:convert';

import 'package:dart_monty/src/protocol/proto/monty/v1/monty.pb.dart' as pb;
import 'package:dart_monty/src/transport/telemetry/telemetry_metrics.dart';

part 'telemetry_metric_requests.dart';
part 'telemetry_metric_events.dart';

enum _Turn {
  configure('configure'),
  load('load'),
  reset('reset'),
  dump('dump'),
  installDependencies('install_dependencies');

  const _Turn(this.label);

  final String label;
}

enum _SuspensionKind {
  function('function'),
  os('os'),
  nameLookup('name_lookup'),
  futures('futures');

  const _SuspensionKind(this.label);

  final String label;
}

enum _Outcome {
  ok('ok'),
  complete('complete'),
  error('error'),
  typingError('typing_error'),
  fatalError('fatal_error'),
  shutdown('shutdown'),
  value('value'),
  future('future'),
  notFound('not_found'),
  notHandled('not_handled'),
  moduleFile('module_file'),
  missing('missing'),
  aborted('aborted'),
  resolved('resolved'),
  undefined('undefined');

  const _Outcome(this.label);

  final String label;
}

/// One worker's execution clock, housekeeping turn and outstanding suspension.
final class TelemetryTurnMetrics {
  Stopwatch? _feed;
  bool _runActive = false;
  (_Turn, Stopwatch)? _turn;
  BigInt _reported = BigInt.zero;
  _Suspension? _pending;

  /// A worker disappearing abandons its host round-trip without timing it.
  void close() => _takePending();

  void _endTurn(_Outcome outcome) {
    final turn = _turn;
    _turn = null;
    if (turn case (final kind, final clock)) {
      TelemetryMetrics.turn.elapsed(clock, {
        'turn': kind.label,
        'outcome': outcome.label,
      });
    }
  }

  void _endRun(_Outcome outcome, pb.ChildEvent event) {
    _runActive = false;
    _takePending();
    _endTurn(outcome);
    final feed = _feed;
    _feed = null;
    if (feed != null) {
      TelemetryMetrics.run.elapsed(feed, {'outcome': outcome.label});
    }
    final total = _unsignedMicros(event);
    final delta = total > _reported ? total - _reported : BigInt.zero;
    if (total > _reported) _reported = total;
    TelemetryMetrics.execution.record(delta.toDouble() / 1000000);
  }

  void _terminal(_Outcome outcome, pb.ChildEvent event) {
    if (_runActive) {
      _endRun(outcome, event);
    } else {
      _endTurn(outcome);
    }
  }

  void _suspend(_SuspensionKind kind, {String? function, int? eagerId}) {
    if (_turn?.$1 == _Turn.load) _endTurn(_Outcome.ok);
    _runActive = true;
    TelemetryMetrics.suspensions.record(1, {'kind': kind.label});
    _takePending();
    _pending = _Suspension(kind, function, eagerId);
    TelemetryMetrics.suspended.record(1);
  }

  _Suspension? _takePending() {
    final pending = _pending;
    _pending = null;
    if (pending != null) TelemetryMetrics.suspended.record(-1);

    return pending;
  }

  void _answer(_Outcome outcome) {
    final pending = _takePending();
    if (pending == null) return;
    TelemetryMetrics.call.elapsed(pending.clock, {
      'kind': pending.kind.label,
      'outcome': outcome.label,
      'function': ?pending.function,
    });
  }
}

final class _Suspension {
  _Suspension(this.kind, this.function, this.eagerId);

  final _SuspensionKind kind;
  final String? function;
  final int? eagerId;
  final clock = Stopwatch()..start();
}

_Outcome _extOutcome(pb.ExtFunctionResult result) =>
    switch (result.whichKind()) {
      pb.ExtFunctionResult_Kind.returnValue => _Outcome.value,
      pb.ExtFunctionResult_Kind.error => _Outcome.error,
      pb.ExtFunctionResult_Kind.future => _Outcome.future,
      pb.ExtFunctionResult_Kind.notFound => _Outcome.notFound,
      pb.ExtFunctionResult_Kind.notHandled => _Outcome.notHandled,
      pb.ExtFunctionResult_Kind.moduleFile => _Outcome.moduleFile,
      pb.ExtFunctionResult_Kind.notSet => _Outcome.missing,
    };

BigInt _unsignedMicros(pb.ChildEvent event) =>
    BigInt.parse(event.totalExecutionMicros.toStringUnsigned());
