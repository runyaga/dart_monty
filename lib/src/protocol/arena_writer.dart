/// Values to the worker: [MontyValue] to a monty-proto `Arena`.
///
/// The writer emits nodes in post-order (every child before its holder) and
/// shares nodes exactly as upstream's Python encoder does
/// (monty-proto 1.1.0, `python/encode.rs`):
///
/// - a container (list, tuple, named tuple, dict, set, frozenset) or a class
///   instance is one node per Dart object, across every [ArenaWriter.add],
///   so an object passed in two places reaches Python as one object;
/// - a leaf (a scalar, a string, a date, an exception value, a file
///   handle, a host function) is a fresh node at each reference;
/// - a [MontyClassTypeProxy] sent as a value is one node per Dart object, as
///   a container is; the class of an instance is a node of its own, shared
///   by class id while the class has no attributes, and fresh otherwise:
///   class metadata reached through a [MontyClassProxy] has no identity;
/// - a class with an identity (a [ClassType], the class a [ClassInstance]
///   carries, a [MontyClassTypeProxy] sent as a value) met again through its
///   own attributes is a fresh node without attributes; any other value met
///   again inside itself is a cycle (upstream's `Circular reference
///   detected`).
///
/// It walks an explicit stack, so nesting depth is bounded by memory, not by
/// the Dart call stack.
///
/// It sends every kind the worker accepts as input. An [ExternalFunction]
/// is a function node with its own name ([_functionNode]); a call from the
/// sandbox dispatches by that name.
///
/// The modules a session imports cross through [addImport] alone: each is
/// a module node of its own, holding the module's public attributes, as
/// upstream's `module_value` sends it. A module reached under two paths is
/// two modules, one for each path, as upstream encodes it.
///
/// It also sends host objects, given as their [ClassInstance] and
/// [ClassType] wrappers, as upstream's encoder sends them: each wrapper is
/// registered in the session's [HostObjects] as it is met, its eager
/// attributes read through the wrapper, and one wrapper is one node, as a
/// container is. The class an instance carries is registered only if its
/// id is free. Any other object is refused with Python's `TypeError`.
/// An [ExternalModule] is refused too, with Python's `TypeError`: it enters
/// the sandbox through `external_modules`, not as a value.
///
/// Before emitting, it refuses with [ArgumentError] what upstream's encoder
/// or the worker's decoder would not accept, rather than letting protobuf
/// send something else: a cycle, a string with an unpaired UTF-16 surrogate,
/// a date, time or offset out of range, a timedelta that is not normalized,
/// an unknown exception, type or builtin name, an invalid file mode or
/// position, and a named tuple whose values
/// do not match its field names in number. Field names are sent as they are,
/// as upstream's encoder sends a tuple's `_fields`. Following upstream, an
/// exception message with an unpaired surrogate is converted lossily
/// instead, and a time zone name with one is dropped.
///
/// A dict, set or frozenset whose key or member Python could not hash is
/// refused too, as Python's constructor would refuse to build it: a list, a
/// dict, a set, a class proxy, and a host wrapper (upstream's `ClassType`
/// and `ClassInstance` are dataclasses, so Python cannot hash them, though
/// the Dart wrappers are hashable by identity).
///
/// Internal to the package; nothing here is exported.
library;

import 'package:collection/collection.dart';
import 'package:dart_monty/src/protocol/arena_nodes.dart';
import 'package:dart_monty/src/protocol/declarations/host_default.dart'
    show HostInvocation;
import 'package:dart_monty/src/protocol/host_objects.dart';
import 'package:dart_monty/src/protocol/monty_snapshot.dart'
    show ExternalException;
import 'package:dart_monty/src/protocol/proto/monty/v1/monty.pb.dart' as pb;
import 'package:dart_monty/src/protocol/python_rules.dart';
import 'package:dart_monty/src/protocol/raised_record.dart'
    show maxPayloadLength;
import 'package:dart_monty/src/protocol/transport_feature_not_yet_supported_exception.dart';
import 'package:dart_monty/src/protocol/values/monty_value.dart';
import 'package:dart_monty/src/protocol/values/os_call_not_handled_exception.dart';
import 'package:dart_monty/src/protocol/wire_scalars.dart';
import 'package:fixnum/fixnum.dart';

/// The node for a host function the sandbox may call back, named [name].
pb.MontyNode _functionNode(String name, {String? docstring}) => pb.MontyNode(
  function: pb.Function_(name: name, docstring: docstring),
);

/// The refusal of a module sent as an ordinary value.
///
/// A module enters the sandbox through the session's `external_modules`
/// mapping, never as a value; upstream refuses one as an ordinary input
/// too (monty-proto `python/encode.rs`).
const _moduleNotAValue =
    'an ExternalModule enters the sandbox only through external_modules, '
    'not as a value';

/// Writes [module], imported as [path], into [writer]'s arena and returns
/// the node of the module value the sandbox binds the import to.
///
/// The module crosses as upstream's `module_value` sends it (monty-python
/// `src/external.rs`): its public attributes, in insertion order, each a
/// name and its value. A nested module is a module of its own, imported by
/// its dotted path (`pkg.sub`); a callable is a function named by that
/// path, with its docstring; any other value is the value it is.
///
/// A module is encoded once per path it is reached by, as upstream's
/// `module_value` encodes it: a module met as `pkg.sub` and as `pkg.twin`
/// is two modules, named `pkg.sub` and `pkg.twin`, each with its own
/// functions named under its own path.
int addImport(ArenaWriter writer, String path, ExternalModule module) =>
    _run(writer, _ImportModule(path, module), parity: false);

/// A value an import sends as it is.
///
/// The tokens are private, so an ordinary [ArenaWriter.add] never meets
/// one: a module crosses only through [addImport], never as a value.
sealed class _ImportValue {
  const _ImportValue();
}

/// A module to import: [module] under the dotted [path] it is imported by.
final class _ImportModule extends _ImportValue {
  const _ImportModule(this.path, this.module);

  /// The dotted path the module is imported by, `pkg` or `pkg.sub`.
  final String path;

  /// The module itself.
  final ExternalModule module;
}

String _callableReference(HostObjects? objects, Object reference) =>
    (objects ?? HostObjects()).callableReference(reference, writing: true);

