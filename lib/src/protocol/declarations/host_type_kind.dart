part of 'host_default.dart';

/// The descriptor categories retained by declaration metadata.
enum HostTypeKind {
  /// Portable integer.
  intValue,

  /// Arbitrary integer.
  bigInt,

  /// Floating point.
  floatValue,

  /// Boolean.
  boolean,

  /// String.
  string,

  /// Bytes.
  bytes,

  /// Tagged value.
  any,

  /// Empty record.
  none,

  /// Nullable child.
  nullable,

  /// Optional child.
  omittable,

  /// List element.
  list,

  /// Set element.
  set,

  /// Map keys and values.
  map,

  /// Ordered tuple elements.
  tuple,

  /// Tagged alternatives.
  union,

  /// Constrained scalar.
  literal,

  /// Callable shape.
  callable,

  /// Nominal codec identity.
  nominal,
}

/// A package-owned Python annotation and its canonical Dart representation.
final class HostType<T> extends _HostConversionType<T> {
  const HostType._(
    this.kind,
    this.annotation, {
    this.arguments = const [],
    this.callableShape,
    this.literals = const [],
    this.qualifiedName,
    this.codecId,
    this.codecVersion,
  }) : _validation = (kind: kind, acceptsValue: _isHostValue<T>);

  /// The descriptor category.
  final HostTypeKind kind;

  /// Converted scalar literal values for this descriptor.
  final List<MontyValue> literals;

  /// A callable's handler-free signature.
  final HostCallableShape? callableShape;

  /// The qualified Python nominal identity.
  final String? qualifiedName;

  /// The nominal codec's stable identity.
  final String? codecId;

  /// The nominal codec's version.
  final int? codecVersion;

  /// The Python annotation for this descriptor.
  final String annotation;

  /// The nested descriptors in annotation order.
  final List<HostType<Object?>> arguments;

  /// The canonical Dart representation, independent of covariant widening.
  Type get representation => T;

  final ({HostTypeKind kind, bool Function(Object?) acceptsValue}) _validation;
}

/// Descriptor metadata for hand-written host declarations.
final class HostTypes {
  const HostTypes._();

  /// Portable Python integers represented by Dart integers.
  static const intValue = HostType<int>._(HostTypeKind.intValue, 'int');

  /// Arbitrary-precision Python integers.
  static const bigInt = HostType<BigInt>._(HostTypeKind.bigInt, 'int');

  /// Python floating-point values.
  static const floatValue = HostType<double>._(
    HostTypeKind.floatValue,
    'float',
  );

  /// Python booleans.
  static const boolean = HostType<bool>._(HostTypeKind.boolean, 'bool');

  /// Python strings.
  static const string = HostType<String>._(HostTypeKind.string, 'str');

  /// Python byte strings.
  static const bytes = HostType<Uint8List>._(HostTypeKind.bytes, 'bytes');

  /// Tagged Python values.
  static const any = HostType<MontyValue>._(HostTypeKind.any, 'Any');

  /// Python None as the empty Dart record.
  static const none = HostType<()>._(HostTypeKind.none, 'None');

  /// A nullable representation with explicit Python None.
  static HostType<T?> nullable<T>(HostType<T> type) {
    _checkType<T>(type, 'nullable');

    return HostType._(
      HostTypeKind.nullable,
      '${type.annotation} | None',
      arguments: List.unmodifiable([type]),
    );
  }

  /// A Python list with a typed element descriptor.
  static HostType<List<T>> list<T>(HostType<T> type) {
    _checkType<T>(type, 'list');

    return HostType._(
      HostTypeKind.list,
      'list[${type.annotation}]',
      arguments: List.unmodifiable([type]),
    );
  }

  /// A Python set with a typed element descriptor.
  static HostType<Set<T>> set<T>(HostType<T> type) {
    _checkType<T>(type, 'set');

    return HostType._(
      HostTypeKind.set,
      'set[${type.annotation}]',
      arguments: List.unmodifiable([type]),
    );
  }

  /// A Python dictionary with typed keys and values.
  static HostType<Map<K, V>> map<K, V>(HostType<K> key, HostType<V> value) {
    _checkType<K>(key, 'map.key');
    _checkType<V>(value, 'map.value');

    return HostType._(
      HostTypeKind.map,
      'dict[${key.annotation}, ${value.annotation}]',
      arguments: List.unmodifiable([key, value]),
    );
  }

  /// An optional value whose absence differs from None.
  static HostType<HostOptional<T>> omittable<T>(HostType<T> type) {
    _checkType<T>(type, 'omittable');

    return HostType._(
      HostTypeKind.omittable,
      type.annotation,
      arguments: List.unmodifiable([type]),
    );
  }

  /// A fixed sequence of ordered element descriptors.
  static HostType<List<Object?>> tuple(List<HostType<Object?>> elements) =>
      HostType._(
        HostTypeKind.tuple,
        elements.isEmpty
            ? 'tuple[()]'
            : 'tuple[${elements.map((e) => e.annotation).join(', ')}]',
        arguments: List.unmodifiable(elements),
      );

