// This example prints check results. The number in the name is the reading
// order.
// ignore_for_file: avoid_print, file_names
//
// 15: a host module Python can import
//
// The host builds an ExternalModule of values, host functions and one nested
// module, then passes it to the session through `externalModules`.
// Python imports it by name, reads its public attributes, and calls the host
// functions in it. The boundary holds in both directions: the sandbox sees
// the public attributes only, the module is not callable, it cannot be
// assigned to, and a private name reaches no host code at all. A host
// function raises a Python exception the script catches by its own name.
//
// ExternalException(PythonException.valueError, message) becomes a Python
// ValueError.
// Uncaught Python errors reach Dart as MontyRuntimeError, and
// exception.excType names the Python exception type. See
// https://runyaga.github.io/dart_monty/api/errors.html
//
// feedRun returns the value of the last expression as a MontyValue, or
// MontyNone() when the code ends in a statement. Here the first feed returns a
// MontyList, the second an ExternalModule and the last a MontyString.
// Setup: see https://runyaga.github.io/dart_monty/getting-started/dart.html
//
// Covers: ExternalModule, externalModules on withSession, submodules, the
//         module boundary.
//
// Docs: https://runyaga.github.io/dart_monty/api/host-modules.html#import-a-module
// Run: dart run example/core/15_host_module.dart

import 'dart:io';

import 'package:dart_monty/dart_monty.dart';

/// The id the module carries: a uuid, as every module's is.
const _toolsId = '0f6f1f5c-2f0a-4a3e-9c1b-8d2e5a7b4c11';

/// A ExternalFunction in inputs encodes its name without registering its
/// Dart callback. Calling probe() dispatches this dotted name through the
/// session module map. Resolution stops at the missing deep submodule and
/// raises NameError without invoking either callback.
const _forgedName = 'tools.sub.deep.deep.deep.deep.deep.deep.deep.deep._hidden';

/// One feed: the name of the check it serves, the code it runs, and the
/// inputs it binds before the code runs.
typedef _Feed = ({String name, String code, Map<String, MontyValue> inputs});

Future<void> main() async {
  final failures = <String>[];
  var hiddenCalls = 0;
  int countHiddenCall() => ++hiddenCalls;

  final tools = _toolsModule(countHiddenCall);

  await Monty.withPool(
    (monty) => monty.withSession((session) async {
      final outcomes = await _runFeeds(session, countHiddenCall);

      _checkCalls(failures, outcomes);
      _checkModule(failures, outcomes, tools);
      _checkBoundary(failures, outcomes);
      _checkNames(failures, outcomes);
      _checkException(failures, outcomes);
      _checkHidden(failures, hiddenCalls);
    }, externalModules: {'tools': .module(tools)}),
  );

  if (failures.isNotEmpty) {
    exitCode = 1;

    return;
  }

  print('DEMO OK host_module');
}

/// The module the sandbox imports: a value, two host functions, a nested
/// module, and one private host function the sandbox never sees.
ExternalModule _toolsModule(int Function() countHiddenCall) => ExternalModule({
  'VERSION': 3,
  'add': ExternalFunction(
    'add',
    (arguments, _) => switch (arguments) {
      [MontyInt(value: final left), MontyInt(value: final right)] => MontyInt(
        left + right,
      ),
      _ => throw const ExternalException(
        PythonException.typeError,
        'add() takes two integers',
      ),
    },
  ),
  'explode': ExternalFunction(
    'explode',
    (arguments, _) => switch (arguments) {
      [MontyString(:final value)] => throw ExternalException(
        PythonException.valueError,
        value,
      ),
      _ => throw const ExternalException(
        PythonException.typeError,
        'explode() takes a string',
      ),
    },
  ),
  'sub': ExternalModule({
    'TAG': 'nested',
    'double': ExternalFunction(
      'double',
      (arguments, _) => switch (arguments) {
        [MontyInt(:final value)] => MontyInt(value * 2),
        _ => throw const ExternalException(
          PythonException.typeError,
          'double() takes an integer',
        ),
      },
    ),
  }),
  '_hidden': ExternalFunction(
    '_hidden',
    (_, _) => MontyInt(countHiddenCall()),
  ),
}, id: _toolsId);

