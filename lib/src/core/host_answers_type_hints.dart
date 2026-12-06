part of 'host_answers.dart';

// Upstream 1.5.0 monty-python/src/external.rs:153-168 resolves each target.
// monty-python/src/external.rs:198-208 returns hints or the lookup error.
Future<pb.ParentRequest> _typeHints(HostAnswers host, pb.OsCall call) async {
  try {
    final target = call.getTypeHints;
    switch (target.whichTarget()) {
      case pb.OsCall_GetTypeHints_Target.function:
        return await _inCallback(
          host,
          () => _functionHints(host, call),
        );
      case pb.OsCall_GetTypeHints_Target.classId:
        final wrapper = host.objects[uuidString(target.classId.data)];
        if (wrapper is! ClassType) return _emptyHints(host, call.callId);

        return _emptyHints(host, call.callId);
      case pb.OsCall_GetTypeHints_Target.notSet:
        // The wire validator rejects a missing target before dispatch.
        return _emptyHints(host, call.callId);
    }
  } on Object catch (caught) {
    return _failed(call.callId, caught);
  }
}

pb.ParentRequest _emptyHints(HostAnswers host, int callId) =>
    resumeValue(callId, MontyDict(const []), objects: host.objects);

Future<void> _discardHintModule(Future<Object?> pending) async {
  try {
    await pending;
  } on Object {
    // The synchronous hints path reports the awaitable as a RuntimeError.
    return;
  }
}

pb.ParentRequest _functionHints(HostAnswers host, pb.OsCall call) {
  final name = call.getTypeHints.function;
  final dot = name.lastIndexOf('.');
  if (dot < 0) {
    final entry = host._externalLookup[name];

    return entry == null
        ? _emptyHints(host, call.callId)
        : _hintValue(host, call.callId, entry);
  }
  final parts = name.substring(0, dot).split('.');
  switch (host._modules._resolve(parts.firstOrNull ?? '')) {
    case _MissingModule():
      return _emptyHints(host, call.callId);
    case _RefusedModule(:final _error):
      return _raises(call.callId, _error);
    case _PendingModule(:final _future):
      // Upstream 1.5.0 monty-python/src/external.rs:260 keeps the root prefix.
      // Upstream 1.5.0 monty-python/src/external.rs:770-775.
      // The synchronous hints path cannot await or install a module factory.
      unawaited(_discardHintModule(_future));

      return _raises(
        call.callId,
        raisedException(
          'RuntimeError',
          "external_modules['${parts.firstOrNull ?? ''}']() returned an "
              'awaitable; async module factories require AsyncMonty',
          const {},
        ),
      );
    case _ResolvedModule(:final _module):
      final module = _moduleBelow(_module, parts.skip(1));
      final leaf = name.substring(dot + 1);
      final publicAttrs = module?.copyPublicAttrs();
      if (publicAttrs == null || !publicAttrs.containsKey(leaf)) {
        return _emptyHints(host, call.callId);
      }

      return _hintValue(host, call.callId, publicAttrs[leaf]);
  }
}

// Upstream 1.5.0 monty-python/src/type_hints.rs:21-48.
pb.ParentRequest _hintValue(
  HostAnswers host,
  int callId,
  Object? entry,
) {
  final declaration = FrozenHostBindings.declarationOf(entry);

  return declaration == null
      ? _rawHintValue(host, callId, entry)
      : _declaredHintValue(host, callId, declaration);
}

pb.ParentRequest _rawHintValue(HostAnswers host, int callId, Object? entry) {
  if (entry is ClassType || entry is ClassInstance) {
    return _raises(
      callId,
      raisedException(
        'NameError',
        "name '${entry is ClassType ? 'Any' : 'KW_ONLY'}' is not defined",
        const {},
      ),
    );
  }
  if (entry is ExternalFunction || entry is BoundMethod || entry is Function) {
    // Divergence: C-18: get_type_hints() returns declared parameter and return hints for a declared host callable. Raw callables return an empty dict because they carry no Python annotations (upstream crates/monty-python/src/external.rs:198 at 1.5.0)
    return _emptyHints(host, callId);
  }

  return _raises(
    callId,
    raisedException(
      'TypeError',
      '${_HostAnswersTypeHints().of(MontyValue.fromDart(entry))} '
          'is not a module, class, method, or function.',
      const {},
    ),
  );
}

