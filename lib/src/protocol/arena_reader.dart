/// Values from the worker: a monty-proto `Arena` to [MontyValue].
///
/// An arena is a flat list of nodes in post-order: a container holds the
/// indexes of its children, every child index is lower than its holder's, and
/// a value referenced twice is one node referenced twice. Like upstream's
/// Python decoder (monty-proto 1.1.0, `python/decode.rs`), the reader builds
/// every node once, in arena order, so a sub-list shared by two parents
/// decodes to one Dart object, and nesting depth costs no call stack.
///
/// It is exactly as strict as upstream, and no stricter. Upstream checks an
/// arena in three stages, and so does the reader, with upstream's messages:
///
/// 1. each node on its own (`arena_nodes.dart`), every node, reachable or
///    not;
/// 2. the references: every child below its holder, and every class
///    instance's class a class `type` node;
/// 3. the Python objects built from the nodes: dict keys and set members
///    hashable and collapsed as Python collapses them, named tuples with valid
///    names and lengths, timedeltas within 999999999 days
///    (`python_rules.dart`, `python_keys.dart`).
///
/// A [FormatException] from any stage is stored and thrown by every later
/// read. Values are built lazily, so a stage-3 failure escapes the first read
/// instead of the originating turn. A [StateError] indicates an
/// internal package inconsistency.
///
/// Every upstream kind decodes to the matching [MontyValue] representation.
/// The decoder preserves upstream's value conversions, path normalization,
/// builtin proxies, and payload-less exception fallback.
///
/// A class `type` node decodes to the [ClassType] the session registered
/// under its id, else to a [MontyClassTypeProxy]; a class instance node to
/// the registered [ClassInstance], else to a [MontyClassProxy] (upstream
/// returns the registered object itself; the wrapper carries it).
///
/// A module node decodes to the [ExternalModule] the sandbox sent: the id
/// it imported with, no stubs, and its attributes as the sandbox's values
/// (a declared function resolves through checkout lookup, a raw function
/// comes back as its name, and a submodule as a module).
///
/// Internal to the package; nothing here is exported.
library;

import 'package:dart_monty/src/protocol/arena_nodes.dart';
import 'package:dart_monty/src/protocol/proto/monty/v1/monty.pb.dart' as pb;
import 'package:dart_monty/src/protocol/python_keys.dart';
import 'package:dart_monty/src/protocol/python_rules.dart';
import 'package:dart_monty/src/protocol/values/monty_value.dart';
import 'package:dart_monty/src/protocol/wire_scalars.dart';
import 'package:fixnum/fixnum.dart';

/// Where class and instance nodes may resolve to the wrappers the host
/// registered, instead of to proxies.
///
/// The reader calls `classType` with the id of every class `type` node and
/// `instance` with the id of every class instance node, in arena order, as
/// upstream's decoder consults its instance store. A result is what the
/// node decodes to; for a class, only where it is reached as a value. An
/// instance whose class is registered but which is not itself registered
/// still decodes to a plain proxy.
///
/// A registered object is hashable as a dict key or set member, by the
/// wrapped object's own `==` and `hashCode`.
typedef HostObjectLookup = ({
  MontyValue? Function(String classId) classType,
  MontyValue? Function(String instanceId) instance,
  ExternalFunction? Function(String name) callable,
});

/// Reads values out of one arena.
///
/// The whole arena is checked and built on the first read; two roots naming
/// the same node give the identical Dart object.
final class ArenaReader {
  /// Reads [arena] with optional host lookup.
  ArenaReader(pb.Arena arena, {HostObjectLookup? hosts})
    : _nodes = arena.nodes,
      _hosts = hosts;

  final List<pb.MontyNode> _nodes;
  final HostObjectLookup? _hosts;

  /// Stages 1 and 2 passed.
  bool _checked = false;

  /// What each node built to, once stage 3 has run.
  List<Object>? _built;

  /// The failure of a stage that ran over the whole arena, thrown again on
  /// every later read.
  (Object, StackTrace)? _failure;

