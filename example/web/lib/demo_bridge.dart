/// Shared JSON/interop utilities for the browser demos.
library;

import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:dart_monty/dart_monty.dart';

/// Exposes [methods] as a global object named [globalName] on `window`.
void exposeDemoApi(
  String globalName,
  Map<String, JSFunction> methods,
) {
  final api = JSObject();
  for (final MapEntry(:key, :value) in methods.entries) {
    api[key] = value;
  }
  globalContext[globalName] = api;
}

/// Wraps an async Dart action returning a JSON map into a [JSFunction].
JSFunction asyncJsonAction(Future<Map<String, Object?>> Function() action) =>
    (() => _encodeResult(action).toJS).toJS;

/// Wraps a 1-string-argument async action returning a JSON map.
JSFunction asyncJsonAction1(
  Future<Map<String, Object?>> Function(String arg) action,
) => ((JSString arg) => _encodeResult(() => action(arg.toDart)).toJS).toJS;

/// Wraps a 2-string-argument async action returning a JSON map.
JSFunction asyncJsonAction2(
  Future<Map<String, Object?>> Function(String first, String second) action,
) => ((JSString first, JSString second) => _encodeResult(
  () => action(first.toDart, second.toDart),
).toJS).toJS;

/// Formats a [MontyError] or arbitrary [Object] into a user-facing string.
String formatDemoError(Object error) {
  if (error is MontyError) {
    final exc = error.exception;
    final msg = exc.message ?? '';

    return msg.isEmpty ? exc.excType : '${exc.excType}: $msg';
  }

  return '$error';
}

/// Serializes [value] into a JSON-safe Dart representation.
Object? jsonSafeValue(Object? value) => switch (value) {
  null || bool() || num() || String() => value,
  final MontyClassProxy proxy => _classProxyJson(proxy),
  final MontyValue wrapped => jsonSafeValue(wrapped.dartValue),
  final List<Object?> items => items.map(jsonSafeValue).toList(),
  final Map<Object?, Object?> map => {
    for (final MapEntry(key: k, value: v) in map.entries)
      '$k': jsonSafeValue(v),
  },
  _ => '$value',
};

Map<String, Object?> _classProxyJson(MontyClassProxy proxy) => {
  '__class__': proxy.classType.name,
  'isDataclass': proxy.classType.isDataclass,
  'attrs': {
    for (final MapEntry(:key, :value) in proxy.attrs.entries)
      key: jsonSafeValue(value.dartValue),
  },
};

/// Runs [code] on [session], collecting printed output and duration.
Future<Map<String, Object?>> runFeedWithPrints(
  MontySession session,
  String code, {
  Map<String, MontyValue>? inputs,
  Map<String, MontyValue>? externalLookup,
  OsHandler? os,
}) async {
  final prints = <String>[];
  final stopwatch = Stopwatch()..start();
  try {
    final value = await session.feedRun(
      code,
      inputs: inputs,
      externalLookup: externalLookup,
      os: os,
      printCallback: (_, text) => prints.add(text),
    );
    stopwatch.stop();

    return {
      'ok': true,
      'value': jsonSafeValue(value),
      'repr': '$value',
      'prints': prints.join(),
      'durationMs': stopwatch.elapsedMicroseconds / 1000.0,
    };
  } on Object catch (error) {
    stopwatch.stop();

    return {
      'ok': false,
      'error': formatDemoError(error),
      'errorType': error is MontyError
          ? error.exception.excType
          : error.runtimeType.toString(),
      'prints': prints.join(),
      'durationMs': stopwatch.elapsedMicroseconds / 1000.0,
    };
  }
}

Future<JSString> _encodeResult(
  Future<Map<String, Object?>> Function() action,
) async {
  try {
    final payload = await action();

    return jsonEncode(payload, toEncodable: (value) => '$value').toJS;
  } on Object catch (error) {
    return jsonEncode({'ok': false, 'error': formatDemoError(error)}).toJS;
  }
}