pb.ParentRequest _declaredHintValue(
  HostAnswers host,
  int callId,
  HostCallableShape declaration,
) => resumeValue(callId, _declarationHints(declaration), objects: host.objects);

final class _HostAnswersTypeHints {
  final Set<Object> _open = Set.identity();

  final Map<ExternalModule, Map<String, Object?>> _modules = Map.identity();

  // Divergence: Unicode printability follows Dart Unicode tables because they differ from CPython 3.12 (upstream crates/monty-python/src/type_hints.rs:24 at 1.5.0)
  String of(MontyValue arg) => switch (arg) {
    MontyNone() => 'None',
    MontyBool(:final value) => value ? 'True' : 'False',
    MontyInt(:final value) => '$value',
    MontyBigInt(:final value) => _integer(value),
    MontyFloat(:final value) => _hintFloatRepr(value),
    MontyDecimal(:final value) =>
      'Decimal(${pythonRepr(_hintDecimalText(value))})',
    MontyString(:final value) => pythonRepr(value),
    MontyBytes(:final value) => _hintBytesRepr(value),
    _ => _structured(arg),
  };

  String _guard(Object value, String marker, String Function() render) {
    if (!_open.add(value)) return marker;
    try {
      return render();
    } finally {
      _open.remove(value);
    }
  }

  String _raw(Object? value) {
    if (value is MontyValue) return of(value);
    // Divergence: Raw Dart map keys that Python treats as equal, such as 1 and true or unnormalized timedeltas, stay separate entries in type-hint TypeErrors because Dart map equality differs from Python's (upstream crates/monty-python/src/type_hints.rs:24 at 1.5.0)
    if (value is Map<Object?, Object?>) {
      return _guard(value, '{...}', () {
        final fields = value.entries.map(
          (e) => '${_raw(e.key)}: ${_raw(e.value)}',
        );

        return '{${fields.join(', ')}}';
      });
    }
    if (value is List<Object?> && value is! Uint8List) {
      return _guard(value, '[...]', () => '[${value.map(_raw).join(', ')}]');
    }

    return of(MontyValue.fromDart(value));
  }

  String _integer(BigInt value) {
    final text = value.toString();
    if (text.length - (value.isNegative ? 1 : 0) > 4300) {
      throw const ExternalException(
        PythonException.valueError,
        'Exceeds the limit (4300 digits) for integer string conversion; '
        'use sys.set_int_max_str_digits() to increase the limit',
      );
    }

    return text;
  }

  String _structured(MontyValue arg) => switch (arg) {
    MontyClassTypeProxy(:final name, :final attrs) =>
      "MontyClassTypeProxy(name='$name', attributes=${_raw(attrs)})",
    MontyClassProxy(:final classType, :final attrs) =>
      "MontyClassProxy(name='${classType.name}', attributes=${_raw(attrs)})",
    ExternalModule(:final stubs, :final id) =>
      'ExternalModule(${_raw(_modules.putIfAbsent(arg, arg.copyAttrs))}, '
          "stubs=${stubs == null ? 'None' : pythonRepr(stubs)}, "
          "id=UUID('$id'))",
    MontyEllipsis() => 'Ellipsis',
    MontyNotImplemented() => 'NotImplemented',
    MontyComplex(:final real, :final imag) => _hintComplexRepr(real, imag),
    MontyPath(:final value) => 'PurePosixPath(${pythonRepr(value)})',
    _ => _temporal(arg),
  };

  String _temporal(MontyValue arg) => switch (arg) {
    MontyDate(:final year, :final month, :final day) =>
      'datetime.date($year, $month, $day)',
    MontyDateTime() => _hintDateTime(arg),
    MontyTime() => _hintTime(arg),
    MontyTimeDelta() => _hintDelta(arg),
    MontyTimeZone(:final offsetSeconds, :final name) => _hintZone(
      offsetSeconds,
      name,
    ),
    MontyExceptionValue() => _hintExceptionRepr(arg, of),
    _ => _container(arg),
  };

  String _container(MontyValue arg) {
    if (arg is MontyNamedTuple) return _namedTuple(arg);
    if (!_open.add(arg)) return _marker(arg);
    try {
      return _items(arg);
    } finally {
      _open.remove(arg);
    }
  }

  String _marker(MontyValue arg) => switch (arg) {
    MontyDict() => '{...}',
    MontyTuple() => '(...)',
    _ => '[...]',
  };