  /// The value rooted at node [index].
  ///
  /// Throws [FormatException] for an arena upstream rejects, or an [index]
  /// outside it.
  MontyValue operator [](int index) {
    checkRoots([index]);
    final built = _built ??= _guarded<List<Object>>(
      () => _Builder(_nodes, _hosts, {}).build(),
    );

    return _valueIn(built, index);
  }

  /// Runs stages 1 and 2 over the whole arena, then checks that each of
  /// [roots] names one of its nodes, as upstream's conversion of a message's
  /// arena and roots does (`into_graph`, `check_roots`). Builds no value.
  ///
  /// Throws [FormatException] with upstream's message for the first failure.
  void checkRoots(Iterable<int> roots) {
    if (_failure case (final error, final stack)) {
      Error.throwWithStackTrace(error, stack);
    }
    _guarded(() {
      if (!_checked) {
        _nodes.forEach(checkNode);
        for (var i = 0; i < _nodes.length; i++) {
          _checkReferences(i);
        }
        _checked = true;
      }
    });
    for (final index in roots) {
      if (index < 0 || index >= _nodes.length) {
        throw FormatException(
          'invalid value for Arena: value root $index is out of range for an '
          'arena of ${_nodes.length} nodes',
        );
      }
    }
  }

  T _guarded<T>(T Function() stage) {
    try {
      return stage();
    } on Object catch (error, stack) {
      _failure = (error, stack);
      rethrow;
    }
  }

  /// Stage 2 for node [i]: upstream's `MontyGraph::check_node`.
  void _checkReferences(int i) {
    final node = _nodeAt(_nodes, i);
    for (final child in _children(node)) {
      if (child >= i) {
        throw FormatException(
          'invalid value for Arena: value node $i references node $child, '
          'which is not below it',
        );
      }
    }
    if (node.whichKind() == pb.MontyNode_Kind.classInstance &&
        !_isClassNode(_nodeAt(_nodes, node.classInstance.classType))) {
      throw FormatException(
        'invalid value for Arena: class instance node $i does not point at a '
        'class type',
      );
    }
  }
}

/// Node [i] of [built] as a value: a class node as a value is its
/// registered wrapper or its proxy.
MontyValue _valueIn(List<Object> built, int i) => switch (_builtAt(built, i)) {
  _ClassNode(:final asValue) => asValue,
  final other => other as MontyValue,
};

/// Node [i] of [built], which stage 2 placed below the node reading it.
Object _builtAt(List<Object> built, int i) =>
    built.elementAtOrNull(i) ?? (throw StateError('node $i is not built'));

/// Node [i] of [nodes], whose index the arena has checked.
pb.MontyNode _nodeAt(List<pb.MontyNode> nodes, int i) =>
    nodes.elementAtOrNull(i) ?? (throw StateError('node $i is not checked'));

bool _isClassNode(pb.MontyNode node) =>
    node.whichKind() == pb.MontyNode_Kind.type &&
    node.type.origin != originBuiltin;

/// A node's children in upstream's `for_each_child` order.
List<int> _children(pb.MontyNode node) => switch (node.whichKind()) {
  pb.MontyNode_Kind.list => node.list.items,
  pb.MontyNode_Kind.tuple => node.tuple.items,
  pb.MontyNode_Kind.set => node.set.items,
  pb.MontyNode_Kind.frozenSet => node.frozenSet.items,
  pb.MontyNode_Kind.namedTuple => node.namedTuple.values,
  pb.MontyNode_Kind.dict => _flat(node.dict.pairs),
  pb.MontyNode_Kind.type when node.type.origin != originBuiltin => _flat(
    node.type.attrs.pairs,
  ),
  pb.MontyNode_Kind.classInstance => [
    node.classInstance.classType,
    ..._flat(node.classInstance.attrs.pairs),
  ],
  pb.MontyNode_Kind.module => _flat(node.module.attrs.pairs),
  _ => const [],
};

List<int> _flat(List<pb.NodePair> pairs) => [
  for (final p in pairs) ...[p.key, p.value],
];

/// A class `type` node: the class an instance names, and what the node is
/// when reached as a value.
final class _ClassNode {
  const _ClassNode(this.meta, this.asValue);

