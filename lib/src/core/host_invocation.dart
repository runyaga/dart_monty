import 'dart:async';

import 'package:dart_monty/src/protocol/declarations/host_default.dart';

/// Owns invocation cancellation for one feed.
final class HostInvocationScope {
  /// Associates the feed with its checkout registry.
  HostInvocationScope([this._owner]);

  Object? _owner;

  /// Claims a standalone scope or checks its checkout registry.
  bool claim(Object owner) {
    _owner ??= owner;
    return identical(_owner, owner);
  }

  static final _key = Object();

  /// The feed that owns the current callback.
  static HostInvocationScope? get current =>
      Zone.current[_key] as HostInvocationScope?;

  final _pending = <_HostInvocation>{};
  bool _cancelled = false;

  /// Supplies feed ownership to every callback entry point.
  R run<R>(R Function() body) => runZoned(body, zoneValues: {_key: this});

  /// Allocates an attempt for [receiver].
  Object? invoke(
    String invocationId,
    Object? Function(HostCall) body, {
    required Object? receiver,
  }) {
    if (_cancelled) throw StateError('Host feed is cancelled');
    final call = _HostInvocation(
      invocationId,
      invocationId,
      receiver,
    );
    _pending.add(call);
    try {
      final result = body(call);
      if (result is Future<Object?>) {
        return result
            .then((value) {
              if (call.cancelled) {
                throw StateError('Host invocation is cancelled');
              }
              return value;
            })
            .whenComplete(() => _pending.remove(call));
      }
      if (call.cancelled) {
        throw StateError('Host invocation is cancelled');
      }
      _pending.remove(call);
      return result;
    } on Object {
      _pending.remove(call);
      rethrow;
    }
  }

  /// Signals cooperative cleanup once without taking retirement ownership.
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final pending = _pending.toList();
    _pending.clear();
    for (final call in pending) {
      call.cancel(null);
    }
  }
}

final class _HostInvocation implements HostCall {
  _HostInvocation(this.invocationId, this.operationId, this.receiver);

  @override
  final String invocationId;
  @override
  final String operationId;
  @override
  final Object? receiver;

  final _hooks = <void Function(Object?)>[];
  bool cancelled = false;
  Object? _reason;

  @override
  void onCancel(void Function(Object? reason) hook) {
    if (cancelled) {
      _notify(hook);
    } else {
      _hooks.add(hook);
    }
  }

  void cancel(Object? reason) {
    if (cancelled) return;
    cancelled = true;
    _reason = reason;
    final hooks = _hooks.toList();
    _hooks.clear();
    hooks.forEach(_notify);
  }

  void _notify(void Function(Object?) hook) {
    try {
      hook(_reason);
    } on Object catch (error, stack) {
      Zone.current.handleUncaughtError(error, stack);
    }
  }
}
