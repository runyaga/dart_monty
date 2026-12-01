import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:dart_monty/src/protocol/arena_writer.dart';
import 'package:dart_monty/src/protocol/host_objects.dart' show HostObjects;
import 'package:dart_monty/src/protocol/monty_snapshot.dart'
    show ExternalException;
import 'package:dart_monty/src/protocol/python_rules.dart'
    show
        hasUnpairedSurrogate,
        isValidIdentifier,
        moduleNameError,
        parseFileMode,
        purePosixPath,
        pythonRepr;
import 'package:dart_monty/src/protocol/values/double_text.dart';
import 'package:dart_monty/src/protocol/values/value_graph_budget.dart';
import 'package:meta/meta.dart';

part 'host_class.dart';
part 'monty_value_collections.dart';
part 'monty_value_datetime.dart';
part 'monty_value_graph.dart';
part 'monty_value_scalars.dart';
part 'monty_value_structured.dart';

const _deepEq = DeepCollectionEquality();

FutureOr<MontyValue> Function(
  List<MontyValue> args,
  Map<String, MontyValue> kwargs,
)
_parityAdapter(
  FutureOr<Object?> Function(
    List<MontyValue> args,
    Map<String, MontyValue> kwargs,
  )
  fn,
) =>
    (args, kwargs) => _parityResult(fn(args, kwargs), validate: true);

FutureOr<MontyValue> _parityResult(
  FutureOr<Object?> result, {
  required bool validate,
}) => result is Future<Object?>
    ? _laterFromDart(result, validate: validate)
    : _parityValue(result, validate: validate);

Future<MontyValue> _laterFromDart(
  Future<Object?> result, {
  required bool validate,
}) async => _parityValue(await result, validate: validate);

/// A typed representation of a Python value crossing the Rust-Dart boundary.
///
/// Each subclass corresponds to a Python type. Use pattern matching:
/// ```dart
/// final value = await session.feedRun(code);
/// switch (value) {
///   case MontyInt(:final value): print('int: $value');
///   case MontyString(:final value): print('str: $value');
///   case MontyList(:final items): print('list of ${items.length}');
///   case MontyNone(): print('None');
///   default: print(value);
/// }
/// ```
///
/// Equality is Python's: the numeric classes ([MontyBool], [MontyInt],
/// [MontyBigInt], [MontyFloat], [MontyComplex]) compare and hash as Python's
/// numbers do, so `MontyBool(true) == MontyInt(1)`.
sealed class MontyValue {
  const MontyValue();

  /// Converts a native Dart value into the appropriate [MontyValue] subclass.
  ///
  /// Handles:
  /// - `MontyValue` instances (passed through)
  /// - `null`, `bool`, `int`, `double`, `String`
  /// - `DateTime` (→ an aware [MontyDateTime] at its instant, to the
  ///   microsecond, with its UTC offset: zero for a UTC `DateTime`)
  /// - `Uint8List` (→ [MontyBytes])
  /// - `List` (elements recursively converted)
  /// - `Map` (keys and values recursively converted)
  ///
  /// `-0.0` and the infinities become [MontyFloat] on every backend. Other
  /// integral doubles are ambiguous on dart2js, where they pass `is int`.
  /// Pass a [MontyFloat] when the type matters there.
  ///
  /// The conversion does not recurse, so nesting depth is not limited by the
  /// stack. A `List` or `Map` reached twice becomes one value, shared in the
  /// result. One that contains itself is an [ArgumentError].
  /// The map that a typed wrapper's `dartValue` returns is an [ArgumentError]:
  /// pass the [MontyValue] itself. A map built by the caller is a dict,
  /// whatever its keys.
  factory MontyValue.fromDart(Object? value) =>
      _MontyValueGraph.fromDart(value);

  /// Rejects containers because the graph walker projects their children.
  Object? _toJson() =>
      throw StateError('unreachable: container in leaf projection');

  /// Projects this value into Dart according to its value family.
  ///
  /// Scalars return primitives or [BigInt]. Collections unwrap their elements
  /// into lists or maps, with non-string dictionary keys represented as pairs.
  /// Dates and datetimes return [DateTime], and timedeltas return [Duration].
  /// Times and sentinels represent themselves. Host wrappers expose their
  /// wrapped objects. Typed values can return primitives, Dart values, the
  /// [MontyValue] itself, or tagged maps. [MontyValue.fromDart] rejects tagged
  /// maps, so pass the [MontyValue] itself back.
  Object? get dartValue;

  /// What the identity-aware walk treats this value as. Containers and
  /// fixed-size leaves override it. MontyDict, at its method-count limit, is
  /// recognised here instead.
  int get _graphKind => this is MontyDict ? _kDict : _kPayload;
}