  /// The class as an instance's proxy names it.
  final MontyClassTypeProxy meta;

  /// The registered [ClassType], else [meta].
  final MontyValue asValue;
}

/// Stage 3: every node to its value, in arena order.
final class _Builder {
  _Builder(this._nodes, this._hosts, this._registered)
    : _keys = PythonKeys(_nodes, _registered);

  final List<pb.MontyNode> _nodes;
  final HostObjectLookup? _hosts;
  final List<Object> _built = [];

  /// The registered object each class or instance node resolved to: the
  /// host object itself, so two nodes for one object are one key.
  final Map<int, Object> _registered;

  final PythonKeys _keys;

  List<Object> build() {
    for (final node in _nodes) {
      // Stage 1 accepted only the kinds the map holds.
      final kind = _kinds[node.whichKind()] ?? (throw StateError('$node'));
      final value = kind(this, node);
      if (value is ExternalFunction) _registered[_built.length] = value;
      _built.add(value);
    }

    return _built;
  }

  MontyValue _value(int i) => _valueIn(_built, i);

  /// A builtin type is opaque; a class type is a class node.
  Object _type(pb.Type type) => type.origin == originBuiltin
      ? montyStdTypeProxy('type', type.name)
      : _classNode(type);

  /// A container of the values of [ids].
  MontyValue _items(
    List<int> ids,
    MontyValue Function(List<MontyValue>) make,
  ) => make([for (final id in ids) _value(id)]);

  /// [ids] without the members Python's set construction drops: each one
  /// equal to an earlier one.
  List<int> _unique(List<int> ids) {
    final seen = <int>{};

    return [
      for (final id in ids)
        if (seen.add(_keys.keyOf(id))) id,
    ];
  }

  /// A dict as Python builds it: a key equal to an earlier one keeps the
  /// earlier key and its place, and takes the later value.
  MontyValue _dict(List<pb.NodePair> pairs) {
    // Python key -> (the first key node, the last value node), in order.
    final entries = <int, (int, int)>{};
    for (final p in pairs) {
      entries.update(
        _keys.keyOf(p.key),
        (entry) => (entry.$1, p.value),
        ifAbsent: () => (p.key, p.value),
      );
    }

    return MontyDict([
      for (final (key, value) in entries.values) (_value(key), _value(value)),
    ]);
  }

  MontyValue _namedTuple(pb.NamedTupleNode node) {
    final error = namedTupleError(
      node.typeName,
      node.fieldNames,
      node.values.length,
    );
    if (error != null) throw FormatException(error);

    return _items(
      node.values,
      (values) => MontyNamedTuple(
        typeName: node.typeName,
        fieldNames: node.fieldNames,
        items: values,
      ),
    );
  }

  _ClassNode _classNode(pb.Type type) {
    final id = uuidString(type.id.data);
    final host = _register(_hosts?.classType(id));
    final meta = montyClassTypeProxy(
      name: type.name,
      id: id,
      hostDefined: type.origin == originHost,
      isDataclass: type.isDataclass,
      attrs: _attrs(type.attrs.pairs),
    );

    return _ClassNode(meta, host ?? meta);
  }

  /// A registered instance is its wrapper, as upstream's is the registered
  /// object; any other is a proxy.
  MontyValue _instance(pb.ClassInstanceNode node) {
    final id = uuidString(node.instanceId.data);
    final found = _register(_hosts?.instance(id));
    if (found != null) return found;
    // Stage 2 made the instance's class a class node, built before it.
    final meta = (_builtAt(_built, node.classType) as _ClassNode).meta;

    return montyClassProxy(
      classType: meta,
      instanceId: id,
      attrs: _attrs(node.attrs.pairs),
    );
  }

  /// A module: the [ExternalModule] the sandbox sent, with the id it
  /// imported with, no stubs, and its attributes as the sandbox's values.
  ///
  /// The attributes are read as any node's are, and the module's own
  /// constructor checks them; a failure is the reader's [FormatException],
  /// as the reader reports every arena it refuses.
  MontyValue _module(pb.ModuleNode node) {
    final attrs = _attrs(node.attrs.pairs);
    try {
      return ExternalModule(attrs, id: uuidString(node.id.data));
    }
    // The module's own constructor refuses what upstream's refuses, and the
    // reader reports every arena it refuses as a FormatException.
    // ignore: avoid_catching_errors
    on ArgumentError catch (e) {
      throw FormatException('${e.message}');
    }
  }