String _importCallable(HostObjects? objects, _ImportFunction imported) =>
    _callableReference(
      objects,
      projectHostFunction(imported.function, imported.name),
    );

/// A callable the sandbox calls by [name], the dotted path it is imported
/// by, retaining its callable identity.
final class _ImportFunction extends _ImportValue {
  const _ImportFunction(this.name, this.function);

  /// The name the sandbox calls it by, `pkg.add`.
  final String name;

  /// The callable reference before module path projection.
  final ExternalFunction function;
}

/// Builds one arena from host values.
final class ArenaWriter {
  /// Creates a writer bound to an optional host-object registry.
  ///
  /// A writer without [objects] refuses host-object wrappers because each
  /// wrapper belongs to its owning session registry.
  ArenaWriter({HostObjects? objects}) : _objects = objects;

  /// The arena built so far; put it in the message that carries the roots.
  final pb.Arena arena = pb.Arena();

  final HostObjects? _objects;

  /// Whether the active root uses parity conversion refusals.
  bool _parity = false;

  /// The node of each container and host-object wrapper already emitted.
  final Map<Object, int> _containers = Map.identity();

  /// Dart containers share one conversion identity across this write.
  final Map<Object, MontyValue> _converted = Map.identity();

  /// The node of each attribute-less class already emitted, by class id.
  final Map<String, int> _classes = {};

  /// The node of each module already emitted, by the path it was imported
  /// by.
  ///
  /// A module is encoded once per path, as upstream's `module_value`
  /// encodes it, so the paths are what the nodes are held by; a module is
  /// not an ordinary value and never enters [_containers].
  final Map<String, int> _modules = {};

  /// Each key judged so far: the type Python cannot hash in it, or null.
  final Map<MontyValue, String?> _hashable = Map.identity();

  /// Adds [value] and returns its node index.
  ///
  /// Throws [ArgumentError] for a value upstream would refuse (see the
  /// library comment), including one that contains itself. A refused value
  /// may leave nodes for its children in [arena]; discard the writer, or use
  /// [tryAdd].
  ///
  /// [convert] converts ordinary callback values with this writer's memo.
  /// Otherwise [value] must be a [MontyValue]. A host-object wrapper's
  /// throws propagate.
  int add(Object? value, {bool parity = false, bool convert = false}) {
    if (convert) return _addRoot(this, value, parity: parity);

    return _run(this, value, parity: parity);
  }

  /// Starts a value independent of those added so far: none of their
  /// nodes is shared with it, and a wrapper met again is registered and
  /// read again, as upstream encodes each future's answer on its own.
  void separate() {
    _containers.clear();
    _converted.clear();
    _classes.clear();
    _modules.clear();
  }

  /// [add], leaving the arena as it was when [value] is refused, so the
  /// writer stays usable for other values.
  int tryAdd(Object value, {required bool parity, required bool convert}) {
    final nodes = arena.nodes;
    // Read before the add, used only if it fails.
    // ignore: move-variable-closer-to-its-usage
    final mark = nodes.length;
    try {
      return add(value, parity: parity, convert: convert);
    } on Object {
      nodes.length = mark;
      arena.nodeCount = mark;
      _containers.removeWhere((_, id) => id >= mark);
      _classes.removeWhere((_, id) => id >= mark);
      rethrow;
    }
  }

  /// Emits a leaf, finds an emitted container, or opens a frame for a
  /// container and returns null.
  int? _step(
    Object? child,
    Set<Object> open,
    List<_Frame> stack, {
    required bool parity,
  }) {
    if (child is! MontyValue) {
      return _hostStep(child, open, stack, parity: parity);
    }
    // A class wrapper registers at each meeting, before its node is reused.
    if (child is ClassType<Object>) {
      return _enterHostClass(_hostClass(child), open, stack);
    }
    // A module is not an ordinary value: it enters the sandbox through
    // `external_modules` only. It is refused before the memo is consulted,
    // so a module met again is refused as well.
    if (child is ExternalModule) {
      throw PythonRefusal(
        child,
        _moduleNotAValue,
        'TypeError',
        _moduleNotAValue,
      );
    }
    if (_containers[child] case final id?) return id;

    return switch (child) {
      final MontyClassTypeProxy type => _enterClass(
        type,
        open,
        stack,
        identity: true,
      ),
      final ClassInstance<Object> w => _enterInstance(w, open, stack),
      final ExternalFunction function => _emit(
        _functionNode(
          _callableReference(_objects, function),
          docstring: function.docstring,
        ),
      ),
      _ => _enterContainer(child, open, stack),
    };
  }

  int? _enterContainer(MontyValue v, Set<Object> open, List<_Frame> stack) {
    final container = _container(v);
    if (container == null) return _emit(_leaf(v));
    final (children, build) = container;
    if (!open.add(v)) {
      throw PythonRefusal(
        v,
        'contains itself; a cycle cannot be sent to the worker',
        'ValueError',
        'Circular reference detected',
      );
    }
    if (v case MontyNamedTuple(:final typeName, :final fieldNames)) {
      _checkNamedTuple(v, typeName, fieldNames);
    }
    _checkHashable(v);
    stack.add(_Frame(v, children, build));

    return null;
  }

  /// [_step] for what is not a [MontyValue]: a value an import sends as it
  /// is, null, a class proxy's metadata, a host class an instance carries,
  /// or a method read from a wrapper; anything else is refused.
  int? _hostStep(
    Object? child,
    Set<Object> open,
    List<_Frame> stack, {
    required bool parity,
  }) => switch (child) {
    null when parity => _emit(_leaf(const MontyNone())),
    null => throw ArgumentError.notNull('value'),
    // A module to import, or a callable named by the path it is imported
    // by: an ordinary add never meets either.
    final _ImportModule module => _enterImportModule(this, module, open, stack),
    final _ImportFunction function => _emit(
      _functionNode(
        _importCallable(_objects, function),
        docstring: function.function.docstring,
      ),
    ),
    _ProxyClass(:final type) => _enterClass(type, open, stack, identity: false),
    final BoundMethod method => _emit(
      _functionNode(_callableReference(_objects, method)),
    ),
    final _HostClass type => _enterHostClass(type, open, stack),
    _ => throw _unconvertible(child, parity: parity),
  };