/// The feeds, in the order the session runs them.
List<_Feed> _feeds(int Function() countHiddenCall) => [
  _feed(
    'import-and-dotted-calls',
    '''
import tools
import tools.sub as s
from tools import add, VERSION
from tools.sub import double
[VERSION, add(2, 3), tools.sub.double(21), double(50), s.TAG, tools.VERSION]
''',
  ),
  _feed(
    'module-id-round-trip',
    '''
import tools
tools
''',
  ),
  _feed(
    'module-assignment-refused',
    '''
import tools
tools.VERSION = 4
''',
  ),
  _feed(
    'module-not-callable',
    '''
import tools
tools()
''',
  ),
  _feed(
    'missing-attribute',
    '''
import tools
tools.nope()
''',
  ),
  _feed(
    'private-attribute-refused',
    '''
import tools
tools._hidden()
''',
  ),
  _feed('unknown-module', 'import nope'),
  _feed('unknown-submodule', 'import tools.nope'),
  _feed(
    'forged-name-reaches-nothing',
    'probe()',
    inputs: {
      'probe': ExternalFunction(
        _forgedName,
        (_, _) => MontyInt(countHiddenCall()),
      ),
    },
  ),
  _feed(
    'host-exception-by-name',
    '''
import tools
try:
    tools.explode('bad input')
    out = 'no error'
except ValueError as e:
    out = f'caught ValueError: {e}'
out
''',
  ),
];

_Feed _feed(
  String name,
  String code, {
  Map<String, MontyValue> inputs = const {},
}) => (name: name, code: code, inputs: inputs);

/// Runs the feeds, in order, and keeps what each of them answered.
///
/// These feeds reuse one session. _runFeed catches each failed feed so later
/// feeds still run, and each module-using feed imports tools again.
Future<Map<String, _FeedOutcome>> _runFeeds(
  MontySession session,
  int Function() countHiddenCall,
) async {
  final outcomes = <String, _FeedOutcome>{};
  for (final feed in _feeds(countHiddenCall)) {
    outcomes[feed.name] = await _runFeed(session, feed);
  }

  return outcomes;
}

/// The outcome of one feed: the value it returned, or the error it raised.
sealed class _FeedOutcome {}

final class _FeedValue extends _FeedOutcome {
  _FeedValue(this.value);

  final MontyValue value;

  @override
  String toString() => value.toString();
}

final class _FeedError extends _FeedOutcome {
  _FeedError(this.error);

  final MontyRuntimeError error;

  @override
  String toString() => error.toString();
}

Future<_FeedOutcome> _runFeed(MontySession session, _Feed feed) async {
  try {
    return _FeedValue(await session.feedRun(feed.code, inputs: feed.inputs));
  } on MontyRuntimeError catch (error) {
    return _FeedError(error);
  }
}

/// The check: the imports, the dotted calls and the values they give.
void _checkCalls(List<String> failures, Map<String, _FeedOutcome> outcomes) {
  final outcome = outcomes['import-and-dotted-calls'];
  if (outcome is! _FeedValue) {
    _fail(failures, 'import-and-dotted-calls', 'the feed raised $outcome');

    return;
  }
  // Compare the returned list and its wrapped values by value.
  final expected = MontyList(const [
    MontyInt(3),
    MontyInt(5),
    MontyInt(42),
    MontyInt(100),
    MontyString('nested'),
    MontyInt(3),
  ]);
  if (outcome.value != expected) {
    _fail(
      failures,
      'import-and-dotted-calls',
      'got $outcome, wanted $expected',
    );

    return;
  }

  _pass('import-and-dotted-calls');
}

/// The checks: the module the import binds, its id, and its attributes.
void _checkModule(
  List<String> failures,
  Map<String, _FeedOutcome> outcomes,
  ExternalModule tools,
) {
  final outcome = outcomes['module-id-round-trip'];
  if (outcome is! _FeedValue) {
    _fail(failures, 'module-id-round-trip', 'the feed returned $outcome');

    return;
  }
  final module = outcome.value;
  if (module is! ExternalModule) {
    _fail(failures, 'module-id-round-trip', 'the feed returned $outcome');

    return;
  }
  if (module.id != _toolsId) {
    _fail(failures, 'module-id-round-trip', 'the id was ${module.id}');

    return;
  }

  _pass('module-id-round-trip');

  // This check also checks the public attribute order of this module.
  const expected = ['VERSION', 'add', 'explode', 'sub'];
  final keys = module.copyPublicAttrs().keys.toList();
  if (!_sameNames(keys, expected)) {
    _fail(failures, 'public-attrs-exclude-private', 'the keys were $keys');

    return;
  }

  final own = tools.copyPublicAttrs().keys.toList();
  if (!_sameNames(own, expected)) {
    _fail(failures, 'public-attrs-exclude-private', 'the keys were $own');

    return;
  }

  _pass('public-attrs-exclude-private');
}