  /// [host], recorded as what the node being built resolved to: the wrapped
  /// object, so that two nodes for one object are one dict key.
  MontyValue? _register(MontyValue? host) {
    if (host != null) _registered[_built.length] = _registeredValue(host);

    return host;
  }

  /// Attribute pairs as upstream's `attrs_dict` reads them: only pairs whose
  /// key node is a `str` count, and a repeated name takes the later value.
  Map<String, MontyValue> _attrs(List<pb.NodePair> pairs) {
    final last = <String, int>{};
    for (final p in pairs) {
      final key = _nodeAt(_nodes, p.key);
      if (key.whichKind() == pb.MontyNode_Kind.str) last[key.str] = p.value;
    }

    return Map.unmodifiable(<String, MontyValue>{
      for (final MapEntry(:key, value: node) in last.entries) key: _value(node),
    });
  }
}

MontyValue _datetime(pb.DateTime d) => MontyDateTime(
  year: d.year,
  month: d.month,
  day: d.day,
  hour: d.hour,
  minute: d.minute,
  second: d.second,
  microsecond: d.microsecond,
  offsetSeconds: d.hasOffsetSeconds() ? d.offsetSeconds : null,
  timeZoneName: d.hasTimezoneName() ? d.timezoneName : null,
);

MontyValue _time(pb.Time t) => MontyTime(
  hour: t.hour,
  minute: t.minute,
  second: t.second,
  microsecond: t.microsecond,
  offsetSeconds: t.hasOffsetSeconds() ? t.offsetSeconds : null,
  timeZoneName: t.hasTimezoneName() ? t.timezoneName : null,
  fold: t.fold,
);

/// The largest magnitude every backend holds exactly in a Dart `int`.
///
/// Beyond it an integer decodes as [MontyBigInt], as on the JSON path, so a
/// value's Dart type does not depend on the compiler.
final BigInt _exactIntLimit = BigInt.one << 53;

/// An unsigned 64-bit wire field as Python's `int`: [MontyInt] up to 2^53,
/// [MontyBigInt] beyond.
MontyValue unsignedValue(Int64 v) =>
    _intValue(BigInt.parse(v.toStringUnsigned()));

/// [MontyInt] within ±2^53, [MontyBigInt] beyond: the rule the JSON path
/// already follows.
MontyValue _intValue(BigInt v) =>
    v.abs() <= _exactIntLimit ? MontyInt(v.toInt()) : MontyBigInt(v);