  /// A class proxy (upstream's `enter_class_type`): one node per id while
  /// it has no attributes, and, with an [identity] (sent as a value), one
  /// node per Dart object. With an identity, a class met again while its
  /// own attributes are being emitted is a fresh node without them; without
  /// one (an instance proxy's class), it is entered again, so its own
  /// instance met again is a cycle, as upstream's encoder finds it.
  int? _enterClass(
    MontyClassTypeProxy type,
    Set<Object> open,
    List<_Frame> stack, {
    required bool identity,
  }) {
    if (identity && open.contains(type)) {
      return _emit(_classNode(type, const []));
    }
    final shared = type.attrs.isEmpty ? _classes[_classKey(type)] : null;
    if (shared != null) {
      if (identity) _containers[type] = shared;

      return shared;
    }
    if (identity) open.add(type);
    stack.add(
      _Frame(
        identity ? type : _ProxyClass(type),
        _attrChildren(type.attrs),
        (ids) => _classNode(type, ids),
      ),
    );

    return null;
  }

  /// Returns the registry required to encode a host-object wrapper.
  HostObjects _host(Object wrapper) =>
      _objects ??
      (throw ArgumentError.value(
        wrapper,
        'value',
        'a host object needs a session to register in',
      ));

  /// A host-object wrapper: registered, then opened with its class first
  /// and its eager attributes after, as upstream's encoder opens it. A
  /// wrapper met again inside itself is a cycle.
  int? _enterInstance(
    ClassInstance<Object> w,
    Set<Object> open,
    List<_Frame> stack,
  ) {
    final objects = _host(w);
    if (open.contains(w)) {
      throw PythonRefusal(
        w,
        'contains itself; a cycle cannot be sent to the worker',
        'ValueError',
        'Circular reference detected',
      );
    }
    final type = _invocationScope(
      w.classType,
      () => _HostClass.of(w.classType, overwrite: false),
    );
    final attrs = _invocationScope(w, () => _raising(w, w.eagerAttributes));
    objects.register(w);
    open.add(w);
    stack.add(
      _Frame(
        w,
        [type, ..._attrChildren(attrs)],
        (ids) => pb.MontyNode(
          classInstance: pb.ClassInstanceNode(
            classType: _nz(ids.firstOrNull ?? 0),
            instanceId: _uuid(w, w.id),
            attrs: _pairs(ids.skip(1)),
          ),
        ),
      ),
    );

    return null;
  }

  /// A host class: registered, then one node per wrapper, shared by id
  /// while it has no attributes; met again inside its own attributes, a
  /// fresh node without them (upstream's `enter_class_type`).
  int? _enterHostClass(_HostClass c, Set<Object> open, List<_Frame> stack) {
    final w = c.wrapper;
    final objects = _host(w);
    if (c.overwrite) {
      objects.register(w);
    } else {
      objects.registerIfAbsent(w);
    }
    if (_containers[w] case final id?) return id;
    final node = montyClassTypeProxy(
      name: w.value.name,
      id: w.id,
      hostDefined: true,
      isDataclass: w.value.isDataclass,
      attrs: const {},
    );
    if (open.contains(w)) return _emit(_classNode(node, const []));
    final shared = c.attrs.isEmpty ? _classes[w.id] : null;
    if (shared != null) return _containers[w] = shared;
    open.add(w);
    stack.add(
      _Frame(w, _attrChildren(c.attrs), (ids) => _classNode(node, ids)),
    );

    return null;
  }

  /// Refuses a dict, set or frozenset with a key or member Python could not
  /// hash, as Python's constructor would.
  void _checkHashable(MontyValue v) {
    final keys = switch (v) {
      MontyDict(:final pairs) => [for (final (k, _) in pairs) k],
      MontySet(:final items) || MontyFrozenSet(:final items) => items,
      _ => const <MontyValue>[],
    };
    for (final key in keys) {
      if (_unhashable(key) case final type?) {
        throw _hashabilityRefusal(v, type, parity: _parity);
      }
    }
  }

  /// The type of the first value in [key] Python cannot hash, or null.
  ///
  /// Tuples, named tuples and frozensets are hashable when their members
  /// are; each one is judged once per writer.
  String? _unhashable(MontyValue key) {
    // A value reached again through itself is a cycle, which add() refuses
    // on its own; here it is skipped.
    final visiting = Set<MontyValue>.identity();
    bool judged(MontyValue? m) =>
        m != null && (_hashable.containsKey(m) || visiting.contains(m));
    final stack = [if (!_hashable.containsKey(key)) key];
    final cursors = [0];
    for (var v = stack.lastOrNull; v != null; v = stack.lastOrNull) {
      final members = _hashMembers(v);
      var at = cursors.removeLast();
      while (judged(members.elementAtOrNull(at))) {
        at++;
      }
      final next = members.elementAtOrNull(at);
      if (next != null) {
        visiting.add(v);
        cursors.addAll([at, 0]);
        stack.add(next);
      } else {
        _hashable[v] =
            _unhashableType(v) ??
            members.map((m) => _hashable[m]).nonNulls.firstOrNull;
        visiting.remove(v);
        stack.removeLast();
      }
    }

    return _hashable[key];
  }

  int _complete(_Frame frame, Set<Object> open) {
    final id = _emit(frame.build(frame.ids));
    switch (frame.source) {
      case _ProxyClass(:final type):
        if (type.attrs.isEmpty) _classes.putIfAbsent(_classKey(type), () => id);
      case final MontyClassTypeProxy type:
        if (type.attrs.isEmpty) _classes.putIfAbsent(_classKey(type), () => id);
        _containers[type] = id;
      case final ClassType<Object> w:
        if (frame.children.isEmpty) _classes.putIfAbsent(w.id, () => id);
        _containers[w] = id;
      case final _ImportModule token:
        // A module is not an ordinary value: it is shared as the path it
        // was imported by, never as a value the writer may hand out.
        _modules[token.path] = id;
        // The open key of a module is the module itself, not its token:
        // the same module is one open key, whatever path it is met by.
        open.remove(token.module);

        return id;
      case final MontyValue v:
        _containers[v] = id;
    }
    open.remove(frame.source);

    return id;
  }

  int _emit(pb.MontyNode node) {
    arena.nodes.add(node);
    arena.nodeCount = arena.nodes.length;

    return arena.nodes.length - 1;
  }
}

