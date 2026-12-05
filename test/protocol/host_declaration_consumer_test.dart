import 'package:dart_monty/dart_monty.dart';
import 'package:test/test.dart';

void main() {
  const value = HostParameter.positionalOnly('value', HostTypes.intValue);
  const factor = HostParameter.keywordOnly(
    'factor',
    HostTypes.intValue,
    defaultValue: HostDefault.value(2),
  );

  test('public consumer inspects const metadata without handlers', () {
    final declaration = HostCallableShape(
      parameters: [value, factor],
      result: HostTypes.intValue,
      isAsync: true,
    );
    expect(declaration.parameters.first, same(value));
    expect(value.defaultValue, isNull);
    expect(factor.defaultValue!.value, 2);
    expect(declaration.result.representation, int);
    expect(declaration.isAsync, isTrue);
    var created = 0;
    final recipe = HostDefault<int>.recipe(
      id: 'counter',
      version: 1,
      create: () => ++created,
    );
    expect(recipe.isRecipe, isTrue);
    expect(() => recipe.value, throwsStateError);
    expect(created, 0);
    expect(const HostDefault<String?>.value(null).value, isNull);
    expect(const HostDefault<()>.value(()).value, ());
    final values = [1, 2];
    expect(HostDefault.value(values).value, same(values));
  });

  test('public variadic constructors retain element descriptors', () {
    const args = HostParameter.varArgs('items', HostTypes.string);
    const keywords = HostParameter.varKeywords('labels', HostTypes.string);
    expect(args.name, 'items');
    expect(args.kind, HostParameterKind.varArgs);
    expect(args.type, same(HostTypes.string));
    expect(args.defaultValue, isNull);
    expect(keywords.name, 'labels');
    expect(keywords.kind, HostParameterKind.varKeywords);
    expect(keywords.type, same(HostTypes.string));
    expect(keywords.defaultValue, isNull);
  });

  test('shape copies collections and rejects consumer mutation', () {
    final parameters = <HostParameter<Object?>>[value];
    final overloads = <HostCallableShape>[
      HostCallableShape(parameters: const [], result: HostTypes.none),
    ];
    final declaration = HostCallableShape(
      parameters: parameters,
      overloads: overloads,
      result: HostTypes.none,
    );
    final overload = overloads.single;
    overloads.clear();
    expect(declaration.overloads, [overload]);
    expect(declaration.overloads.clear, throwsUnsupportedError);
    parameters.clear();
    expect(declaration.parameters, [value]);
    expect(declaration.parameters.clear, throwsUnsupportedError);
    final nested = HostTypes.map(
      HostTypes.string,
      HostTypes.list(HostTypes.nullable(HostTypes.intValue)),
    );
    expect(nested.annotation, 'dict[str, list[int | None]]');
    expect(nested.representation, Map<String, List<int?>>);
    expect(nested.arguments.clear, throwsUnsupportedError);
    expect(
      () => nested.arguments.last.arguments.clear(),
      throwsUnsupportedError,
    );
  });

  test('optional metadata distinguishes absence from present null', () {
    const absent = HostOptional<String?>.absent();
    const present = HostOptional<String?>.present(null);
    expect(absent.isPresent, isFalse);
    expect(() => absent.value, throwsStateError);
    expect(present.isPresent, isTrue);
    expect(present.value, isNull);
    final optional = HostTypes.omittable(HostTypes.nullable(HostTypes.string));
    expect(optional.kind, HostTypeKind.omittable);
    expect(optional.representation, HostOptional<String?>);
    expect(optional.arguments.single, isA<HostType<String?>>());
  });

  test('union metadata retains alternative order and tagged values', () {
    final alternatives = <HostType<Object?>>[
      HostTypes.string,
      HostTypes.intValue,
    ];
    final union = HostTypes.union(alternatives);
    alternatives.clear();
    expect(union.annotation, 'str | int');
    expect(union.arguments, [HostTypes.string, HostTypes.intValue]);
    expect(union.arguments.clear, throwsUnsupportedError);
    expect(union.representation, HostUnion);
    const selected = HostUnion(1, 42);
    expect(selected.alternative, 1);
    expect(selected.value, 42);
  });

  test('nominal metadata exposes codec ID and version without callbacks', () {
    const codec = _StringCodec();
    final nominal = HostTypes.nominal(
      'example.Label',
      payload: HostTypes.string,
      codec: codec,
      codecId: 'label',
      codecVersion: 2,
    );
    expect(nominal.kind, HostTypeKind.nominal);
    expect(nominal.annotation, 'example.Label');
    expect(nominal.qualifiedName, 'example.Label');
    expect(nominal.codecId, 'label');
    expect(nominal.codecVersion, 2);
    expect(nominal.arguments.single, same(HostTypes.string));
    expect(nominal.representation, Uri);
  });
  for (final (id, version) in [('', 0), ('recipe', -1)]) {
    test(
      'recipe rejects identity ($id, $version) without creator execution',
      () {
        var created = 0;
        expect(
          () => HostDefault<int>.recipe(
            id: id,
            version: version,
            create: () => ++created,
          ),
          throwsArgumentError,
        );
        expect(created, 0);
      },
    );
  }
  test('recipe accepts version zero without creator execution', () {
    var created = 0;
    final recipe = HostDefault<int>.recipe(
      id: 'recipe',
      version: 0,
      create: () => ++created,
    );
    expect(recipe.id, 'recipe');
    expect(recipe.version, 0);
    expect(created, 0);
  });

  test('literal rejects empty values', () {
    expect(
      () => HostTypes.literal(HostTypes.intValue, []),
      throwsArgumentError,
    );
  });

  test('literal rejects non-scalar bases', () {
    for (final base in <HostType<Object?>>[
      HostTypes.any,
      HostTypes.list(HostTypes.intValue),
      HostTypes.set(HostTypes.intValue),
      HostTypes.map(HostTypes.string, HostTypes.intValue),
      HostTypes.tuple([HostTypes.intValue]),
      HostTypes.union([HostTypes.intValue]),
      HostTypes.nullable<int>(HostTypes.intValue),
      HostTypes.omittable(HostTypes.intValue),
      HostTypes.callable(
        HostCallableShape(parameters: [], result: HostTypes.none),
      ),
      HostTypes.nominal<Uri, String>(
        'Label',
        payload: HostTypes.string,
        codec: const _StringCodec(),
        codecId: 'label',
        codecVersion: 0,
      ),
      HostTypes.literal<int>(HostTypes.intValue, [1]),
    ]) {
      expect(() => HostTypes.literal<Object?>(base, [1]), throwsArgumentError);
    }
    expect(HostTypes.literal(HostTypes.intValue, [1]).annotation, 'Literal[1]');
  });
}

final class _StringCodec implements HostCodec<Uri, String> {
  const _StringCodec();

  @override
  String encode(Uri value) => throw StateError('Codec encode executed');

  @override
  Uri decode(String payload) => throw StateError('Codec decode executed');
}
