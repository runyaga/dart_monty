part of 'monty_value.dart';

/// A Python `decimal.Decimal` with its exact wire text.
///
/// Equality follows Python except that each NaN equals itself by identity.
/// Other signaling-NaN comparisons return false instead of raising
/// InvalidOperation.
@immutable
final class MontyDecimal extends MontyValue {
  /// Validates [value] as a decimal literal without rounding or rewriting it.
  ///
  /// Throws [FormatException] for invalid syntax or an out-of-range exponent.
  /// The wire writer rejects coefficients and NaN payloads with more than
  /// 4,300 significant digits with [ArgumentError].
  MontyDecimal(this.value) : _number = _DecimalNumber.parse(value);

  /// The exact text, including scale, sign and NaN payload.
  final String value;
  final _DecimalNumber _number;

  @override
  MontyDecimal toDart() => dartValue;

  @override
  MontyDecimal get dartValue => this;

  @override
  Object _toJson() => {'__type': 'decimal', 'value': value};

  // Divergence: NaN identity is equal and sNaN comparisons return false to preserve Dart equality (upstream crates/monty/src/types/decimal/py.rs:553 at 1.5.0)
  @override
  bool operator ==(Object other) => identical(this, other) || _equals(other);

  bool _equals(Object other) {
    if (other is MontyDecimal) {
      return !_number.isNaN &&
          !other._number.isNaN &&
          _number.key == other._number.key;
    }
    final numeric = _numberOf(other);
    return numeric != null &&
        !_number.isNaN &&
        !numeric.isNaN &&
        _number.key == numeric.key;
  }

  @override
  int get hashCode => _number.numericHash;

  @override
  String toString() => 'MontyDecimal($value)';
}

_DecimalNumber? _numberOf(Object operand) => switch (operand) {
  MontyBool(:final value) => _DecimalNumber.integer(
    value ? BigInt.one : BigInt.zero,
  ),
  MontyInt(:final value) => _DecimalNumber.integer(BigInt.from(value)),
  MontyBigInt(:final value) => _DecimalNumber.integer(value),
  MontyFloat(:final value) => _DecimalNumber.floating(value),
  MontyComplex(:final real, imag: 0) => _DecimalNumber.floating(real),
  _ => null,
};

/// A compact exact numeric signature with an unexpanded decimal exponent.
final class _DecimalNumber {
  const _DecimalNumber(this.digits, this.exponent);

  factory _DecimalNumber.finite(String input, BigInt inputExponent) {
    var coefficient = input;
    var negative = false;
    if (coefficient.startsWith('-')) {
      negative = true;
      coefficient = coefficient.substring(1);
    }
    coefficient = coefficient.replaceFirst(RegExp('^0+'), '');
    if (coefficient.isEmpty) return _DecimalNumber('0', BigInt.zero);
    final end = coefficient.replaceFirst(RegExp(r'0+$'), '');
    return _DecimalNumber(
      '${negative ? '-' : ''}$end',
      inputExponent + BigInt.from(coefficient.length - end.length),
    );
  }

  factory _DecimalNumber.integer(BigInt value) =>
      _DecimalNumber.finite('$value', BigInt.zero);

  factory _DecimalNumber.floating(double value) {
    if (!value.isFinite) return _DecimalNumber('$value', BigInt.zero);
    if (value == 0) return _DecimalNumber('0', BigInt.zero);
    final bytes = ByteData(8)..setFloat64(0, value.abs());
    final high = bytes.getUint32(0);
    final low = bytes.getUint32(4);
    final binaryExponent = (high >> 20) & 0x7ff;
    var coefficient = (BigInt.from(high & 0xfffff) << 32) + BigInt.from(low);
    if (binaryExponent != 0) coefficient += BigInt.one << 52;
    final shift = binaryExponent == 0 ? -1074 : binaryExponent - 1075;
    if (shift >= 0) {
      coefficient <<= shift;
    } else {
      coefficient *= BigInt.from(5).pow(-shift);
    }
    if (value.isNegative) coefficient = -coefficient;
    return _DecimalNumber.finite(
      '$coefficient',
      BigInt.from(shift < 0 ? shift : 0),
    );
  }

  factory _DecimalNumber.parse(String text) {
    // Upstream crates/monty/src/types/decimal/parse.rs:24 at 1.5.0.
    final normalized = decimalLiteral(text);
    final match = _decimalPattern.firstMatch(normalized);
    if (match == null || match.end != normalized.length) {
      throw const FormatException('decimal.ConversionSyntax');
    }
    final negative = match[1] == '-';
    final special = match[2];
    if (special != null) return _specialDecimalNumber(special, negative);
    final mantissa = match[3] ?? '';
    final dot = mantissa.indexOf('.');
    final fraction = dot < 0 ? 0 : mantissa.length - dot - 1;
    final scale =
        _parseDecimalExponent(match[4] ?? '0') - BigInt.from(fraction);
    final coefficient = mantissa
        .replaceAll('.', '')
        .replaceFirst(RegExp('^0+'), '');
    _checkDecimalExponent(scale, coefficient.length);

    return _DecimalNumber.finite('${negative ? '-' : ''}$coefficient', scale);
  }

  final String digits;
  final BigInt exponent;
  bool get isNaN => digits == 'NaN';
  String get key => '${digits}e$exponent';

  int get numericHash {
    if (isNaN) return 0x7ff80000;
    if (digits == 'Infinity') return double.infinity.hashCode;
    if (digits == '-Infinity') return double.negativeInfinity.hashCode;
    final approximate = double.tryParse(key);
    if (approximate != null &&
        approximate.isFinite &&
        approximate.abs() <= _maxSafeInt &&
        approximate == approximate.truncateToDouble() &&
        _DecimalNumber.integer(BigInt.from(approximate)).key == key) {
      return approximate.toInt().hashCode;
    }
    return key.hashCode;
  }
}

_DecimalNumber _specialDecimalNumber(String special, bool negative) {
  final lower = special.toLowerCase();
  if (lower.startsWith('nan') || lower.startsWith('snan')) {
    return _DecimalNumber('NaN', BigInt.zero);
  }

  return _DecimalNumber(negative ? '-Infinity' : 'Infinity', BigInt.zero);
}

BigInt _parseDecimalExponent(String text) {
  final magnitude = text
      .replaceFirst(RegExp('^[+-]'), '')
      .replaceFirst(RegExp('^0+'), '');
  // Upstream saturates exponents beyond 30 digits before checking bounds.
  final parsed = magnitude.length > 30
      ? BigInt.one << 124
      : BigInt.parse(magnitude.isEmpty ? '0' : magnitude);

  return text.startsWith('-') ? -parsed : parsed;
}

void _checkDecimalExponent(BigInt exponent, int digitCount) {
  final count = digitCount == 0 ? 1 : digitCount;
  final maxExponent = BigInt.parse('999999999999999999');
  if (exponent < -maxExponent * BigInt.two + BigInt.one ||
      exponent + BigInt.from(count - 1) > maxExponent) {
    throw const FormatException('decimal.InvalidOperation');
  }
}

final _decimalPattern = RegExp(
  r'^([+-]?)(?:(inf(?:inity)?|s?nan[0-9]*)|((?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+))(?:e([+-]?[0-9]+))?)$',
  caseSensitive: false,
);