pb.MontyNode _classNode(MontyClassTypeProxy type, List<int> ids) {
  _checkText(type, type.name, 'class name');
  final node = pb.Type(
    name: _nzs(type.name),
    id: _uuid(type, type.id),
    origin: type.hostDefined ? originHost : originSandbox,
    isDataclass: type.isDataclass ? true : null,
  );
  if (ids.isNotEmpty) node.attrs = _pairs(ids);

  return pb.MontyNode(type: node);
}

/// A class's id as the uuid it names, whatever the hex digits' case.
String _classKey(MontyClassTypeProxy type) => type.id.toLowerCase();

/// The class of a [MontyClassProxy]: its metadata, which has no identity of
/// its own (upstream's `ClassTypeSource` without one).
final class _ProxyClass {
  const _ProxyClass(this.type);

  final MontyClassTypeProxy type;
}

/// A host class as one crossing meets it: its wrapper, registered, and its
/// eager attributes, read anew at each meeting as upstream reads them.
final class _HostClass {
  const _HostClass._(this.wrapper, this.attrs, {required this.overwrite});

  /// [wrapper] with its eager attributes read now. It registers when its
  /// node is entered (upstream's `enter_class_type`): replacing an entry
  /// when it crosses as a value ([overwrite]), only into a free id when an
  /// instance carries it.
  factory _HostClass.of(ClassType<Object> wrapper, {bool overwrite = true}) =>
      _HostClass._(
        wrapper,
        _raising(wrapper, wrapper.eagerAttributes),
        overwrite: overwrite,
      );

  final ClassType<Object> wrapper;
  final Map<String, Object?> attrs;

  /// Whether the wrapper replaces an entry for its id.
  final bool overwrite;
}

/// [read]'s result; a Python exception it raises ([ExternalException]) is
/// a [PythonRefusal] of [holder], so it reaches the caller of an input or a
/// manual resume as upstream's conversion failure does.
T _raising<T>(Object holder, T Function() read) {
  try {
    return read();
  } on ExternalException catch (e) {
    throw PythonRefusal(
      holder,
      'its host code raised ${e.excType.name}',
      e.excType.name,
      e.message ?? '',
    );
  }
}

/// Python's `TypeError` for a host object that is neither a value nor a
/// wrapper (upstream: "Cannot convert ... to Monty value").
// Divergence: C-5: Low-level arena calls without callback conversion use Dart types and the unqualified ClassInstance name (upstream crates/monty-proto/src/python/encode.rs:289 at 1.5.0)
PythonRefusal _unconvertible(Object value, {required bool parity}) =>
    PythonRefusal(
      value,
      'is neither a MontyValue nor a host-object wrapper',
      'TypeError',
      parity
          ? 'Cannot convert ${_parityTypeName(value)} to Monty value — wrap '
                'class instances in pydantic_monty.ClassInstance(...)'
          : 'Cannot convert ${value.runtimeType} to Monty value — wrap class '
                'instances in ClassInstance(...)',
    );

// Divergence: C-4: Conversion errors name Dart runtime types because Python qualified type names are unavailable (upstream crates/monty-proto/src/python/encode.rs:289 at 1.5.0)
String _parityTypeName(Object value) =>
    value.runtimeType == Object ? 'builtins.object' : '${value.runtimeType}';

/// An attribute converted when traversal reaches its value.
final class _AttributeValue {
  const _AttributeValue(this.value);

  final Object? value;
}

Object? _nextChild(Object? child, Map<Object, MontyValue> converted) =>
    switch (child) {
      _AttributeValue(:final value) => convertHostValue(
        value,
        converted: converted,
      ),
      _ => child,
    };

/// A container or class being emitted: its children, and the nodes of those
/// emitted so far.
final class _Frame {
  _Frame(this.source, this.children, this.build);

  /// The container or class value, a [_ProxyClass] or the [_ImportModule]
  /// token of a module.
  final Object source;

  /// [MontyValue]s, [_ProxyClass]es, [_HostClass]es and host attribute
  /// values, in emission order.
  final List<Object> children;
  final List<int> ids = [];

  /// The node, given the children's node indexes.
  final pb.MontyNode Function(List<int> ids) build;

  /// The child to emit next, or null when all are.
  Object? get next => children.elementAtOrNull(ids.length);
}

/// Checks callback keys without emitting nodes or reading attributes.
void checkHashable(MontyValue value) =>
    (ArenaWriter().._parity = true)._checkHashable(value);

Never _conversionNode(List<int> _) =>
    throw StateError('conversion frames return their final child node');

/// A container [v]'s children and how to build its node from their
/// indexes, or null for a leaf.
(List<Object>, pb.MontyNode Function(List<int>))? _container(MontyValue v) =>
    switch (v) {
      MontyList(:final items) => (
        items,
        (ids) => pb.MontyNode(list: pb.Indexes(items: ids)),
      ),
      MontyTuple(:final items) => (
        items,
        (ids) => pb.MontyNode(tuple: pb.Indexes(items: ids)),
      ),
      MontySet(:final items) => (
        items,
        (ids) => pb.MontyNode(set: pb.Indexes(items: ids)),
      ),
      MontyFrozenSet(:final items) => (
        items,
        (ids) => pb.MontyNode(frozenSet: pb.Indexes(items: ids)),
      ),
      MontyNamedTuple(:final typeName, :final fieldNames, :final items) => (
        items,
        (ids) => pb.MontyNode(
          namedTuple: pb.NamedTupleNode(
            typeName: typeName,
            fieldNames: fieldNames,
            values: ids,
          ),
        ),
      ),
      MontyDict(:final pairs) => (
        [
          for (final (k, x) in pairs) ...[k, x],
        ],
        (ids) => pb.MontyNode(dict: _pairs(ids)),
      ),
      MontyClassProxy(:final classType, :final id, :final attrs) => (
        [_ProxyClass(classType), ..._attrChildren(attrs)],
        (ids) => pb.MontyNode(
          classInstance: pb.ClassInstanceNode(
            classType: _nz(ids.firstOrNull ?? 0),
            instanceId: _uuid(v, id),
            attrs: _pairs(ids.skip(1)),
          ),
        ),
      ),
      _ => null,
    };

/// The members a hashable container's hash depends on.
List<MontyValue> _hashMembers(MontyValue v) => switch (v) {
  MontyTuple(:final items) ||
  MontyFrozenSet(:final items) ||
  MontyNamedTuple(:final items) => items,
  _ => const [],
};