/// The checks: what the sandbox may not do with the module.
void _checkBoundary(List<String> failures, Map<String, _FeedOutcome> outcomes) {
  _checkError(
    failures,
    'module-assignment-refused',
    outcomes['module-assignment-refused'],
    'AttributeError',
    "'module' object has no attribute 'VERSION' and no __dict__ for setting "
        'new attributes',
  );
  _checkError(
    failures,
    'module-not-callable',
    outcomes['module-not-callable'],
    'TypeError',
    "'module' object is not callable",
  );
  _checkError(
    failures,
    'missing-attribute',
    outcomes['missing-attribute'],
    'AttributeError',
    "module 'tools' has no attribute 'nope'",
  );
  _checkError(
    failures,
    'private-attribute-refused',
    outcomes['private-attribute-refused'],
    'AttributeError',
    "module 'tools' has no attribute '_hidden'",
  );
}

/// The checks: the modules that are not there, and the name that is forged.
void _checkNames(List<String> failures, Map<String, _FeedOutcome> outcomes) {
  _checkError(
    failures,
    'unknown-module',
    outcomes['unknown-module'],
    'ModuleNotFoundError',
    "No module named 'nope'",
  );
  _checkError(
    failures,
    'unknown-submodule',
    outcomes['unknown-submodule'],
    'ModuleNotFoundError',
    "No module named 'tools.nope'",
  );
  _checkError(
    failures,
    'forged-name-reaches-nothing',
    outcomes['forged-name-reaches-nothing'],
    'NameError',
    "name '$_forgedName' is not defined",
  );
}

/// The check: the host function's exception, caught by its name in Python.
void _checkException(
  List<String> failures,
  Map<String, _FeedOutcome> outcomes,
) {
  final outcome = outcomes['host-exception-by-name'];
  if (outcome is! _FeedValue) {
    _fail(failures, 'host-exception-by-name', 'the feed raised $outcome');

    return;
  }
  if (outcome.value != const MontyString('caught ValueError: bad input')) {
    _fail(failures, 'host-exception-by-name', 'the feed returned $outcome');

    return;
  }

  _pass('host-exception-by-name');
}

/// The check: no private name reached the host function behind it.
void _checkHidden(List<String> failures, int hiddenCalls) {
  if (hiddenCalls != 0) {
    _fail(failures, 'hidden-never-called', 'the counter was $hiddenCalls');

    return;
  }

  _pass('hidden-never-called');
}

/// Checks the Python exception type and the current full formatted error text.
void _checkError(
  List<String> failures,
  String name,
  _FeedOutcome? outcome,
  String excType,
  String message,
) {
  if (outcome is! _FeedError) {
    _fail(failures, name, 'expected $excType, got $outcome');

    return;
  }
  final raised = outcome.error.exception.excType;
  if (raised != excType) {
    _fail(failures, name, 'expected $excType, got $raised');

    return;
  }
  final text = outcome.error.toString();
  if (text != '$excType: $message') {
    _fail(failures, name, 'the message was "$text"');

    return;
  }

  _pass(name);
}

/// Whether two lists of names hold the same names, in the same order.
bool _sameNames(List<String> names, List<String> expected) {
  if (names.length != expected.length) return false;

  for (var i = 0; i < names.length; i++) {
    if (names[i] != expected[i]) return false;
  }

  return true;
}

void _pass(String name) => print('PASS $name');

/// Records a failed check: the detail goes to stderr, never to stdout.
void _fail(List<String> failures, String name, String detail) {
  failures.add('$name: $detail');
  stderr.writeln('FAIL $name: $detail');
}