  String _items(MontyValue arg) => switch (arg) {
    MontyList(:final items) => '[${_join(items)}]',
    MontyTuple(:final items) =>
      '(${_join(items)}${items.length == 1 ? ',' : ''})',
    MontyDict(:final pairs) => _dict(pairs),
    MontyNamedTuple() => _namedTuple(arg),
    _ => _sets(arg),
  };

  List<MontyValue> _unique(List<MontyValue> items) {
    final result = <MontyValue>[];
    for (final item in items) {
      if (!result.any((key) => _hintSameKey(key, item))) result.add(item);
    }

    return result;
  }

  String _dict(List<(MontyValue, MontyValue)> pairs) {
    final unique = <(MontyValue, MontyValue)>[];
    for (final (key, value) in pairs) {
      final index = unique.indexWhere((pair) => _hintSameKey(pair.$1, key));
      if (index < 0) {
        unique.add((key, value));
      } else {
        final existing = unique.elementAtOrNull(index);
        if (existing != null) unique[index] = (existing.$1, value);
      }
    }
    final fields = unique.map((e) => '${of(e.$1)}: ${of(e.$2)}');

    return '{${fields.join(', ')}}';
  }

  String _namedTuple(MontyNamedTuple value) {
    final fields = value.items.indexed.map((entry) {
      final (index, item) = entry;
      final name =
          value.fieldNames.elementAtOrNull(index) ??
          (throw RangeError.index(index, value.fieldNames));

      return '$name=${of(item)}';
    });
    final typeName = value.typeName.split('.').lastOrNull ?? '';

    return '$typeName(${fields.join(', ')})';
  }

  // Divergence: Set and frozenset repr in type-hint TypeErrors keeps Dart element order because CPython hash order varies by process (upstream crates/monty-python/src/type_hints.rs:24 at 1.5.0)
  String _sets(MontyValue arg) => switch (arg) {
    MontySet(:final items) =>
      items.isEmpty ? 'set()' : '{${_join(_unique(items))}}',
    MontyFrozenSet(:final items) =>
      items.isEmpty ? 'frozenset()' : 'frozenset({${_join(_unique(items))}})',
    // Divergence: Nested host functions and class wrappers use Dart repr because Python object repr is unavailable (upstream crates/monty-python/src/type_hints.rs:24 at 1.5.0)
    _ => arg.toString(),
  };

  String _join(List<MontyValue> items) => items.map(of).join(', ');
}

// Upstream 1.5.0 monty-proto/src/python/exceptions.rs:228-301.
String _hintExceptionRepr(
  MontyExceptionValue exception,
  String Function(MontyValue) render,
) {
  var name = exception.excType.split('.').lastOrNull ?? '';
  final message = pythonRepr(exception.message ?? '');
  final attrs = exception.attributes;
  if (name == 'UnicodeDecodeError' || name == 'UnicodeEncodeError') {
    final args = _hintUnicodeArgs(name, attrs, render);
    if (args != null) return '$name($args)';
    name = 'ValueError';
  }
  if ((name == 'JSONDecodeError' || name == 'TOMLDecodeError') &&
      !_hintValidDecodeFields(attrs)) {
    name = 'ValueError';
  }
  if (exception.excType == 're.PatternError') name = 'error';

  return '$name($message)';
}

String? _hintUnicodeArgs(
  String name,
  Map<String, MontyValue> attrs,
  String Function(MontyValue) render,
) {
  final object = attrs['object'];
  final validObject = name == 'UnicodeDecodeError'
      ? object is MontyBytes
      : object is MontyString;
  if (validObject &&
      attrs['encoding'] is MontyString &&
      attrs['reason'] is MontyString &&
      _hintUnicodeIndex(attrs['start']) &&
      _hintUnicodeIndex(attrs['end'])) {
    return [
      'encoding',
      'object',
      'start',
      'end',
      'reason',
    ].map((key) => render(attrs[key] ?? const MontyNone())).join(', ');
  }

  return null;
}

bool _hintValidDecodeFields(Map<String, MontyValue> attrs) =>
    attrs['msg'] is MontyString &&
    (attrs['doc'] is MontyString || attrs['doc'] is MontyNone) &&
    _hintIntegerField(attrs['pos']) &&
    _hintIntegerField(attrs['lineno']) &&
    _hintIntegerField(attrs['colno']);

bool _hintIntegerField(MontyValue? value) =>
    value is MontyInt || value is MontyBigInt;

