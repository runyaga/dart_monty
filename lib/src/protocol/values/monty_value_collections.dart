part of 'monty_value.dart';

// ---------------------------------------------------------------------------
// Collections
// ---------------------------------------------------------------------------

/// Represents a Python `bytes` value.
@immutable
final class MontyBytes extends MontyValue {
  /// Creates a [MontyBytes] with the given byte [value].
  MontyBytes(List<int> value) : value = _ownedBytes(value);

  /// The underlying list of byte values.
  final Uint8List value;

  @override
  Uint8List toDart() => dartValue;

  @override
  Uint8List get dartValue => value;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is MontyBytes && _deepEq.equals(other.value, value));

  @override
  int get hashCode => _deepEq.hash(value);

  @override
  String toString() => 'MontyBytes(${value.length} bytes)';

  @override
  Map<String, Object?> _toJson() => {'__type': 'bytes', 'value': value};
}

Uint8List _ownedBytes(List<int> value) {
  final owned = Uint8List(value.length);
  var index = 0;
  for (final byte in value) {
    if (index == owned.length) throw ConcurrentModificationError(value);
    if (byte < 0 || byte > 255) {
      throw ArgumentError.value(
        value,
        'value',
        'byte $byte at index $index is outside 0..255',
      );
    }
    owned[index++] = byte;
  }
  if (index != owned.length) throw ConcurrentModificationError(value);

  return owned.asUnmodifiableView();
}

/// Represents a Python `list` value.
@immutable
final class MontyList extends MontyValue {
  /// Creates a [MontyList] with the given [items].
  MontyList(List<MontyValue> items) : items = List.unmodifiable(items);

  /// The list of [MontyValue] items.
  final List<MontyValue> items;

  @override
  int get _graphKind => _kList;

  // toJson, dartValue, == and hashCode walk the value as a graph: a node
  // shared by several parents is visited once, deep nesting cannot overflow
  // the stack, and a value that contains itself is a StateError (except that
  // it equals itself). See monty_value_graph.dart.

  @override
  List<Object?> toDart() => dartValue;

  @override
  List<Object?> get dartValue =>
      _MontyValueGraph.nodeDartValue(this) as List<Object?>;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is MontyList && _MontyValueGraph.equals(this, other));

  @override
  int get hashCode => _MontyValueGraph.hash(this);

  @override
  String toString() => 'MontyList(${items.length} items)';
}

/// Represents a Python `tuple` value.
@immutable
final class MontyTuple extends MontyValue {
  /// Creates a [MontyTuple] with the given [items].
  MontyTuple(List<MontyValue> items) : items = List.unmodifiable(items);

  /// The list of [MontyValue] items in the tuple.
  final List<MontyValue> items;

  @override
  int get _graphKind => _kTuple;

  @override
  List<Object?> toDart() => dartValue;

  @override
  List<Object?> get dartValue =>
      _MontyValueGraph.nodeDartValue(this) as List<Object?>;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      ((other is MontyTuple || other is MontyNamedTuple) &&
          _MontyValueGraph.equals(this, other));

  @override
  int get hashCode => _MontyValueGraph.hash(this);

  @override
  String toString() => 'MontyTuple(${items.length} items)';
}

/// Represents a Python `dict` value.
///
/// Holds insertion-ordered `(key, value)` pairs. Python allows any hashable
/// key, so keys are [MontyValue]s.
///
/// The internal JSON projection uses `{"__type": "dict", "value": {…}}` for
/// string keys and `{"__type": "dict", "entries": [[k, v], …]}` otherwise.
/// The transport uses one protobuf dictionary representation for both.
/// Equality is independent of insertion order.
///
/// Keys compare as Python's do: `{1: 'a'}` and `{True: 'a'}` are the same
/// dict. A dict built here with two equal keys compares as the dict Python
/// builds from the same pairs: the first key, with the last value.
@immutable
final class MontyDict extends MontyValue {
  /// Creates a [MontyDict] from insertion-ordered [pairs].
  MontyDict(List<(MontyValue, MontyValue)> pairs)
    : pairs = List.unmodifiable(pairs);

  /// The (key, value) pairs, in Python insertion order.
  final List<(MontyValue, MontyValue)> pairs;