/// The Python type name of [v] when it cannot be hashed at all.
///
/// The host wrappers join the containers here: upstream's `ClassType` and
/// `ClassInstance` are dataclasses, so Python cannot hash them and cannot
/// build a container holding one as a key. The Dart wrappers are hashable
/// (identity, `host-wrapper-identity-eq`), so the writer refuses such a
/// container itself, with Python's own `TypeError`.
String? _unhashableType(MontyValue v) => switch (v) {
  MontyDecimal(:final value) when _isSignalingNaN(value) =>
    'TypeError: Cannot hash a signaling NaN value',
  MontyList() => 'list',
  MontyDict() => 'dict',
  MontySet() => 'set',
  MontyClassProxy() => 'MontyClassProxy',
  MontyClassTypeProxy() => 'MontyClassTypeProxy',
  ClassType() => 'ClassType',
  ClassInstance() => 'ClassInstance',
  _ => null,
};

bool _isSignalingNaN(String value) => decimalLiteral(
  value,
).toLowerCase().replaceFirst(RegExp('^[+-]'), '').startsWith('snan');

ArgumentError _hashabilityRefusal(
  MontyValue value,
  String type, {
  required bool parity,
}) {
  final message = type == 'TypeError: Cannot hash a signaling NaN value'
      ? 'Cannot hash a signaling NaN value'
      : "unhashable type: '$type'";

  return parity
      ? PythonRefusal(value, 'TypeError: $message', 'TypeError', message)
      : ArgumentError.value(value, 'value', 'TypeError: $message');
}

int _run(ArenaWriter writer, Object? value, {required bool parity}) =>
    _withWriteReads(
      writer,
      () =>
          _runWrite(_ArenaWrite(writer, ordered: false), value, parity: parity),
    );

T _withWriteReads<T>(ArenaWriter writer, T Function() read) {
  final scope = writer._objects?.invocationScope;
  return withArenaWriteReads(
    read,
    checkout: scope == null ? null : (body) => scope(null, body),
  );
}

/// Shares emitted conversion results and cycle detection during one root.
final class _ArenaWrite {
  _ArenaWrite(this.writer, {this.ordered = true});

  final ArenaWriter writer;
  final bool ordered;
  final Set<Object> open = Set.identity();
  final Map<MontyValue, int> prepared = Map.identity();
  final Map<_Frame, Iterator<Object>> conversions = Map.identity();

  int emit(MontyValue value) =>
      prepared[value] = _runWrite(this, value, parity: true);

  int complete(_Frame frame) => conversions.remove(frame) == null
      ? writer._complete(frame, open)
      : frame.ids.lastOrNull ??
            (throw StateError('conversion emitted no node'));

  Object? next(_Frame frame) {
    if (!ordered) return _rawChild(this, frame.next);
    final conversion = conversions[frame];
    if (conversion == null) return frame.next;

    return conversion.moveNext() ? conversion.current : null;
  }

  void accept(_Frame frame, int id) {
    frame.ids.add(id);
    final value = conversions[frame]?.current;
    if (value is MontyValue) prepared[value] = id;
  }

  int? step(Object? value, List<_Frame> stack, {required bool parity}) {
    if (ordered && value is _AttributeValue) {
      final attribute = value.value;
      final frame = _Frame(value, const [], _conversionNode);
      conversions[frame] =
          _convertForWrite(this, attribute, defer: true) as Iterator<Object>;
      stack.add(frame);

      return null;
    }

    return prepared.remove(value) ??
        writer._step(value, open, stack, parity: parity);
  }
}

Object? _rawChild(_ArenaWrite write, Object? child) => hostConversionScope(
  write.writer._objects,
  () => _nextChild(child, write.writer._converted),
);

int _addRoot(
  ArenaWriter writer,
  Object? value, {
  required bool parity,
}) => _withWriteReads(writer, () {
  final write = _ArenaWrite(writer);
  final root = _convertForWrite(write, value, defer: false);

  return _runWrite(write, root, parity: parity);
});

Object _convertForWrite(
  _ArenaWrite write,
  Object? value, {
  required bool defer,
}) => hostConversionScope(
  write.writer._objects,
  () => convertHostValue(
    value,
    converted: write.writer._converted,
    ordered: (emit: write.emit, defer: defer),
  ),
);

/// Encodes one root and restores the enclosing root's refusal policy.
int _runWrite(_ArenaWrite write, Object? value, {required bool parity}) =>
    ClassTypeDeclarationInternal.withEagerReads(
      () => _runWriteWithEagerReads(write, value, parity: parity),
    );

int _runWriteWithEagerReads(
  _ArenaWrite write,
  Object? value, {
  required bool parity,
}) {
  final enclosingParity = write.writer._parity;
  write.writer._parity = parity;
  try {
    return _walkArena(write, value, parity: parity);
  } finally {
    write.writer._parity = enclosingParity;
  }
}

/// The traversal: [value] and everything it holds, in post-order.
///
/// The writer's own steps open the frames; the loop here walks them, so
/// the nesting depth costs memory, not the Dart call stack.
int _walkArena(_ArenaWrite write, Object? value, {required bool parity}) {
  final stack = <_Frame>[];
  var done = write.step(value, stack, parity: parity);
  // `done` is null right after a frame was opened, so a frame is open.
  while (done == null || stack.isNotEmpty) {
    final frame = stack.removeLast();
    if (done != null) write.accept(frame, done);
    final next = write.next(frame);
    if (next != null) {
      stack.add(frame);
      done = write.step(next, stack, parity: parity);
    } else {
      done = write.complete(frame);
    }
  }

  return done;
}

/// A module to import: its public attributes, in insertion order, each a
/// name and its value.
///
/// A module is encoded once per path it is reached by, as upstream's
/// `module_value` encodes it: a module met as `pkg.sub` and as `pkg.twin`
/// is two modules, named `pkg.sub` and `pkg.twin`, each with its own
/// functions named under its own path. A module cannot contain itself: an
/// [ExternalModule] is immutable, so a nested module always predates its
/// parent.
int? _enterImportModule(
  ArenaWriter writer,
  _ImportModule token,
  Set<Object> open,
  List<_Frame> stack,
) {
  final module = token.module;
  final path = token.path;
  final shared = writer._modules[path];
  if (shared != null) return shared;
  final entered = open.add(module);
  assert(
    entered,
    'a module cannot contain itself: ExternalModule is immutable, so a '
    'nested module always predates its parent',
  );
  stack.add(
    _Frame(
      token,
      _scopedModuleChildren(writer, path, module),
      (ids) => pb.MontyNode(
        module: pb.ModuleNode(
          name: path,
          id: _uuid(module, module.id),
          attrs: _pairs(ids),
        ),
      ),
    ),
  );

  return null;
}