  /// Explicitly tagged alternatives in declaration order.
  static HostType<HostUnion> union(List<HostType<Object?>> alternatives) {
    if (alternatives.isEmpty) {
      throw const InvalidHostDeclaration._('union', 'Must be nonempty');
    }

    return HostType._(
      HostTypeKind.union,
      alternatives.map((e) => e.annotation).join(' | '),
      arguments: List.unmodifiable(alternatives),
    );
  }

  /// A scalar descriptor constrained to an ordered set of literal values.
  static HostType<T> literal<T>(HostType<T> base, List<T> values) {
    _checkLiteralBase(base, values);
    if (values.isEmpty) {
      throw ArgumentError.value(values, 'values', 'Must be nonempty');
    }
    _checkType<T>(base, 'literal');
    final literals = List<MontyValue>.unmodifiable(
      values.map(
        (value) => switch (base.kind) {
          HostTypeKind.floatValue => MontyFloat(value as double),
          HostTypeKind.none => const MontyNone(),
          _ => MontyValue.fromDart(value),
        },
      ),
    );
    final annotation = values
        .map(
          (value) => switch (value) {
            final Object literal => _literalAnnotation(literal, base.kind),
            null => 'None',
          },
        )
        .join(', ');

    return HostType._(
      HostTypeKind.literal,
      'Literal[$annotation]',
      arguments: List.unmodifiable([base]),
      literals: literals,
    );
  }

  /// A callable descriptor without a handler or receiver.
  static HostType<ExternalFunction> callable(HostCallableShape declaration) =>
      _callableType(declaration);

  /// A nominal identity retaining its codec without invoking it.
  static HostType<T> nominal<T, P>(
    String name, {
    required HostType<P> payload,
    required HostCodec<T, P> codec,
    required String codecId,
    required int codecVersion,
  }) {
    _validateNominal(name, payload, codec, codecId, codecVersion);

    return _NominalType(name, payload, codec, codecId, codecVersion);
  }
}

String _literalAnnotation(Object value, HostTypeKind kind) => switch (value) {
  _ when identical(value, ()) => 'None',
  bool flag => flag ? 'True' : 'False',
  String text => jsonEncode(text),
  Uint8List bytes => _bytesLiteral(bytes),
  double number => _floatLiteral(number, kind),
  _ => '$value',
};

String _floatLiteral(double number, HostTypeKind kind) => switch (number) {
  _ when number.isNaN => 'float("nan")',
  _ when number.isInfinite =>
    number.isNegative ? 'float("-inf")' : 'float("inf")',
  _ when kind == HostTypeKind.floatValue => exactDoubleText(number),
  _ => '$number',
};

String _bytesLiteral(Uint8List bytes) {
  final result = StringBuffer("b'");
  for (final byte in bytes) {
    result.write(switch (byte) {
      39 => r"\'",
      92 => r'\\',
      >= 32 && <= 126 => String.fromCharCode(byte),
      _ => '\\x${byte.toRadixString(16).padLeft(2, '0')}',
    });
  }
  result.write("'");

  return result.toString();
}

final class _NominalType<T, P> extends HostType<T> {
  _NominalType(
    String name,
    HostType<P> payload,
    this.codec,
    String id,
    int version,
  ) : super._(
        HostTypeKind.nominal,
        name,
        arguments: List.unmodifiable([payload]),
        qualifiedName: name,
        codecId: id,
        codecVersion: version,
      );
  final HostCodec<T, P> codec;
}

/// The typed conversion contract retained by nominal metadata.
abstract interface class HostCodec<T, P> {
  /// Encodes a host value into its declared payload.
  P encode(T value);

  /// Decodes the declared payload into a host value.
  T decode(P payload);
}

/// A union value with an explicit zero-based alternative tag.
final class HostUnion {
  /// Retains the selected alternative and its value.
  const HostUnion(this.alternative, this.value);

  /// The selected descriptor index.
  final int alternative;

  /// The value represented by that descriptor.
  final Object? value;
}

void _checkLiteralValues<T>(List<T> values) {
  // NaN literal identities differ between annotation evaluations.
  if (values.any((value) => value is double && value.isNaN)) {
    throw const InvalidHostDeclaration._(
      'literal',
      'NaN literals are unsupported',
    );
  }
}

HostType<ExternalFunction> _callableType(HostCallableShape declaration) {
  final annotation = declaration.result.annotation;
  if (annotation == 'Literal' || annotation == 'Optional') {
    throw InvalidHostDeclaration._(
      annotation,
      'Unsupported annotation: Callable[..., $annotation]',
    );
  }

  return HostType._(
    HostTypeKind.callable,
    'Callable[..., $annotation]',
    callableShape: declaration,
  );
}

void _checkLiteralBase<T>(HostType<T> base, List<T> values) {
  const scalarKinds = {
    HostTypeKind.intValue,
    HostTypeKind.bigInt,
    HostTypeKind.floatValue,
    HostTypeKind.boolean,
    HostTypeKind.string,
    HostTypeKind.bytes,
    HostTypeKind.none,
  };
  if (!scalarKinds.contains(base.kind)) {
    throw ArgumentError.value(base, 'base', 'Must be scalar');
  }
  _checkLiteralValues(values);
}
