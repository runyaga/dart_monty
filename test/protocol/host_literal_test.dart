@Tags(['cell'])
library;

import 'dart:typed_data';

import 'package:dart_monty/dart_monty.dart';
import 'package:test/test.dart';

void main() {
  test('float literals retain float tags and signed zero', () {
    final values = [0.0, 1.0, -0.0, 1.5];
    final literal = HostTypes.literal(HostTypes.floatValue, values);
    for (var i = 0; i < values.length; i++) {
      expect(literal.literals[i], isA<MontyFloat>());
      final number = (literal.literals[i] as MontyFloat).value;
      expect(number, values[i]);
      expect(number.isNegative, values[i].isNegative);
    }
    expect(literal.annotation, 'Literal[0.0, 1.0, -0.0, 1.5]');
  });

  test('None literal converts the empty record and renders None', () {
    final literal = HostTypes.literal(HostTypes.none, [()]);
    expect(literal.annotation, 'Literal[None]');
    expect(literal.literals, [const MontyNone()]);
    expect(literal.representation, HostTypes.none.representation);
  });

  test('bytes literals use Python quoting and byte escapes', () {
    final values = [
      Uint8List.fromList([65]),
      Uint8List(0),
      Uint8List.fromList([
        0,
        9,
        10,
        13,
        31,
        32,
        34,
        39,
        92,
        126,
        127,
        128,
        255,
      ]),
    ];
    final literal = HostTypes.literal(HostTypes.bytes, values);
    expect(
      literal.annotation,
      r'''Literal[b'A', b'', b'\x00\x09\x0a\x0d\x1f "\'\\~\x7f\x80\xff']''',
    );
    expect(literal.literals, values.map(MontyBytes.new).toList());
  });

  test('other scalar literals retain Python spellings', () {
    expect(
      HostTypes.literal(HostTypes.boolean, [true, false]).annotation,
      'Literal[True, False]',
    );
    expect(
      HostTypes.literal(HostTypes.string, [
        'a"\'\\\n\r\t\b\f\x00',
        'é😀',
      ]).annotation,
      r'''Literal["a\"'\\\n\r\t\b\f\u0000", "é😀"]''',
    );
    expect(
      HostTypes.literal(HostTypes.intValue, [-42, 0, 42]).annotation,
      'Literal[-42, 0, 42]',
    );
    expect(
      HostTypes.literal(HostTypes.bigInt, [
        BigInt.parse('-123456789012345678901234567890'),
      ]).annotation,
      'Literal[-123456789012345678901234567890]',
    );
    expect(
      HostTypes.literal(HostTypes.floatValue, [
        -0.0,
        1.5,
        1e100,
        1e-100,
      ]).annotation,
      'Literal[-0.0, 1.5, 1e+100, 1e-100]',
    );
  });

  test('infinite float literals use Python expressions and retain tags', () {
    final literal = HostTypes.literal(HostTypes.floatValue, [
      double.infinity,
      double.negativeInfinity,
    ]);
    expect(
      literal.annotation,
      'Literal[float("inf"), float("-inf")]',
    );
    expect(literal.literals[0], const MontyFloat(double.infinity));
    expect(literal.literals[1], const MontyFloat(double.negativeInfinity));
  });

  test('NaN literals reject at construction', () {
    expect(
      () => HostTypes.literal(HostTypes.floatValue, [double.nan]),
      throwsA(isA<InvalidHostDeclaration>()),
    );
  });
}