List<Object> _scopedModuleChildren(
  ArenaWriter writer,
  String path,
  ExternalModule module,
) => hostConversionScope(
  writer._objects,
  () => _moduleChildren(path, module),
);

/// The children of a module: each public attribute's name and its value.
///
/// A nested module is a module to import, by its dotted path; a callable is
/// a function named by that path, with its docstring; any other value is
/// the value it is, converted as an ordinary value is.
List<Object> _moduleChildren(String path, ExternalModule module) {
  final children = <Object>[];
  for (final MapEntry(:key, :value) in module.copyPublicAttrs().entries) {
    children
      ..add(MontyString(key))
      ..add(switch (value) {
        final ExternalModule nested => _ImportModule('$path.$key', nested),
        final ExternalFunction function => _ImportFunction(
          '$path.$key',
          function,
        ),
        _ => MontyValue.fromDart(value),
      });
  }

  return children;
}

/// Attributes as children: each name as the `str` it is sent as, then its
/// value.
List<Object> _attrChildren(Map<String, Object?> attrs) => [
  for (final MapEntry(:key, :value) in attrs.entries) ...[
    MontyString(key),
    _AttributeValue(value),
  ],
];

pb.NodePairs _pairs(Iterable<int> ids) => pb.NodePairs(
  pairs: [
    for (final [key, value] in ids.slices(2))
      pb.NodePair(key: _nz(key), value: _nz(value)),
  ],
);

void _checkNamedTuple(
  MontyNamedTuple v,
  String typeName,
  List<String> fieldNames,
) {
  for (final name in [typeName, ...fieldNames]) {
    _checkText(v, name, 'named tuple name');
  }
  // The worker's one rule for a named tuple input; it accepts any names.
  if (v.items.length != fieldNames.length) {
    throw ArgumentError.value(
      v,
      'value',
      'NamedTuple field_names and values must have the same length',
    );
  }
}

/// The node for a leaf [v].
pb.MontyNode _leaf(MontyValue v) =>
    _singletonLeaf(v) ??
    _numberLeaf(v) ??
    _textLeaf(v) ??
    _temporalLeaf(v) ??
    _otherLeaf(v);

pb.MontyNode? _singletonLeaf(MontyValue v) => switch (v) {
  MontyNone() => pb.MontyNode(none: pb.Unit()),
  MontyEllipsis() => pb.MontyNode(ellipsis: pb.Unit()),
  MontyNotImplemented() => pb.MontyNode(notImplemented: pb.Unit()),
  _ => null,
};

pb.MontyNode? _numberLeaf(MontyValue v) => switch (v) {
  MontyBool(:final value) => pb.MontyNode(boolean: value),
  MontyInt(:final value) => intNode(value),
  MontyBigInt(:final value) => bigIntNode(value),
  MontyDecimal(:final value) => _check(
    v,
    () => checkDecimalInput(value),
    () => pb.MontyNode(decimal: value),
  ),
  final MontyFloat f => montyFloatNode(f),
  final MontyComplex c => montyComplexNode(c),
  _ => null,
};

pb.MontyNode? _textLeaf(MontyValue v) => switch (v) {
  MontyString(:final value) => pb.MontyNode(str: _checkText(v, value, 'str')),
  MontyBytes(:final value) => pb.MontyNode(bytes: value),
  MontyPath(:final value) => pb.MontyNode(path: _checkText(v, value, 'path')),
  _ => null,
};

pb.MontyNode? _temporalLeaf(MontyValue v) => switch (v) {
  MontyDate(:final year, :final month, :final day) => pb.MontyNode(
    date: _check(v, () => checkDate(year, month, day, 'Date'), () {
      return pb.Date(year: _nz(year), month: _nz(month), day: _nz(day));
    }),
  ),
  final MontyDateTime d => pb.MontyNode(datetime: _datetime(d)),
  final MontyTime t => pb.MontyNode(time: _time(t)),
  final MontyTimeDelta td => pb.MontyNode(timedelta: _timedelta(td)),
  MontyTimeZone(:final offsetSeconds, :final name) => pb.MontyNode(
    timezone: _check(
      v,
      () => checkOffset(offsetSeconds, 'TimeZone.offset_seconds'),
      () =>
          pb.TimeZone(offsetSeconds: _nz(offsetSeconds), name: _zoneName(name)),
    ),
  ),
  _ => null,
};

pb.MontyNode _otherLeaf(MontyValue v) => switch (v) {
  final MontyExceptionValue e => pb.MontyNode(exception: _exception(e)),
  final MontyStdTypeProxy o => _opaque(o),
  // The last leaf: [_container] took every container first.
  _ => pb.MontyNode(fileHandle: _fileHandle(v as MontyFileHandle)),
};

pb.DateTime _datetime(MontyDateTime d) => _check(
  d,
  () {
    checkZoneName(
      hasOffset: d.offsetSeconds != null,
      hasName: d.timeZoneName != null,
      message: 'DateTime',
    );
    checkDate(d.year, d.month, d.day, 'DateTime');
    checkClock(d.hour, d.minute, d.second, d.microsecond, 'DateTime');
    if (d.offsetSeconds case final offset?) {
      checkOffset(offset, 'DateTime.offset_seconds');
    }
  },
  () => pb.DateTime(
    year: _nz(d.year),
    month: _nz(d.month),
    day: _nz(d.day),
    hour: _nz(d.hour),
    minute: _nz(d.minute),
    second: _nz(d.second),
    microsecond: _nz(d.microsecond),
    offsetSeconds: d.offsetSeconds,
    timezoneName: _zoneName(d.timeZoneName),
  ),
);