/// How each kind builds, its children being built.
final Map<pb.MontyNode_Kind, Object Function(_Builder, pb.MontyNode)> _kinds = {
  pb.MontyNode_Kind.none: (_, _) => const MontyNone(),
  pb.MontyNode_Kind.ellipsis: (_, _) => const MontyEllipsis(),
  pb.MontyNode_Kind.notImplemented: (_, _) => const MontyNotImplemented(),
  pb.MontyNode_Kind.boolean: (b, n) => MontyBool(n.boolean),
  pb.MontyNode_Kind.int_5: (b, n) => _intValue(intOfNode(n)),
  pb.MontyNode_Kind.bigint: (b, n) => _intValue(bigIntOfNode(n.bigint)),
  pb.MontyNode_Kind.float: (_, n) => montyFloatOf(n),
  pb.MontyNode_Kind.complex: (_, n) => montyComplexOf(n),
  pb.MontyNode_Kind.decimal: (_, n) => MontyDecimal(n.decimal),
  pb.MontyNode_Kind.str: (b, n) => MontyString(n.str),
  pb.MontyNode_Kind.bytes: (b, n) => MontyBytes(n.bytes),
  pb.MontyNode_Kind.list: (b, n) => b._items(n.list.items, MontyList.new),
  pb.MontyNode_Kind.tuple: (b, n) => b._items(n.tuple.items, MontyTuple.new),
  pb.MontyNode_Kind.namedTuple: (b, n) => b._namedTuple(n.namedTuple),
  pb.MontyNode_Kind.dict: (b, n) => b._dict(n.dict.pairs),
  pb.MontyNode_Kind.set: (b, n) =>
      b._items(b._unique(n.set.items), MontySet.new),
  pb.MontyNode_Kind.frozenSet: (b, n) =>
      b._items(b._unique(n.frozenSet.items), MontyFrozenSet.new),
  pb.MontyNode_Kind.date: (b, n) =>
      MontyDate(year: n.date.year, month: n.date.month, day: n.date.day),
  pb.MontyNode_Kind.datetime: (b, n) => _datetime(n.datetime),
  pb.MontyNode_Kind.time: (b, n) => _time(n.time),
  pb.MontyNode_Kind.timedelta: (b, n) => _timedelta(n.timedelta),
  pb.MontyNode_Kind.timezone: (b, n) => MontyTimeZone(
    offsetSeconds: n.timezone.offsetSeconds,
    name: n.timezone.hasName() ? n.timezone.name : null,
  ),
  pb.MontyNode_Kind.exception: (b, n) => _exception(n.exception),
  pb.MontyNode_Kind.type: (b, n) => b._type(n.type),
  pb.MontyNode_Kind.classInstance: (b, n) => b._instance(n.classInstance),
  pb.MontyNode_Kind.module: (b, n) => b._module(n.module),
  pb.MontyNode_Kind.builtinFunction: (b, n) =>
      _builtinFunction(n.builtinFunction),
  // Divergence: C-21: A registered declared function returned from Python resolves to its executable instead of its name string to preserve host callable identity (upstream crates/monty-proto/src/python/decode.rs:197 at 1.6.0)
  pb.MontyNode_Kind.function: (b, n) =>
      b._hosts?.callable(n.function.name) ?? MontyString(n.function.name),
  pb.MontyNode_Kind.repr: (b, n) => MontyString(n.repr),
  // Divergence: Corpus cycle markers decode as strings instead of bare repr markers to match the Python host wire decoder (upstream crates/monty-datatest/src/main.rs:1526 at 1.5.0)
  pb.MontyNode_Kind.cycle: (b, n) => MontyString(n.cycle),
  pb.MontyNode_Kind.path: (b, n) => MontyPath(purePosixPath(n.path)),
  pb.MontyNode_Kind.fileHandle: (b, n) => _fileHandle(n.fileHandle),
};

/// `type` is the type `type`; every other builtin function is a proxy.
MontyValue _builtinFunction(String name) => name == 'type'
    ? montyStdTypeProxy('type', 'type')
    : montyStdTypeProxy('function', name);

MontyValue _timedelta(pb.TimeDelta td) {
  if (td.days.abs() > maxTimedeltaDays) {
    throw FormatException(
      'OverflowError: days=${td.days}; must have magnitude <= '
      '$maxTimedeltaDays',
    );
  }

  return MontyTimeDelta(
    days: td.days,
    seconds: td.seconds,
    microseconds: td.microseconds,
  );
}

/// An exception value as upstream's `exc_monty_to_py` builds it: an absent
/// argument is an empty message, and the four types whose real classes
/// need a payload a value node does not carry become their parent,
/// `ValueError` ([exceptionParentsWithoutPayload]). Every other type keeps
/// its own name.
MontyValue _exception(pb.Exception e) => MontyExceptionValue(
  exceptionParentsWithoutPayload[e.excType] ?? e.excType,
  message: e.hasArg() ? e.arg : '',
);

/// A file handle; stage 1 checked its mode, and its position is a `u64`.
MontyValue _fileHandle(pb.FileHandle handle) => MontyFileHandle(
  handle.path,
  handle.mode,
  position: BigInt.parse(handle.position.toStringUnsigned()),
);

Object _registeredValue(MontyValue host) => switch (host) {
  ClassInstance() => host.dartValue,
  ClassType() => host.dartValue,
  ExternalFunction() => host.dartValue,
  _ => host,
};