bool _hintUnicodeIndex(MontyValue? numberValue) {
  final number = switch (numberValue) {
    MontyInt(:final value) => BigInt.from(value),
    MontyBigInt(:final value) => value,
    _ => null,
  };

  return number != null &&
      number >= -(BigInt.one << 63) &&
      number < (BigInt.one << 63);
}

bool _hintSameKey(MontyValue a, MontyValue b) {
  if (identical(a, b)) return true;
  if (_hintIdentityKey(a) || _hintIdentityKey(b)) return false;
  final aa = _hintTupleItems(a);
  final bb = _hintTupleItems(b);
  if (aa != null && bb != null) return _hintSameTuple(aa, bb);

  return a == b;
}

bool _hintIdentityKey(MontyValue value) => switch (value) {
  MontyExceptionValue() || MontyFileHandle() => true,
  MontyFloat() => value.value.isNaN,
  _ => false,
};

List<MontyValue>? _hintTupleItems(MontyValue value) => switch (value) {
  MontyTuple(:final items) || MontyNamedTuple(:final items) => items,
  _ => null,
};

bool _hintSameTuple(List<MontyValue> a, List<MontyValue> b) {
  if (a.length != b.length) return false;
  final left = a.iterator;
  final right = b.iterator;
  while (left.moveNext() && right.moveNext()) {
    if (!_hintSameKey(left.current, right.current)) return false;
  }

  return true;
}

/// A float as Python prints it: the shortest digits, in exponent form below
/// 1e-4 and from 1e16.
String _hintFloatRepr(double value) {
  if (value.isNaN) return 'nan';
  if (value.isInfinite) return value.isNegative ? '-inf' : 'inf';
  final parts = value.abs().toStringAsExponential().split('e');
  final exponent = int.parse(parts.lastOrNull ?? '0');
  if (exponent >= -4 && exponent < 16) return exactDoubleText(value);
  final mantissa = (parts.firstOrNull ?? '').replaceFirst(RegExp(r'\.0$'), '');
  final sign = value.isNegative ? '-' : '';
  final digits = exponent.abs().toString().padLeft(2, '0');

  return '$sign${mantissa}e${exponent < 0 ? '-' : '+'}$digits';
}

/// Bytes as Python prints them: `b'...'`, a double quote only when the
/// content holds a single quote and no double quote.
String _hintBytesRepr(List<int> bytes) {
  final quote = bytes.contains(39) && !bytes.contains(34) ? 34 : 39;
  final text = StringBuffer('b${String.fromCharCode(quote)}');
  for (final byte in bytes) {
    text.write(switch (byte) {
      92 => r'\\',
      9 => r'\t',
      10 => r'\n',
      13 => r'\r',
      _ when byte == quote => '\\${String.fromCharCode(byte)}',
      >= 32 && <= 126 => String.fromCharCode(byte),
      _ => '\\x${byte.toRadixString(16).padLeft(2, '0')}',
    });
  }
  text.write(String.fromCharCode(quote));

  return text.toString();
}

/// A complex number as Python prints it: `2j`, `(1+2j)`, `(1-0.5j)`.
String _hintComplexRepr(double real, double imag) {
  final imaginary = _hintFloatRepr(imag).replaceFirst(RegExp(r'\.0$'), '');
  if (real == 0 && !real.isNegative) return '${imaginary}j';
  final realText = _hintFloatRepr(real).replaceFirst(RegExp(r'\.0$'), '');
  final sign = imaginary.startsWith('-') ? '' : '+';

  return '($realText$sign${imaginary}j)';
}

/// Python's Decimal text retains scale and uses scientific notation below 1e-6.
String _hintDecimalText(String value) {
  var text = decimalLiteral(value);
  final sign = text.startsWith('-') ? '-' : '';
  text = text.replaceFirst(RegExp('^[+-]'), '');
  final special = RegExp(
    r'^(s?nan|inf(?:inity)?)([0-9]*)$',
    caseSensitive: false,
  ).firstMatch(text);
  if (special != null) return '$sign${_hintDecimalSpecialText(special)}';

  return _hintFiniteDecimalText(text, sign);
}

String _hintDecimalSpecialText(RegExpMatch special) {
  final kind = (special[1] ?? '').toLowerCase();
  final name = switch (kind) {
    'inf' || 'infinity' => 'Infinity',
    'snan' => 'sNaN',
    _ => 'NaN',
  };
  final payload = (special[2] ?? '').replaceFirst(RegExp('^0+'), '');

  return '$name$payload';
}

