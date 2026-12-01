/// Records worker telemetry with explicit host span context.
library;

import 'package:dart_monty/src/protocol/arena_nodes.dart' show uuidString;
import 'package:dart_monty/src/protocol/proto/monty/v1/monty.pb.dart' as pb;
import 'package:dart_monty/src/transport/telemetry/telemetry.dart';
import 'package:dart_monty/src/transport/telemetry/telemetry_attributes.dart';
import 'package:dart_monty/src/transport/telemetry/telemetry_metrics.dart';
import 'package:dart_monty/src/transport/telemetry/telemetry_scalars.dart';
import 'package:dart_monty/src/transport/telemetry/telemetry_turn_metrics.dart';
import 'package:dart_monty/src/transport/telemetry/telemetry_values.dart';

part 'telemetry_requests.dart';
part 'telemetry_events.dart';

/// One checkout, with explicit span nesting independent of the current zone.
final class TelemetryRecorder {
  /// Captures the parent at checkout, but opens no span until Configure.
  TelemetryRecorder(this.bridge, this._workerPid)
    : _captured = bridge.currentContext;

  /// Installation shared by all sessions, including disabled signals.
  final TelemetryBridge bridge;

  /// Native worker id, absent in the browser.
  final int? _workerPid;

  /// Checkout's captured host context.
  final Object? _captured;
  final _scope = SessionTelemetryScope();

  /// Metrics remain independent of the span signal and its failure state.
  final _metrics = TelemetryTurnMetrics();

  _Span? _session;
  _Span? _feed;
  _Span? _pending;
  _Span? _turn;
  bool _dumpTurn = false;
  bool _sealed = false;

  Object? get _span => (_turn ?? _pending ?? _feed ?? _session)?.handle;

  /// A snapshot's entry context with the innermost suspension span current.
  Object? context(Object? entry) => bridge.contextWithSpan(entry, _span);

  /// The one callback invoker used for functions, lookups and OS handlers.
  R invoke<R>(R Function() body) => _invokeRecorded(this, body);

  /// Reset, Shutdown and death close every open span, innermost first.
  void close() => _scope.run(() {
    _metrics.close();
    _endFeed();
    _end(_session);
    _session = null;
  });

  /// Drains this checkout and refuses late protocol records.
  void seal() {
    _sealed = true;
    close();
  }

  _Span _open(String name, TelemetryAttributes attributes, {Object? parent}) =>
      _Span(
        bridge.start(name, parent ?? context(_captured), attributes.values),
      );

  void _end(_Span? span) {
    if (span != null) bridge.end(span.handle, span.attributes.values);
  }

  void _endFeed() {
    _end(_turn);
    _turn = null;
    _end(_pending);
    _pending = null;
    _end(_feed);
    _feed = null;
  }
}

extension on TelemetryRecorder {
  void _answer(String key, Rendered value) {
    final pending = _pending;
    _pending = null;
    pending?.attributes.add(key, value);
    _end(pending);
  }

  void _log(
    String body,
    TelemetryAttributes attributes, {
    bool error = false,
  }) => bridge.log(
    _span,
    error ? 'ERROR' : 'INFO',
    body,
    attributes.values,
  );
}

final class _Span {
  _Span(this.handle);
  final Object? handle;
  final attributes = TelemetryAttributes();
  int? eagerCallId;
}

/// Applies checkout attribution to transport observations in the invoking zone.
R inRecordingScope<R>(TelemetryRecorder? recorder, R Function() body) =>
    recorder == null ? body() : recorder._scope.run(body);

/// Measures a frame with the checkout identity, including during cleanup.
void recordFrame(TelemetryRecorder? recorder, int bytes, String direction) =>
    inRecordingScope(
      recorder,
      () => TelemetryMetrics.frame.attribute(bytes, 'direction', direction),
    );

R _invokeRecorded<R>(TelemetryRecorder recorder, R Function() body) =>
    inRecordingScope(
      recorder,
      () => recorder.bridge.invoke(recorder.context(recorder._captured), body),
    );