pb.Time _time(MontyTime t) => _check(
  t,
  () {
    checkZoneName(
      hasOffset: t.offsetSeconds != null,
      hasName: t.timeZoneName != null,
      message: 'Time',
    );
    checkClock(t.hour, t.minute, t.second, t.microsecond, 'Time');
    if (t.offsetSeconds case final offset?) {
      checkOffset(offset, 'Time.offset_seconds');
    }
    checkFold(t.fold);
  },
  () => pb.Time(
    hour: _nz(t.hour),
    minute: _nz(t.minute),
    second: _nz(t.second),
    microsecond: _nz(t.microsecond),
    offsetSeconds: t.offsetSeconds,
    timezoneName: _zoneName(t.timeZoneName),
    fold: _nz(t.fold),
  ),
);

pb.TimeDelta _timedelta(MontyTimeDelta td) => _check(
  td,
  () {
    checkNormalized(td.seconds, 86400, 'TimeDelta.seconds');
    checkNormalized(td.microseconds, 1000000, 'TimeDelta.microseconds');
    if (td.days.abs() > maxTimedeltaDays) {
      invalidNode(
        'OverflowError: days=${td.days}; must have magnitude <= '
        '$maxTimedeltaDays',
      );
    }
  },
  () => pb.TimeDelta(
    days: _nz(td.days),
    seconds: _nz(td.seconds),
    microseconds: _nz(td.microseconds),
  ),
);

/// An exception value as upstream's `exception_arg` reads its argument: the
/// message as it is, or, when it has an unpaired surrogate, `str(exc)`
/// converted lossily. A `KeyError`'s `str` is the `repr` of its key, which
/// escapes the surrogate. No message is `str(exc)` of an argument-less
/// exception: upstream always sends an argument, `''` for every type but
/// `SyntaxError`, whose `str()` is `'None'` (CPython 3.12).
pb.Exception _exception(MontyExceptionValue e) {
  if (!exceptionTypeNames.contains(e.excType)) {
    throw ArgumentError.value(
      e,
      'value',
      'unknown exception type ${rustDebug(e.excType)}',
    );
  }
  final message = switch (e.message) {
    final m? => _exceptionArg(e.excType, m),
    null => e.excType == 'SyntaxError' ? 'None' : '',
  };

  return pb.Exception(excType: e.excType, arg: message);
}

/// An exception's [message] as upstream's `exception_arg` reads it: as it
/// is, or, when it has an unpaired surrogate, `str(exc)` converted lossily.
/// A `KeyError`'s `str` is the `repr` of its key, which escapes the
/// surrogate.
String _exceptionArg(String excType, String message) {
  if (!hasUnpairedSurrogate(message)) return message;

  return excType == 'KeyError' ? pythonRepr(message) : lossyString(message);
}

/// A builtin type or function crosses back as the builtin it names.
pb.MontyNode _opaque(MontyStdTypeProxy o) => switch (o.kind) {
  .type when builtinTypeNames.contains(o.name) => pb.MontyNode(
    type: pb.Type(name: o.name, origin: originBuiltin),
  ),
  .function when builtinFunctionNames.contains(o.name) => pb.MontyNode(
    builtinFunction: o.name,
  ),
  .type || .function => throw ArgumentError.value(
    o,
    'value',
    'unknown ${o.kind == .type ? 'type name' : 'builtin function'} '
        '${rustDebug(o.name)}',
  ),
};

/// A file handle: its constructor already holds upstream's rules (a
/// canonical mode, a path with a UTF-8 form, a `u64` position).
pb.FileHandle _fileHandle(MontyFileHandle h) => pb.FileHandle(
  path: _nzs(h.path),
  mode: h.mode,
  position: h.position == BigInt.zero
      ? null
      : Int64.parseHex(h.position.toRadixString(16)),
);

/// [name], or null when it is absent or has no UTF-8 form: upstream's
/// `timezone.__getinitargs__()` reading drops such a name and keeps the
/// offset.
String? _zoneName(String? name) =>
    name == null || hasUnpairedSurrogate(name) ? null : name;

final RegExp _canonicalUuid = RegExp(
  r'^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$',
  caseSensitive: false,
);

pb.Uuid _uuid(Object holder, String id) {
  // Only the canonical 8-4-4-4-12 form, so that lower-casing it gives one
  // spelling per uuid (the class-sharing key).
  if (!_canonicalUuid.hasMatch(id)) {
    throw ArgumentError.value(holder, 'value', 'id "$id" is not a uuid');
  }

  final hex = id.replaceAll('-', '');

  return pb.Uuid(
    data: [
      for (final pair in hex.split('').slices(2))
        int.parse(pair.join(), radix: 16),
    ],
  );
}

/// [text], after checking it has a UTF-8 form.
String _checkText(Object holder, String text, String what) {
  if (surrogateEncodeError(text) case final error?) {
    throw PythonRefusal(
      holder,
      'the $what has an unpaired UTF-16 surrogate, which has no UTF-8 form',
      'UnicodeEncodeError',
      error,
    );
  }

  return text;
}

/// The node [build] makes once [rules] pass; a rule they break is an
/// [ArgumentError] carrying the worker's message for it.
T _check<T>(MontyValue holder, void Function() rules, T Function() build) {
  try {
    rules();
  } on FormatException catch (e) {
    throw ArgumentError.value(holder, 'value', e.message);
  }

  return build();
}

/// [v], or null at zero: proto3 omits a default, as prost does.
int? _nz(int v) => v == 0 ? null : v;

String? _nzs(String v) => v.isEmpty ? null : v;

/// A refusal Python makes too: upstream's conversion of the same value
/// raises [excType] with [text] (a cycle's `ValueError`, an unpaired
/// surrogate's `UnicodeEncodeError`).
///
/// It is an [ArgumentError] for the writer's callers; a session surfaces it
/// as upstream does on each path: [excType] at the caller of an input or a
/// manual resume, or raised in the sandbox for an automatic answer.
final class PythonRefusal extends ArgumentError {
  /// The refusal of [holder], described by [message]; Python's is [excType]
  /// with [text].
  PythonRefusal(Object holder, String message, this.excType, this.text)
    : super.value(holder, 'value', message);

  /// The Python exception type upstream raises.
  final String excType;

  /// Its message.
  final String text;
}

