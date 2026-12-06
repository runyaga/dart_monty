@Tags(['cell'])
library;

import 'package:dart_monty/src/protocol/declarations/host_default.dart';
import 'package:dart_monty/src/protocol/monty_snapshot.dart';
import 'package:dart_monty/src/protocol/python_exception.g.dart';
import 'package:dart_monty/src/protocol/values/monty_value.dart';
import 'package:test/test.dart';

bool _reject(ExternalFunction reference, HostCallableShape shape) => false;
const _conversion = HostValueConversion(acceptsCallable: _reject);

T _decode<T>(HostType<T> type, MontyValue value, {String path = 'value'}) =>
    HostExecutable.argument(
          HostParameter.positionalOnly(path, type),
          value,
          _conversion,
        )
        as T;

Matcher _failure(String path) => isA<ExternalException>()
    .having((error) => error.excType, 'type', PythonException.typeError)
    .having((error) => error.message, 'path', startsWith('$path:'));

Matcher _resultFailure(String path) => isA<HostCallbackContractError>().having(
  (error) => error.parameterPath,
  'path',
  path,
);

Matcher _unionValue(HostUnion expected) => isA<HostUnion>()
    .having((value) => value.alternative, 'alternative', expected.alternative)
    .having(
      (value) => value.value,
      'value',
      expected.value is HostUnion
          ? _unionValue(expected.value! as HostUnion)
          : expected.value,
    );