String _hintFiniteDecimalText(String text, String sign) {
  final parts = text.toLowerCase().split('e');
  final mantissa = parts.firstOrNull ?? '';
  final dot = mantissa.indexOf('.');
  final fraction = dot < 0 ? 0 : mantissa.length - dot - 1;
  final exponentText = parts.length == 1 ? '0' : parts.lastOrNull ?? '';
  final exponent =
      _hintReprDecimalExponent(exponentText) - BigInt.from(fraction);
  var digits = mantissa.replaceAll('.', '').replaceFirst(RegExp('^0+'), '');
  if (digits.isEmpty) digits = '0';
  final adjusted = exponent + BigInt.from(digits.length - 1);
  if (exponent > BigInt.zero || adjusted < BigInt.from(-6)) {
    return _hintScientificDecimalText(digits, adjusted, sign);
  }

  return _hintFixedDecimalText(digits, exponent.toInt(), sign);
}

String _hintScientificDecimalText(String digits, BigInt adjusted, String sign) {
  final coefficient = digits.length == 1
      ? digits
      : '${digits[0]}.${digits.substring(1)}';

  return '$sign${coefficient}E${adjusted.isNegative ? '' : '+'}$adjusted';
}

BigInt _hintReprDecimalExponent(String text) {
  final magnitude = text
      .replaceFirst(RegExp('^[+-]'), '')
      .replaceFirst(RegExp('^0+'), '');
  final parsed = BigInt.parse(magnitude.isEmpty ? '0' : magnitude);

  return text.startsWith('-') ? -parsed : parsed;
}

String _hintFixedDecimalText(String digits, int exponent, String sign) {
  final point = digits.length + exponent;
  if (point <= 0) return '${sign}0.${'0' * -point}$digits';
  if (point == digits.length) return '$sign$digits';

  return '$sign${digits.substring(0, point)}.${digits.substring(point)}';
}

String _hintDateTime(MontyDateTime value) {
  final fields = [
    '${value.year}',
    '${value.month}',
    '${value.day}',
    '${value.hour}',
    '${value.minute}',
    if (value.second != 0 || value.microsecond != 0) '${value.second}',
    if (value.microsecond != 0) '${value.microsecond}',
    // CPython's datetime repr puts fold before tzinfo, unlike time's.
    if (value.fold != 0) 'fold=${value.fold}',
    if (value.offsetSeconds case final offset?)
      'tzinfo=${_hintZone(offset, value.timeZoneName)}',
  ];

  return 'datetime.datetime(${fields.join(', ')})';
}

String _hintTime(MontyTime value) {
  final fields = [
    '${value.hour}',
    '${value.minute}',
    if (value.second != 0 || value.microsecond != 0) '${value.second}',
    if (value.microsecond != 0) '${value.microsecond}',
    if (value.offsetSeconds case final offset?)
      'tzinfo=${_hintZone(offset, value.timeZoneName)}',
    if (value.fold != 0) 'fold=${value.fold}',
  ];

  return 'datetime.time(${fields.join(', ')})';
}

String _hintDelta(MontyTimeDelta value) {
  final total =
      (BigInt.from(value.days) * BigInt.from(86400) +
              BigInt.from(value.seconds)) *
          BigInt.from(1000000) +
      BigInt.from(value.microseconds);
  final micros = total % BigInt.from(1000000);
  final secondsTotal = (total - micros) ~/ BigInt.from(1000000);
  final seconds = secondsTotal % BigInt.from(86400);
  final days = (secondsTotal - seconds) ~/ BigInt.from(86400);
  if (days.abs() > BigInt.from(999999999)) {
    throw ExternalException(
      PythonException.overflowError,
      'days=$days; must have magnitude <= 999999999',
    );
  }
  final fields = [
    if (days != BigInt.zero) 'days=$days',
    if (seconds != BigInt.zero) 'seconds=$seconds',
    if (micros != BigInt.zero) 'microseconds=$micros',
  ];

  return 'datetime.timedelta(${fields.isEmpty ? '0' : fields.join(', ')})';
}

String _hintZone(int offset, String? name) {
  if (offset == 0 && name == null) return 'datetime.timezone.utc';
  final seconds = offset % 86400;
  final delta = _hintDelta(
    MontyTimeDelta(
      days: (offset - seconds) ~/ 86400,
      seconds: seconds,
    ),
  );
  final suffix = name == null ? '' : ', ${pythonRepr(name)}';

  return 'datetime.timezone($delta$suffix)';
}
