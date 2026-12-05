# Pass values and objects

Feeds accept named `MontyValue` inputs and return a `MontyValue`. Use
`MontyValue.fromDart` for Dart data, `dartValue` for a Dart representation,
and subtype matching when Python type distinctions matter.

`feedRun` returns the value of the last expression as a `MontyValue`, or
`MontyNone()` when the code ends in a statement such as an import or a class
definition. Globals, including imports and class definitions, remain available
to later feeds in the same session. Named `inputs` bind Python globals. See
[inputs and sub-scripts](../api/sessions.md) for the
persistence rules. `MontyValue` is sealed, so a `switch` over its subtypes can
be exhaustive.

See [getting started](../getting-started/dart.md) for worker setup, pools and
sessions. The snippets use the default pool and session settings. The
interpreter provides the Python builtins and standard-library modules that
they use, so no host function or external module registration is needed. The
example files name the pool callback parameter `monty`, and the snippets here
name it `pool`.

## Convert data and inspect results

Follows [`07_all_values.dart`](https://github.com/runyaga/dart_monty/blob/v0.150.0-rc.1/example/core/07_all_values.dart).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    final total = await session.feedRun(
      'sum(numbers)',
      inputs: {
        'numbers': MontyValue.fromDart([10, 20, 12]),
      },
    );
    if (total case MontyInt(:final value)) {
      print('integer: $value');
    } else {
      throw StateError('expected an integer');
    }
    final dictionary = await session.feedRun('{"name": "Ada", 2: [3, 4]}');
    if (dictionary case MontyDict(:final pairs)) {
      for (final (key, value) in pairs) {
        print('${key.toDart()}: ${value.toDart()}');
      }
    } else {
      throw StateError('expected a dictionary');
    }
  }),
);
```

`fromDart([10, 20, 12])` creates a `MontyList` of `MontyInt` values. The
patterns read `value`, the integer payload of `MontyInt`, and `pairs`, the
ordered key and value wrappers of `MontyDict`. Interpolating `key.toDart()`
prints the Dart value, while interpolating `key` prints the wrapper.

Output:

```text
integer: 42
name: Ada
2: [3, 4]
```

`fromDart` accepts existing `MontyValue` objects, null, booleans, integers,
doubles, `BigInt`, strings, `DateTime`, `Duration`, `Uint8List`, lists, sets,
and maps. It converts list elements, set members, and map keys and values
recursively. Set members must be hashable in Python. Cyclic containers raise
`ArgumentError`. Use an explicit `MontyFloat` when an integral double must
remain a Python float on dart2js.

### Conversion and printing table

`toString()` on a `MontyValue` prints the wrapper form, such as `MontyInt(42)`
or `MontyString(Ada)`, with no quotes around a string payload. `toDart()`
returns the Dart value, such as `42`. The Dart column below describes
`dartValue`, including conversions of stored fields. Tagged maps retain type
metadata. Host wrappers retain their Dart objects.

| Subtype | Python type or value | Dart value |
| --- | --- | --- |
| `ClassInstance` | Host class instance | The wrapped host object. |
| `ClassType` | Host class | The wrapped `HostClass<T>` descriptor. |
| `ExternalModule` | Host module | The `ExternalModule` itself, registered through `externalModules` rather than passed as an ordinary sandbox value. |
| `MontyBigInt` | `int` beyond magnitude `2^53` | `BigInt`. |
| `MontyBool` | `bool` | `bool`. |
| `MontyBytes` | `bytes` | `Uint8List` of bytes. |
| `MontyClassProxy` | Class instance | Tagged `Map<String, Object?>` with class, instance ID and attributes. |
| `MontyClassTypeProxy` | Class | Tagged `Map<String, Object?>` with class name, ID, flags and attributes. |
| `MontyComplex` | `complex` | Tagged `Map<String, Object?>` with real and imaginary components. |
| `MontyDate` | `datetime.date` | Local `DateTime` from year, month and day. |
| `MontyDateTime` | `datetime.datetime` | UTC `DateTime` at the instant for an aware value, or local `DateTime` from the fields for a naive value. |
| `MontyDecimal` | `decimal.Decimal` | The `MontyDecimal` itself. `value` retains the exact decimal text, including scale, sign and NaN payload. |
| `MontyDict` | `dict` | `Map<String, Object?>` for all-string keys, or `List<List<Object?>>` of two-element key-value lists otherwise. |
| `MontyEllipsis` | `Ellipsis` (`...`) | The `MontyEllipsis` itself. |
| `MontyExceptionValue` | Exception object | Tagged `Map<String, Object?>` with exception type and message. |
| `MontyFileHandle` | File object from `open()` | Tagged `Map<String, Object?>` with path, mode and position. |
| `MontyFloat` | `float` | `double`, including NaN and infinities. |
| `MontyFrozenSet` | `frozenset` | `List<Object?>` of converted elements. |
| `ExternalFunction` | Host callable | `FutureOr<MontyValue> Function(List<MontyValue>, Map<String, MontyValue>)`. The constructor accepts a callback returning `FutureOr<Object?>` and converts its result to `MontyValue`. |
| `MontyInt` | `int` | `int`. |
| `MontyList` | `list` | `List<Object?>` of converted items. |
| `MontyNamedTuple` | `collections.namedtuple` instance | Tagged `Map<String, Object?>` with type name, field names and encoded values. |
| `MontyNone` | `None` | `null`. |
| `MontyNotImplemented` | `NotImplemented` | The `MontyNotImplemented` itself. |
| `MontyPath` | `pathlib.Path` | Normalized path `String`. |
| `MontySet` | `set` | `List<Object?>` of converted elements. |
| `MontyStdTypeProxy` | Builtin function or type, selected by `BuiltinKind` | The builtin name as a `String`. |
| `MontyString` | `str` | `String`. |
| `MontyTime` | `datetime.time` | The `MontyTime` itself, with time components, optional offset and timezone name, and fold flag. |
| `MontyTimeDelta` | `datetime.timedelta` | Exact `Duration`, or `DurationConversionException` if the platform cannot represent the microsecond count exactly. |
| `MontyTimeZone` | `datetime.timezone` | Tagged `Map<String, Object?>` with offset seconds and optional name. |
| `MontyTuple` | `tuple` | `List<Object?>` of converted items. |

Read a payload through `value` for `MontyBool`, `MontyInt`, `MontyBigInt`,
`MontyFloat`, `MontyString`, `MontyDecimal`, `MontyBytes` and `MontyPath`,
through `real` and `imag` for `MontyComplex`, through `items` for lists,
tuples, sets and frozen sets, and
through `pairs` for `MontyDict`, which keeps insertion order and non-string
keys. `MontyNamedTuple` exposes `typeName`, `fieldNames` and `items`.
`MontyExceptionValue` exposes `excType` and `message` and describes a value,
not a raised failure.

`dartValue` unwraps nested collections. A dictionary with string keys projects
to a Dart map. A dictionary with other keys projects to a list of two-element
lists, such as `[[a, 1], [2, 3]]`. Structured values such as exception values
project to tagged maps that contain a type tag key, and others such as
`MontyDecimal` retain their wrapper. Use these projections for inspection and
pass the original `MontyValue` back to Python, because `fromDart` rejects the
tagged maps. `fromDart` converts a Dart `BigInt`, `Duration` and set
directly to `MontyBigInt`, `MontyTimeDelta` and `MontySet`.

`MontyDecimal('1.25')` validates decimal text without rounding or rewriting
it. Its `value` preserves scale, sign and NaN payload.

See [host objects](host-objects.md) for Python instance proxies and Dart
object bindings.
