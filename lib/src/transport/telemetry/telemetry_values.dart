/// Upstream tracing_json.rs: bounded, tolerant rendering directly from arenas.
library;

import 'dart:convert';

import 'package:dart_monty/src/protocol/arena_nodes.dart'
    show originBuiltin, originHost;
import 'package:dart_monty/src/protocol/arena_nodes.dart' show uuidString;
import 'package:dart_monty/src/protocol/proto/monty/v1/monty.pb.dart' as pb;
import 'package:dart_monty/src/protocol/python_rules.dart'
    show parseFileMode, pythonRepr;
import 'package:dart_monty/src/protocol/values/double_text.dart';
import 'package:dart_monty/src/protocol/wire_scalars.dart';
import 'package:dart_monty/src/transport/telemetry/telemetry_scalars.dart';

part 'telemetry_json.dart';
part 'telemetry_repr.dart';

/// Upstream's per-attribute UTF-8 byte limit.
const int telemetryAttributeLimit = 64 * 1024;

/// Value and whether any rendering was truncated.
typedef Rendered = ({Object value, bool cut});

/// Caps raw text on a UTF-8 boundary without copying its unbounded suffix.
Rendered telemetryText(String text) => _text(text, telemetryAttributeLimit);

typedef _RenderedText = ({String value, bool cut});

_RenderedText _text(String text, int limit) {
  var bytes = 0;
  var units = 0;
  for (final rune in text.runes) {
    final width = switch (rune) {
      <= 0x7f => 1,
      <= 0x7ff => 2,
      <= 0xffff => 3,
      _ => 4,
    };
    if (bytes + width > limit) {
      return (value: text.substring(0, units), cut: true);
    }
    bytes += width;
    units += rune > 0xffff ? 2 : 1;
  }

  return (value: text, cut: false);
}

/// Scalars keep their OTel types; compound values are bounded JSON text.
Rendered telemetryValue(pb.Arena arena, int id) {
  final node = arena.nodes.elementAtOrNull(id);
  if (node == null) return (value: '<missing>', cut: false);

  return switch (node.whichKind()) {
    pb.MontyNode_Kind.boolean => (value: node.boolean, cut: false),
    pb.MontyNode_Kind.int_5 => (
      value: telemetryInteger(intOfNode(node)),
      cut: false,
    ),
    pb.MontyNode_Kind.float => (value: _finite(floatOfNode(node)), cut: false),
    pb.MontyNode_Kind.str => telemetryText(node.str),
    pb.MontyNode_Kind.bytes => telemetryBytes(node.bytes),
    _ => _json((writer) => _ArenaJson(arena.nodes, writer).node(id)),
  };
}

/// Python bytes repr content, without b and quotes, as Logfire records it.
Rendered telemetryBytes(List<int> bytes) {
  final head = bytes.take(telemetryAttributeLimit).toList();
  final rendered = telemetryText(_bytesContent(head));

  return (
    value: rendered.value,
    cut: rendered.cut || head.length < bytes.length,
  );
}

Object _finite(double value) {
  if (value.isFinite) return value;

  return _nonFinite(value);
}

String _nonFinite(double value) {
  if (value.isNaN) return 'nan';

  return value > 0 ? 'inf' : '-inf';
}

/// Root references as a JSON sequence.
Rendered telemetrySequence(pb.Arena arena, Iterable<int> ids) =>
    _json((writer) => _ArenaJson(arena.nodes, writer).sequence(ids));

/// Root references as a JSON dict, including non-string keys.
Rendered telemetryPairs(pb.Arena arena, Iterable<pb.NodePair> pairs) =>
    _json((writer) => _ArenaJson(arena.nodes, writer).pairs(pairs));

/// Named feed inputs as a JSON object.
Rendered telemetryInputs(pb.Feed feed) => _json((writer) {
  final arena = _ArenaJson(feed.values.nodes, writer);
  writer.object(
    feed.inputs.map((input) => (input.name, () => arena.node(input.value))),
  );
});

/// A bounded JSON list of requirements or call ids.
Rendered telemetryList(Iterable<Object> values) => _json(
  (writer) => writer.sequence(
    values.map(
      (value) =>
          () => writer.scalar(value),
    ),
  ),
);

/// Host results are typed values, or upstream's descriptive text.
Rendered telemetryResult(pb.ExtFunctionResult result, pb.Arena arena) =>
    switch (result.whichKind()) {
      pb.ExtFunctionResult_Kind.returnValue => telemetryValue(
        arena,
        result.returnValue,
      ),
      pb.ExtFunctionResult_Kind.error => telemetryRaised(result.error),
      pb.ExtFunctionResult_Kind.future => (
        value: 'future ${result.future}',
        cut: false,
      ),
      pb.ExtFunctionResult_Kind.notFound => telemetryText(
        'not found: ${result.notFound}',
      ),
      pb.ExtFunctionResult_Kind.notHandled => (
        value: 'not handled',
        cut: false,
      ),
      pb.ExtFunctionResult_Kind.moduleFile => telemetryText(
        'module file: ${result.moduleFile.path}',
      ),
      pb.ExtFunctionResult_Kind.notSet => (value: '<missing>', cut: false),
    };

/// Host-raised exception text.
Rendered telemetryRaised(pb.RaisedException error) => telemetryJoined([
  'raise ',
  error.excType,
  if (error.hasMessage()) ...[': ', error.message],
]);

/// Capped formatted text, without materializing unbounded intermediate strings.
Rendered telemetryJoined(Iterable<String> parts) {
  final output = StringBuffer();
  var remaining = telemetryAttributeLimit;
  for (final part in parts) {
    final rendered = _text(part, remaining);
    final text = rendered.value;
    output.write(text);
    if (rendered.cut) return (value: output.toString(), cut: true);
    remaining -= utf8.encode(text).length;
  }

  return (value: output.toString(), cut: false);
}