void main() {
  test('bigInt union alternatives retain small integer tags', () {
    final type = HostTypes.union([HostTypes.intValue, HostTypes.bigInt]);
    for (final integer in [
      -(BigInt.one << 53),
      -BigInt.one,
      BigInt.zero,
      BigInt.one,
      BigInt.one << 53,
    ]) {
      final value = HostUnion(1, integer);
      expect(
        _decode(type, _conversion.encode(type, value)),
        _unionValue(value),
      );
    }
    expect(_decode(type, const MontyInt(1)).alternative, 0);
    expect(
      _decode(
        HostTypes.union([HostTypes.intValue]),
        MontyBigInt(BigInt.one),
      ).value,
      1,
    );
  });

  test('exact union alternatives take precedence over Any', () {
    for (final (specific, wire) in <(HostType<Object?>, MontyValue)>[
      (HostTypes.string, const MontyString('x')),
      (HostTypes.none, const MontyNone()),
      (HostTypes.list(HostTypes.string), MontyList(const [MontyString('x')])),
      (HostTypes.boolean, const MontyBool(true)),
      (HostTypes.intValue, const MontyInt(1)),
      (HostTypes.bigInt, MontyBigInt(BigInt.one)),
      (HostTypes.floatValue, const MontyFloat(1)),
    ]) {
      final type = HostTypes.union([HostTypes.any, specific]);
      final decoded = _decode(type, wire);
      expect(decoded.alternative, 1, reason: specific.annotation);
      expect(_conversion.encode(type, decoded).runtimeType, wire.runtimeType);
    }
    final fallback = HostTypes.union([HostTypes.any, HostTypes.string]);
    const wire = MontyBool(false);
    expect(_decode(fallback, wire), _unionValue(const HostUnion(0, wire)));
  });

  test('Literal membership distinguishes Python numeric types', () {
    final integer = HostTypes.literal(HostTypes.intValue, [1]);
    expect(
      () => _decode(integer, const MontyBool(true)),
      throwsA(_failure('value')),
    );
    expect(_decode(integer, const MontyInt(1)), 1);
    expect(_decode(integer, MontyBigInt(BigInt.one)), 1);
    final floating = HostTypes.literal(HostTypes.floatValue, [1.0]);
    for (final wire in [const MontyBool(true), const MontyInt(1)]) {
      expect(() => _decode(floating, wire), throwsA(_failure('value')));
    }
    expect(_decode(floating, const MontyFloat(1)), 1.0);
    final zero = HostTypes.literal(HostTypes.floatValue, [0.0]);
    final negativeZero = _decode(zero, const MontyFloat(-0));
    expect(negativeZero, 0.0);
    expect(negativeZero.isNegative, isTrue);
    final bigInteger = HostTypes.literal(HostTypes.bigInt, [BigInt.one]);
    expect(_decode(bigInteger, const MontyInt(1)), BigInt.one);
    final boolean = HostTypes.literal(HostTypes.boolean, [true]);
    expect(_decode(boolean, const MontyBool(true)), isTrue);
    expect(
      () => _decode(boolean, const MontyInt(1)),
      throwsA(_failure('value')),
    );
  });

  test('nominal codec versions require an exact integer tag', () {
    final codec = _BoxCodec();
    final type = HostTypes.nominal<_Box, List<int>>(
      'Box',
      payload: HostTypes.list(HostTypes.intValue),
      codec: codec,
      codecId: 'box',
      codecVersion: 1,
    );
    final encoded = _conversion.encode(type, const _Box([1])) as MontyDict;
    for (final version in [const MontyBool(true), const MontyFloat(1)]) {
      final pairs = List<(MontyValue, MontyValue)>.of(encoded.pairs);
      pairs[2] = (pairs[2].$1, version);
      expect(
        () => _decode(type, MontyDict(pairs)),
        throwsA(_failure('value')),
      );
    }
    expect(codec.decodes, 0);
  });

  test('set encoding rejects Python-equal converted elements', () {
    final element = HostTypes.union([HostTypes.boolean, HostTypes.intValue]);
    expect(
      () => _conversion.encode(HostTypes.set(element), {
        const HostUnion(0, true),
        const HostUnion(1, 1),
      }),
      throwsA(_resultFailure('result[1]')),
    );
  });

  test('map encoding rejects Python-equal converted keys', () {
    final key = HostTypes.union([HostTypes.boolean, HostTypes.intValue]);
    expect(
      () => _conversion.encode(HostTypes.map(key, HostTypes.string), {
        const HostUnion(0, true): 'first',
        const HostUnion(1, 1): 'last',
      }),
      throwsA(_resultFailure('result.keys[1]')),
    );
  });

  test('multi-alternative union failures retain the nested path', () {
    expect(
      () => _decode(
        HostTypes.union([
          HostTypes.string,
          HostTypes.list(HostTypes.intValue),
          HostTypes.boolean,
        ]),
        MontyList(const [MontyString('bad')]),
      ),
      throwsA(_failure('value[0]')),
    );
  });

  test('callable encoding rejects an unregistered reference', () {
    var entries = 0;
    final reference = ExternalFunction('f', (args, kwargs) => entries++);
    final type = HostTypes.callable(
      HostCallableShape(parameters: [], result: HostTypes.intValue),
    );
    expect(
      () => _conversion.encode(type, reference),
      throwsA(_resultFailure('result')),
    );
    expect(entries, 0);
  });

  test('float widening rejects map key and set element collisions', () {
    final keys = [
      MontyBigInt(BigInt.one << 53),
      MontyBigInt((BigInt.one << 53) + BigInt.one),
    ];
    expect(
      () => _decode(
        HostTypes.map(HostTypes.floatValue, HostTypes.string),
        MontyDict([for (final key in keys) (key, const MontyString('x'))]),
        path: 'f.items',
      ),
      throwsA(_failure('f.items.keys[1]')),
    );
    expect(
      () => _decode(
        HostTypes.set(HostTypes.floatValue),
        MontySet(keys),
        path: 'f.items',
      ),
      throwsA(_failure('f.items[1]')),
    );
  });

  test('single-alternative union failures retain the nested path', () {
    expect(
      () => _decode(
        HostTypes.union([HostTypes.list(HostTypes.intValue)]),
        MontyList(const [MontyString('bad')]),
      ),
      throwsA(_failure('value[0]')),
    );
  });

  test('nested unions receive exact-kind preference', () {
    final type = HostTypes.union([
      HostTypes.intValue,
      HostTypes.union([HostTypes.boolean]),
    ]);
    final union = _decode(type, const MontyBool(true));
    expect(union.alternative, 1);
    final nested = union.value! as HostUnion;
    expect(nested.alternative, 0);
    expect(nested.value, isTrue);
  });

  test('nested union literal rejection defers to an exact alternative', () {
    final type = HostTypes.union([
      HostTypes.union([
        HostTypes.literal<bool>(HostTypes.boolean, [true]),
        HostTypes.intValue,
      ]),
      HostTypes.boolean,
    ]);
    final decoded = _decode(type, const MontyBool(false));
    expect(decoded.alternative, 1);
    expect(decoded.value, isFalse);
  });

  test('nested unions preserve canonical alternatives through round trips', () {
    final nested = HostTypes.union([
      HostTypes.literal<bool>(HostTypes.boolean, [true]),
      HostTypes.intValue,
    ]);
    final types = [
      HostTypes.union([nested, HostTypes.boolean]),
      HostTypes.union([
        HostTypes.union([nested]),
        HostTypes.boolean,
      ]),
    ];
    for (final (index, type) in types.indexed) {
      final values = [
        const HostUnion(1, false),
        for (final inner in [
          const HostUnion(0, true),
          const HostUnion(1, 0),
          const HostUnion(1, 2),
        ])
          HostUnion(0, index == 0 ? inner : HostUnion(0, inner)),
      ];
      for (final value in values) {
        expect(
          _decode(type, _conversion.encode(type, value)),
          _unionValue(value),
        );
      }
    }
  });

  test('nested unions check container elements before coercion fallback', () {
    final nested = HostTypes.union([
      HostTypes.list(HostTypes.literal<bool>(HostTypes.boolean, [true])),
      HostTypes.list(HostTypes.intValue),
    ]);
    final wire = MontyList(const [MontyBool(false)]);
    final type = HostTypes.union([
      nested,
      HostTypes.list(HostTypes.boolean),
    ]);
    expect(
      _decode(type, wire),
      _unionValue(const HostUnion(1, [false])),
    );
    expect(
      _decode(HostTypes.union([nested]), wire),
      _unionValue(const HostUnion(0, HostUnion(1, [0]))),
    );
  });

  test('unions prefer exact tags then declaration order', () {
    final type = HostTypes.union([
      HostTypes.floatValue,
      HostTypes.intValue,
      HostTypes.boolean,
    ]);
    for (final (wire, index) in <(MontyValue, int)>[
      (const MontyBool(true), 2),
      (const MontyInt(1), 1),
      (const MontyFloat(1), 0),
    ]) {
      final union = _decode(type, wire);
      expect(union.alternative, index);
      expect(_conversion.encode(type, union).runtimeType, wire.runtimeType);
    }
    final ordered = HostTypes.union([HostTypes.bigInt, HostTypes.intValue]);
    expect(_decode(ordered, const MontyInt(1)).alternative, 0);
    final fallback = HostTypes.union([HostTypes.string, HostTypes.floatValue]);
    expect(_decode(fallback, const MontyInt(1)).alternative, 1);
  });

  test('Literal validates membership in both directions', () {
    final type = HostTypes.literal<String>(HostTypes.string, ['x']);
    expect(_decode(type, const MontyString('x')), 'x');
    expect(_conversion.encode(type, 'x'), const MontyString('x'));
    expect(
      () => _decode(type, const MontyString('y')),
      throwsA(_failure('value')),
    );
    expect(
      () => _conversion.encode(type, 'y'),
      throwsA(_resultFailure('result')),
    );
  });

  test('nominal identity and payload validate before codec entry', () {
    final codec = _BoxCodec();
    final type = HostTypes.nominal<_Box, List<int>>(
      'Box',
      payload: HostTypes.list(HostTypes.intValue),
      codec: codec,
      codecId: 'box',
      codecVersion: 2,
    );
    final encoded = _conversion.encode(type, const _Box([1, 2]));
    expect(_decode(type, encoded).values, [1, 2]);
    expect(codec.decodes, 1);
    final pairs = (encoded as MontyDict).pairs;
    for (final i in [0, 1, 2, 3]) {
      final invalid = List<(MontyValue, MontyValue)>.of(pairs);
      invalid[i] = (pairs[i].$1, const MontyString('wrong'));
      expect(
        () => _decode(type, MontyDict(invalid)),
        throwsA(isA<ExternalException>()),
      );
    }
    expect(
      () => _decode(type, MontyList(const [])),
      throwsA(_failure('value')),
    );
    expect(codec.decodes, 1);
  });

  test(
    'callables require registration and preserve references without invocation',
    () {
      var entries = 0;
      final reference = ExternalFunction('f', (args, kwargs) => entries++);
      final shape = HostCallableShape(
        parameters: [],
        result: HostTypes.intValue,
      );
      final type = HostTypes.callable(shape);
      final context = HostValueConversion(
        acceptsCallable: (ref, declaration) =>
            identical(ref, reference) && identical(declaration, shape),
      );
      expect(
        HostExecutable.argument(
          HostParameter.positionalOnly('value', type),
          reference,
          context,
        ),
        same(reference),
      );
      expect(context.encode(type, reference), same(reference));
      expect(
        () => _decode(type, reference),
        throwsA(_failure('value')),
      );
      expect(entries, 0);
    },
  );

  test('advanced failures have zero handler entries', () {
    var entries = 0;
    final cases = <(HostType<Object?>, MontyValue, String)>[
      (
        HostTypes.union([HostTypes.boolean, HostTypes.string]),
        const MontyNone(),
        'value',
      ),
      (
        HostTypes.literal<String>(HostTypes.string, ['x']),
        const MontyString('y'),
        'value',
      ),
      (
        HostTypes.callable(
          HostCallableShape(parameters: [], result: HostTypes.none),
        ),
        const MontyNone(),
        'value',
      ),
      (
        HostTypes.nominal<_Box, List<int>>(
          'Box',
          payload: HostTypes.list(HostTypes.intValue),
          codec: _BoxCodec(),
          codecId: 'box',
          codecVersion: 1,
        ),
        MontyDict(const []),
        'value',
      ),
    ];
    for (final (type, value, path) in cases) {
      void dispatch() {
        _decode(type, value);
        entries++;
      }

      expect(dispatch, throwsA(_failure(path)));
    }
    expect(entries, 0);
    expect(
      () => _conversion.encode(
        HostTypes.union([HostTypes.string]),
        const HostUnion(2, 'x'),
      ),
      throwsA(_resultFailure('result')),
    );
    expect(
      () => _conversion.encode(
        HostTypes.union([HostTypes.string]),
        const HostUnion(0, 1),
      ),
      throwsA(_resultFailure('result')),
    );
  });
}

final class _Box {
  const _Box(this.values);
  final List<int> values;
}

final class _BoxCodec implements HostCodec<_Box, List<int>> {
  int decodes = 0;
  @override
  List<int> encode(_Box value) => value.values;
  @override
  _Box decode(List<int> payload) {
    decodes++;
    return _Box(payload);
  }
}
