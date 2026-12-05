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
  if (error is MontyTypingError) return error.display();
  if (error is MontyError) {
    final exc = error.exception;
    final msg = exc.message ?? '';

    return msg.isEmpty ? exc.excType : '${exc.excType}: $msg';
  }

  return '$error';
}

/// Decodes [json] into a JSON object, or throws a [FormatException].
Map<String, Object?> decodeJsonObject(String json) =>
    switch (jsonDecode(json)) {
      final Map<String, Object?> object => object,
      _ => throw const FormatException('Expected a JSON object'),
    };

/// The string at [key] in [object], or [fallback] when the key is missing or
/// null. Any other type throws a [FormatException].
String jsonStringField(
  Map<String, Object?> object,
  String key, [
  String fallback = '',
]) => jsonOptionalString(object, key) ?? fallback;

/// The string at [key] in [object], or null when the key is missing or null.
/// Any other type throws a [FormatException].
String? jsonOptionalString(Map<String, Object?> object, String key) =>
    switch (object[key]) {
      null => null,
      final String value => value,
      _ => throw FormatException('Expected a string for "$key"'),
    };

/// The number at [key] in [object] as an int, or [fallback] when the key is
/// missing or null. Any other type throws a [FormatException].
int jsonIntField(Map<String, Object?> object, String key, int fallback) =>
    switch (object[key]) {
      null => fallback,
      final num value => value.toInt(),
      _ => throw FormatException('Expected a number for "$key"'),
    };

/// Projects ordinary finite, acyclic values into JSON-compatible data. Map keys
/// are stringified and need to stay distinct.
Object? jsonSafeValue(Object? value) => switch (value) {
  null || bool() || num() || String() => value,
  final MontyClassProxy proxy => _classProxyJson(proxy),
  final MontyValue wrapped => jsonSafeValue(wrapped.dartValue),
  final List<Object?> items => items.map(jsonSafeValue).toList(),
  final Map<Object?, Object?> map => {
    for (final MapEntry(:key, :value) in map.entries)
      '$key': jsonSafeValue(value),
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

/// Runs [code] on [session], collecting printed output and duration. `value`
/// is the final expression's `MontyValue` projected into JSON, and `repr` is
/// its Dart `toString()` such as `MontyDict(2 entries)`, not Python `repr`.
/// A feed that ends in a statement returns `MontyNone()`. `prints` joins the
/// print callback's text unchanged, newlines included.
Future<Map<String, Object?>> runFeedWithPrints(
  MontySession session,
  String code, {
  Map<String, MontyValue> inputs = const {},
  Map<String, MontyValue> externalLookup = const {},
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
  } on MontyError catch (error) {
    stopwatch.stop();

    return _failure(error, error.exception.excType, prints, stopwatch);
  } on Object catch (error) {
    // A caught failure, including library ArgumentError and StateError,
    // reaches the page as data when its error text formats.
    stopwatch.stop();

    return _failure(error, error.runtimeType.toString(), prints, stopwatch);
  }
}

Map<String, Object?> _failure(
  Object error,
  String errorType,
  List<String> prints,
  Stopwatch stopwatch,
) => {
  'ok': false,
  'error': formatDemoError(error),
  'errorType': errorType,
  'prints': prints.join(),
  'durationMs': stopwatch.elapsedMicroseconds / 1000.0,
};

Future<JSString> _encodeResult(
  Future<Map<String, Object?>> Function() action,
) async {
  try {
    final payload = await action();

    return jsonEncode(payload, toEncodable: (value) => '$value').toJS;
  } on Object catch (error) {
    // A caught failure reaches the JS caller as a JSON response when its
    // error text formats and encodes.
    return jsonEncode({'ok': false, 'error': formatDemoError(error)}).toJS;
  }
}
