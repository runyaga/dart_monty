// Examples print what they show. The number in the name is the reading order.
// ignore_for_file: avoid_print, file_names
//
// 06: Async host calls and name lookups
//
// Two more kinds of suspension a feedStart loop meets:
//
//  - FutureSnapshot. Answering a host call with ExternalFuture gives the
//    sandbox a pending future instead of a value, so its other tasks run on
//    (asyncio.gather over several calls). When every task waits on pending
//    futures the feed suspends with their call ids. `resume()` settles some
//    or all of them, by call id. Ids omitted from an answer remain pending and
//    appear in the next FutureSnapshot.
//
//  - NameLookupSnapshot. A bare reference to an undefined global name suspends
//    the feed. A direct call to an undefined name produces FunctionSnapshot.
//    `resume(value:)` binds the name, and resume() leaves it undefined, so
//    the sandbox raises NameError.
//
// A MontyValue prints as its wrapper, such as MontyInt(10) or
// MontyFloat(0.25), with no quotes around a string payload. dartValue
// unwraps it, and lists and tuples become Dart lists. Wrappers compare equal
// when their payloads are equal. ExternalException takes a PythonException
// and a message. str() of the Python exception is the message.
//
// Covers: ExternalFuture, FutureSnapshot.pendingCallIds, FutureSnapshot.resume
//         with ExternalReturnValue and ExternalException,
//         FunctionSnapshot.callId, NameLookupSnapshot.
//
// Docs: https://runyaga.github.io/dart_monty/concepts/async-host-calls.html#settle-pending-calls-manually
// Run: dart run example/core/06_futures_and_lookups.dart

import 'package:dart_monty/dart_monty.dart';

Future<void> main() async {
  await Monty.withPool(
    (monty) => monty.withSession((session) async {
      // Both helpers share one session. Python globals and imports
      // persist between feeds.
      await _futures(session);
      await _lookups(session);
    }),
  );
}

// ── Pending futures ──────────────────────────────────────────────────────────
Future<void> _futures(MontySession session) async {
  print('\n── futures ──');

  // fetch has no definition: each call suspends for the host to answer.
  // feedStart accepts top-level await. At completion, output holds the
  // final expression's value.
  // asyncio is a Python module. ValueError and NameError are Python builtins.
  var snapshot = await session.feedStart('''
import asyncio


async def safe(n):
    try:
        return await fetch(n)
    except ValueError as e:
        return f"error: {e}"

await asyncio.gather(safe(1), safe(2), safe(3))
''');
  // pendingCallIds has arbitrary order, so arguments are recovered by call id.
  // The call ids, the call order and the waiting-on line may vary between
  // runs. gather returns results in input order.
  // Each fetch(n) snapshot carries one MontyInt argument. Prints:
  //   fetch(1) -> pending #0
  //   fetch(2) -> pending #1
  //   fetch(3) -> pending #2
  // The call each pending future belongs to, by call id.
  final arguments = <int, int>{};
  var rounds = 0;
  while (snapshot is! MontyComplete) {
    switch (snapshot) {
      case FunctionSnapshot(:final callId, :final args):
        final n = switch (args) {
          [MontyInt(:final value)] => value,
          _ => throw StateError('fetch takes one integer, got $args'),
        };
        arguments[callId] = n;
        print('fetch($n) -> pending #$callId');
        snapshot = await snapshot.resume(const ExternalFuture());
      case FutureSnapshot(:final pendingCallIds):
        rounds++;
        // Prints a bracketed collection, for example: waiting on [1, 2, 0].
        print('waiting on $pendingCallIds');
        // Settle every pending call: the odd ones with a value, the even one
        // with an exception, which `safe` catches.
        snapshot = await snapshot.resume({
          for (final id in pendingCallIds)
            id: switch (arguments[id]) {
              final n? =>
                n.isOdd
                    ? ExternalReturnValue(MontyInt(n * 10))
                    : const ExternalException(
                        PythonException.valueError,
                        'even',
                      ),
              null => throw StateError('unknown call id: $id'),
            },
        });
      case NameLookupSnapshot(:final variableName):
        throw StateError('unexpected lookup of $variableName');
      case MontyComplete():
        break;
    }
  }
  final output = snapshot.output;
  // dartValue converts the MontyList to a Dart list, which prints strings
  // unquoted.
  print('results: ${output.dartValue}');
  if (rounds != 1) {
    throw StateError('unexpected result: one futures round');
  }
  final (first, second, third) = switch (output) {
    MontyList(items: [final a, final b, final c]) => (a, b, c),
    _ => throw StateError('expected a 3-element list, got $output'),
  };
  if (first != const MontyInt(10)) {
    throw StateError('unexpected result: fetch(1)');
  }
  if (second != const MontyString('error: even')) {
    throw StateError('unexpected result: fetch(2) raised');
  }
  if (third != const MontyInt(30)) {
    throw StateError('unexpected result: fetch(3)');
  }
}

// ── Name lookups ─────────────────────────────────────────────────────────────
Future<void> _lookups(MontySession session) async {
  print('\n── name lookups ──');

  // Neither BONUS nor RATE is defined in this session. The config map is
  // consulted only when a lookup suspends. MontyFloat(0.25) supplies a
  // Python float for RATE.
  const config = {'RATE': MontyFloat(0.25)};

  var snapshot = await session.feedStart('''
try:
    extra = BONUS
except NameError:
    extra = 0
price = 120 * (1 - RATE) + extra
price
''');
  while (snapshot is! MontyComplete) {
    switch (snapshot) {
      case NameLookupSnapshot(:final variableName):
        final value = config[variableName];
        print('lookup $variableName -> ${value ?? 'undefined'}');
        snapshot = value == null
            ? await snapshot.resume()
            : await snapshot.resume(value: value);
      case FunctionSnapshot() || FutureSnapshot():
        throw StateError('unexpected suspension: $snapshot');
      case MontyComplete():
        break;
    }
  }
  final price = snapshot.output;
  // Direct prints show MontyFloat(0.25) for the lookup value and
  // MontyFloat(90.0) for the price.
  print('price: $price');
  if (price != const MontyFloat(90)) {
    throw StateError('unexpected result: price');
  }
}