/// Encodes a host-thrown exception for the worker.
pb.RaisedException raisedException(
  String excType,
  String? message,
  Map<String, MontyValue> attributes,
) {
  final raised = pb.RaisedException(
    excType: excType,
    message: message == null ? null : _exceptionArg(excType, message),
  );
  // Since Python 3.14 `tomllib.TOMLDecodeError` defines the same five
  // attributes as `json.JSONDecodeError`, so both travel as the json payload
  // (upstream's `exc_py_to_monty`).
  if (excType == 'json.JSONDecodeError' ||
      excType == 'tomllib.TOMLDecodeError') {
    if (_jsonData(attributes) case final json?) {
      raised.data = pb.ExcData(json: json);
    }
  }

  return raised;
}

/// Encodes a valid JSON exception payload.
pb.JsonErrorData? _jsonData(Map<String, MontyValue> attributes) {
  final msg = _pythonStr(attributes['msg']);
  final doc = _pythonStr(attributes['doc']);
  final pos = _usize(attributes['pos']);
  final lineno = _usize(attributes['lineno']);
  final colno = _usize(attributes['colno']);
  if (msg == null ||
      doc == null ||
      pos == null ||
      lineno == null ||
      colno == null) {
    return null;
  }

  return pb.JsonErrorData(
    msg: msg,
    doc: utf8Length(doc) <= maxPayloadLength ? doc : null,
    pos: pos,
    lineno: lineno,
    colno: colno,
  );
}

/// [value] as PyO3 extracts a Rust `String`: a `str` with a UTF-8 form.
String? _pythonStr(MontyValue? value) => switch (value) {
  MontyString(value: final text) when !hasUnpairedSurrogate(text) => text,
  _ => null,
};

/// [value] as PyO3 extracts a 64-bit `usize`: an `int` (a `bool` among
/// them) from 0 to 2^64 - 1.
Int64? _usize(MontyValue? value) => switch (value) {
  MontyBool(value: final b) => b ? Int64.ONE : Int64.ZERO,
  // On dart2js an int may exceed 64 bits, so its range is checked as a
  // big int's.
  MontyInt(value: final n) => _u64(BigInt.from(n)),
  MontyBigInt(value: final n) => _u64(n),
  _ => null,
};

Int64? _u64(BigInt n) => !n.isNegative && n.bitLength <= 64
    ? Int64.parseHex(n.toRadixString(16))
    : null;

/// An [OsCallNotHandledException] an OS handler's future failed with.
///
/// Upstream declines only a synchronous `NOT_HANDLED`. One a coroutine
/// returns is a value it cannot convert, raised in the sandbox as
/// `TypeError`, for every call, `asyncio.sleep` and `time.sleep` included
/// (monty-python 1.3.0 `pool.rs:2291-2295`: only the synchronous result is
/// compared with `NOT_HANDLED`). [encodeHostException] raises this as that
/// `TypeError`.
// host_answers_test.dart asserts the decline's exception text.
// ignore: unnecessarily-public-code
final class AsyncDecline implements Exception {
  /// A decline from a future.
  // host_answers_test.dart asserts const AsyncDecline().toString().
  // ignore: unnecessarily-public-code
  const AsyncDecline();

  /// The `TypeError`'s message: upstream's conversion refusal:
  /// ("Cannot convert pydantic_monty._NotHandledSentinel to Monty value
  /// — wrap class instances in pydantic_monty.ClassInstance(...)"), naming
  /// the Dart classes as the writer's refusal does.
  // This message is part of the host conversion refusal contract.
  // ignore: unnecessarily-public-code
  static const String message =
      'Cannot convert OsCallNotHandledException to Monty value — wrap class '
      'instances in ClassInstance(...)';

  @override
  String toString() => 'AsyncDecline: $message';
}

/// Converts a host throw into the Python exception sent to the worker.
///
/// [PythonRefusal] retains its Python error. An [ExternalException] retains
/// its requested type. Any other throw becomes `Exception` with its own text.
pb.RaisedException encodeHostException(Object error) =>
    _rawHostException(hostConversionError(error));

pb.RaisedException _rawHostException(Object error) => switch (error) {
  PythonRefusal(:final excType, :final text) => pb.RaisedException(
    excType: excType,
    message: text,
  ),
  ExternalException(:final excType, :final message, :final attributes) =>
    raisedException(
      excType.name,
      message ?? _noArgText(excType.name),
      attributes,
    ),
  AsyncDecline() => pb.RaisedException(
    excType: 'TypeError',
    message: AsyncDecline.message,
  ),
  _ => _fallback(error),
};

/// `NotImplementedError` for a transport refusal, otherwise `Exception`
/// carrying [error]'s text, read as [raisedException] reads a
/// message. With no message when the text cannot be had, as upstream's
/// `exception_arg` gives none when `str()` fails.
pb.RaisedException _fallback(Object error) {
  final mapped = _boundaryError(error);
  if (mapped != null) return mapped;
  String? text;
  try {
    text = '$error';
  } on Object {
    text = null;
  }

  return raisedException('Exception', text, const {});
}

/// The message upstream's `exception_arg` reads off an exception raised
/// with no argument: its `str()`, which is `'None'` for a `SyntaxError`
/// (whose `msg` is None) and `''` for every other type.
String _noArgText(String excType) => excType == 'SyntaxError' ? 'None' : '';

pb.RaisedException? _boundaryError(Object error) => switch (error) {
  TransportFeatureNotYetSupportedException(:final message) =>
    pb.RaisedException(excType: 'NotImplementedError', message: message),
  _ => null,
};

extension on ArenaWriter {
  T _invocationScope<T>(MontyValue wrapper, T Function() read) =>
      _readInScope(this, wrapper, read);
}

extension on ArenaWriter {
  _HostClass _hostClass(ClassType<Object> child) => child.value.type == null
      ? _HostClass.of(child)
      : _invocationScope(child, () => _HostClass.of(child));
}

T _readInScope<T>(ArenaWriter writer, MontyValue wrapper, T Function() read) =>
    hostConversionScope(null, () {
      final scope = writer._host(wrapper).invocationScope;

      if (scope != null) return scope(wrapper, read) as T;
      final declared = switch (wrapper) {
        ClassType(:final value) => value.type != null,
        ClassInstance(:final classType) => classType.value.type != null,
        _ => false,
      };
      return declared
          ? HostInvocation.scope(
              read,
              (function, _, _) => HostInvocation.unregistered(function.name),
              acceptsCallable: (_, _) => false,
              validateCallable: null,
            )
          : read();
    });