  /// A `Map<String, Object?>` when every key is a string, else a list of
  /// two-element `[key, value]` lists.
  ///
  /// The Dart projection depends on key type. Both shapes represent
  /// [MontyDict].
  /// Stringifying keys merges distinct Python keys: `{1: 'a'}` and
  /// `{'1': 'b'}` would collapse into one map entry and silently lose the
  /// other. The pair list preserves both.
  @override
  Object toDart() => dartValue;

  @override
  Object get dartValue => _MontyValueGraph.nodeDartValue(this);

  // Order-insensitive, matching the sandbox: each key with the value it keeps
  // (Python's construction: equal keys collapse to the first, holding the
  // last value). Commutative hash over those entries, so equal dicts hash
  // equally whatever order their pairs arrived in.
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is MontyDict && _MontyValueGraph.equals(this, other));

  @override
  int get hashCode => _MontyValueGraph.hash(this);

  @override
  String toString() => 'MontyDict(${pairs.length} entries)';
}

/// Represents a Python `set` value.
@immutable
final class MontySet extends MontyValue {
  /// Creates a [MontySet] with the given [items].
  MontySet(List<MontyValue> items) : items = List.unmodifiable(items);

  /// The list of [MontyValue] items in the set.
  final List<MontyValue> items;

  @override
  int get _graphKind => _kSet;

  @override
  List<Object?> toDart() => dartValue;

  @override
  List<Object?> get dartValue =>
      _MontyValueGraph.nodeDartValue(this) as List<Object?>;

  @override
  // Order-insensitive, matching the sandbox. `crates/monty/src/types/set.rs`
  // compares sets with a length check plus a per-element `contains` (:412),
  // and hashes a frozenset by XORing element hashes because "XOR is
  // commutative, so the hash is independent of insertion order" (:1435).
  // Comparing `items` as a LIST contradicted both: `{1, 2}` and `{2, 1}` --
  // the same set in Python -- were unequal, and hashed differently.
  //
  // This is the same defect the two dict classes had (see [MontyDict]); the
  // sets were simply left behind when that one was fixed. A set built here
  // with two equal members compares as the set Python builds from them: by
  // its distinct members, and a set equals a frozenset of the same members.
  //
  // `+` over the distinct members' hashes: equal sets sum the same hashes,
  // whatever duplicates either was built with. Each element hash is mixed
  // before the sum, so small consecutive element hashes
  // rarely collide.
  bool operator ==(Object other) =>
      identical(this, other) ||
      ((other is MontySet || other is MontyFrozenSet) &&
          _MontyValueGraph.equals(this, other));

  @override
  int get hashCode => _MontyValueGraph.hash(this);

  @override
  String toString() => 'MontySet(${items.length} items)';
}

/// Represents a Python `frozenset` value.
@immutable
final class MontyFrozenSet extends MontyValue {
  /// Creates a [MontyFrozenSet] with the given [items].
  MontyFrozenSet(List<MontyValue> items) : items = List.unmodifiable(items);

  /// The list of [MontyValue] items in the frozen set.
  final List<MontyValue> items;

  @override
  int get _graphKind => _kFrozenSet;

  @override
  List<Object?> toDart() => dartValue;

  @override
  List<Object?> get dartValue =>
      _MontyValueGraph.nodeDartValue(this) as List<Object?>;

  @override
  // Order-insensitive, matching the sandbox. `crates/monty/src/types/set.rs`
  // compares sets with a length check plus a per-element `contains` (:412),
  // and hashes a frozenset by XORing element hashes because "XOR is
  // commutative, so the hash is independent of insertion order" (:1435).
  // Comparing `items` as a LIST contradicted both: `{1, 2}` and `{2, 1}` --
  // the same set in Python -- were unequal, and hashed differently.
  //
  // This is the same defect the two dict classes had (see [MontyDict]); the
  // sets were simply left behind when that one was fixed. A set built here
  // with two equal members compares as the set Python builds from them: by
  // its distinct members, and a set equals a frozenset of the same members.
  //
  // `+` over the distinct members' hashes: equal sets sum the same hashes,
  // whatever duplicates either was built with. Each element hash is mixed
  // before the sum, so small consecutive element hashes
  // rarely collide.
  bool operator ==(Object other) =>
      identical(this, other) ||
      ((other is MontyFrozenSet || other is MontySet) &&
          _MontyValueGraph.equals(this, other));

  @override
  int get hashCode => _MontyValueGraph.hash(this);

  @override
  String toString() => 'MontyFrozenSet(${items.length} items)';
}
