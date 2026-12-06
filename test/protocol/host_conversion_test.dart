@Tags(['cell'])
library;

import 'dart:typed_data';

import 'package:dart_monty/src/protocol/arena_writer.dart';
import 'package:dart_monty/src/protocol/declarations/host_default.dart';
import 'package:dart_monty/src/protocol/declarations/host_optional.dart';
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

void main() {
  const eager = ExposurePolicies(eagerAttrs: ExposurePolicy.allPublic());

  test('any preserves main raw wrappers without reading getters', () {
    var reads = 0;
    final type = ClassType(
      HostClass<Object>(
        'Raw',
        attributes: {'constant': () => ++reads},
        instance: (
          fields: {'field': (_) => ++reads},
          properties: {},
          methods: {},
        ),
      ),
      policies: eager,
    );
    final instance = ClassInstance(Object(), classType: type, policies: eager);
    for (final value in <MontyValue>[type, instance]) {
      expect(_conversion.encode(HostTypes.any, value), same(value));
      expect(_decode(HostTypes.any, value), same(value));
    }
    expect(reads, 0);
  });

  test('raw class getter failure precedes missing registry as on main', () {
    final failure = StateError('raw getter');
    final type = ClassType(
      HostClass<Object>('Raw', attributes: {'constant': () => throw failure}),
      policies: eager,
    );
    expect(() => ArenaWriter().add(type), throwsA(same(failure)));
  });

  test('contract errors expose immutable inspection data', () {
    try {
      _conversion.encode(
        HostTypes.literal(HostTypes.intValue, [1]),
        2,
        path: 'tools.f',
      );
      fail('accepted invalid result');
    } on HostCallbackContractError catch (error) {
      expect(error.path, 'tools.f');
      expect(error.parameterPath, 'result');
      expect(error.reason, 'result: expected Literal[1]');
      expect(error.identities, isEmpty);
      expect(error.sourceLocations, isEmpty);
      expect(error.identities.clear, throwsUnsupportedError);
      expect(error.sourceLocations.clear, throwsUnsupportedError);
      expect(error.expected, isNull);
      expect(error.actual, isNull);
      expect(error.toString(), 'HostCallbackContractError: ${error.reason}');
    }
  });

  test('nested result failures retain the callable identity', () {
    expect(
      () => _conversion.encode(
        HostTypes.list(HostTypes.literal(HostTypes.intValue, [1])),
        [1, 2],
        path: 'tools.f',
      ),
      throwsA(
        isA<HostCallbackContractError>()
            .having((error) => error.path, 'path', 'tools.f')
            .having(
              (error) => error.parameterPath,
              'parameterPath',
              'result[1]',
            ),
      ),
    );
  });

  test('scalar kinds round trip without generic numeric inference', () {
    expect(_decode(HostTypes.intValue, const MontyBool(true)), 1);
    expect(
      _decode(HostTypes.bigInt, const MontyBool(false)),
      BigInt.zero,
    );
    expect(
      _decode(HostTypes.floatValue, const MontyBool(true)),
      1.0,
    );
    expect(_decode(HostTypes.floatValue, const MontyInt(2)), 2.0);
    expect(
      _decode(HostTypes.boolean, const MontyBool(true)),
      isTrue,
    );
    expect(_conversion.encode(HostTypes.boolean, true), const MontyBool(true));
    expect(_conversion.encode(HostTypes.string, 'x'), const MontyString('x'));
    expect(_decode(HostTypes.string, const MontyString('x')), 'x');
    final bytes = Uint8List.fromList([0, 255]);
    expect(
      _decode(
        HostTypes.bytes,
        _conversion.encode(HostTypes.bytes, bytes),
      ),
      bytes,
    );
    expect(_decode(HostTypes.none, const MontyNone()), ());
    expect(_conversion.encode(HostTypes.none, ()), const MontyNone());
    final huge = BigInt.one << 200;
    expect(
      _decode(
        HostTypes.bigInt,
        _conversion.encode(HostTypes.bigInt, huge),
      ),
      huge,
    );
  });

  test('portable integer boundaries and tagged integral doubles', () {
    for (final integer in [-9007199254740992, 9007199254740992]) {
      expect(
        _decode(
          HostTypes.intValue,
          MontyBigInt(BigInt.from(integer)),
        ),
        integer,
      );
      expect(
        _conversion.encode(HostTypes.intValue, integer),
        MontyInt(integer),
      );
    }
    for (final number in [1.0, -0.0, double.infinity, double.nan]) {
      final encoded = _conversion.encode(HostTypes.floatValue, number);
      expect(encoded, isA<MontyFloat>());
      final decoded = _decode(HostTypes.floatValue, encoded);
      expect(decoded.isNaN, number.isNaN);
      expect(decoded.isNegative, number.isNegative);
      expect(
        () => _decode(HostTypes.intValue, encoded),
        throwsA(_failure('value')),
      );
    }
    expect(
      _decode(
        HostTypes.floatValue,
        MontyBigInt((BigInt.one << 53) + BigInt.one),
      ),
      9007199254740992.0,
    );
  });

  test('nested containers retain reified Dart types', () {
    final type = HostTypes.map(
      HostTypes.string,
      HostTypes.list(HostTypes.set(HostTypes.intValue)),
    );
    final input = <String, List<Set<int>>>{
      'x': [
        {1, 2},
      ],
    };
    final output = _decode(type, _conversion.encode(type, input));
    expect(output, input);
    expect(output, isA<Map<String, List<Set<int>>>>());
    final tuple = HostTypes.tuple([
      HostTypes.string,
      HostTypes.nullable<int>(HostTypes.intValue),
    ]);
    final result = _decode(
      tuple,
      _conversion.encode(tuple, ['x', null]),
    );
    expect(result, ['x', null]);
    expect(() => result[0] = 'y', throwsUnsupportedError);
    final optional = HostTypes.omittable(
      HostTypes.nullable<String>(HostTypes.string),
    );
    final present = _decode(optional, const MontyNone());
    expect(present, isA<HostOptional<String?>>());
    expect(present.isPresent, isTrue);
    expect(present.value, isNull);
    expect(_conversion.encode(optional, present), const MontyNone());
  });

  test('Any retains recursive numeric and callable identity', () {
    final reference = ExternalFunction('f', (args, kwargs) => 0);
    final input = MontyList([const MontyFloat(1), reference]);
    expect(_decode(HostTypes.any, input), same(input));
    expect(_conversion.encode(HostTypes.any, input), same(input));
  });

  test('map and set conversion applies Python key equality', () {
    final map = HostTypes.map(HostTypes.any, HostTypes.string);
    final wire = MontyDict(const [
      (MontyBool(true), MontyString('first')),
      (MontyInt(1), MontyString('last')),
    ]);
    final output = _decode(map, wire);
    expect(output.length, 1);
    expect(output.keys.single, isA<MontyBool>());
    expect(output.values.single, 'last');
    expect(
      _decode(
        HostTypes.set(HostTypes.any),
        MontySet(const [MontyBool(true), MontyInt(1)]),
      ),
      hasLength(1),
    );
  });

  test('nested conversion failure has zero handler entries', () {
    var entries = 0;
    final type = HostTypes.list(
      HostTypes.map(HostTypes.string, HostTypes.intValue),
    );
    void dispatch(MontyValue value) {
      final converted = _decode(type, value, path: 'f.items');
      entries++;
      expect(converted, isNotEmpty);
    }

    expect(
      () => dispatch(
        MontyList([
          MontyDict(const [(MontyString('x'), MontyFloat(1))]),
        ]),
      ),
      throwsA(_failure('f.items[0].values[0]')),
    );
    expect(entries, 0);
    dispatch(
      MontyList([
        MontyDict(const [(MontyString('x'), MontyInt(1))]),
      ]),
    );
    expect(entries, 1);
  });

  test('failure kinds report element paths', () {
    final cases = <(HostType<Object?>, MontyValue, String)>[
      (HostTypes.intValue, MontyBigInt(BigInt.one << 54), 'value'),
      (HostTypes.floatValue, MontyBigInt(BigInt.one << 2000), 'value'),
      (HostTypes.bigInt, const MontyFloat(1), 'value'),
      (HostTypes.boolean, const MontyInt(1), 'value'),
      (HostTypes.string, const MontyNone(), 'value'),
      (HostTypes.bytes, const MontyString('x'), 'value'),
      (HostTypes.none, const MontyString('x'), 'value'),
      (
        HostTypes.nullable<String>(HostTypes.string),
        const MontyInt(1),
        'value',
      ),
      (HostTypes.omittable(HostTypes.string), const MontyInt(1), 'value'),
      (HostTypes.list(HostTypes.intValue), MontyTuple(const []), 'value'),
      (HostTypes.set(HostTypes.intValue), MontyList(const []), 'value'),
      (HostTypes.tuple([HostTypes.intValue]), MontyTuple(const []), 'value'),
      (
        HostTypes.map(HostTypes.intValue, HostTypes.string),
        MontyDict(const [(MontyString('x'), MontyString('y'))]),
        'value.keys[0]',
      ),
    ];
    var entries = 0;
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
        HostTypes.omittable(HostTypes.string),
        const HostOptional<String>.absent(),
      ),
      throwsA(_resultFailure('result')),
    );
  });
}
