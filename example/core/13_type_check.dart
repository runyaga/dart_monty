// Docs: https://runyaga.github.io/dart_monty/concepts/type-checking.html#type-check-feeds
// Examples print what they show. The number in the name is the reading order.
// ignore_for_file: avoid_print, file_names
//
// 13: Type checking
//
// A session checked out with typeCheck: true type-checks each snippet
// before running it. A snippet the check rejects throws MontyTypingError
// and does not run. The session survives. The check sees what earlier
// snippets defined, and typeCheckStubs declares names the host provides
// (inputs, external functions) so the checker knows their types.
//
// Covers: withSession(typeCheck:, typeCheckStubs:, typeCheckFormat:),
//         feedRun(skipTypeCheck:).

import 'package:dart_monty/dart_monty.dart';

Future<void> main() async {
  await Monty.withPool((monty) async {
    await monty.withSession(
      _checked,
      typeCheck: true,
    );
    await monty.withSession(
      _stubs,
      typeCheck: true,
      typeCheckStubs: 'def fetch_price(sku: str) -> float: ...',
      typeCheckFormat: DiagnosticFormat.concise,
    );
  });
}

Future<void> _checked(MontySession session) async {
  // ── Clean code runs ─────────────────────────────────────────────────────
  print('\n── clean code ──');
  // feedRun returns the value of the last expression as a MontyValue, or
  // MontyNone() when the code ends in a statement. Here the last expression is
  // y, so printing the wrapper gives MontyInt(2) and ok.dartValue is the Dart
  // int 2.
  final ok = await session.feedRun(
    '''
x: int = 1
y: int = x + 1
y
''',
  );
  print('y = $ok');
  if (ok != const MontyInt(2)) {
    throw StateError('unexpected result: clean code');
  }

  // ── A mismatch is rejected before anything runs ───────────────────────────
  print('\n── annotated mistake ──');
  // Diagnostics default to the full format without color, and main.py is the
  // default script name. The second session selects the concise format.
  final error = await _typingError(
    session,
    '''
x = 99
z: str = x
''',
  );
  print(error);
  // The rejected snippet did not run: x is still 1.
  // This checked feed uses x from the first feed.
  if (await session.feedRun('x') != const MontyInt(1)) {
    throw StateError('unexpected result: did not run');
  }

  // ── Inference without annotations ─────────────────────────────────────────
  print('\n── inference ──');
  print(
    await _typingError(
      session,
      '''
w = "anything"
v = w + 1
''',
    ),
  );

  // ── skipTypeCheck runs one snippet unchecked ──────────────────────────────
  print('\n── skipTypeCheck ──');
  // The assignment to w executes before the addition raises TypeError, so
  // bypassing the checker does not make a snippet atomic.
  try {
    await session.feedRun(
      '''
w = "anything"
v = w + 1
''',
      skipTypeCheck: true,
    );
    throw StateError('the unchecked snippet did not raise');
  } on MontyRuntimeError catch (e) {
    print('ran, and raised at run time: $e');
    if (e.exception.excType != 'TypeError') {
      throw StateError('unexpected result: runtime TypeError');
    }
  }
}

Future<void> _stubs(MontySession session) async {
  // ── typeCheckStubs declares host-provided names ───────────────────────────
  print('\n── typeCheckStubs ──');
  // A host function receives the positional arguments as a list and the keyword
  // arguments as a map. This one ignores both and returns MontyFloat(9.5). The
  // stub below gives the checker the signature. This map is the runtime
  // implementation, supplied to each feed that calls the function.
  final externals = {
    'fetch_price': ExternalFunction(
      'fetch_price',
      (_, _) => const MontyFloat(9.5),
    ),
  };
  final total = await session.feedRun(
    '''
total: float = fetch_price("A1") * 2
total
''',
    externalLookup: externals,
  );
  // Prints total = MontyFloat(19.0). total.dartValue is the Dart double 19.0.
  print('total = $total');
  if (total != const MontyFloat(19)) {
    throw StateError('unexpected result: stubbed call');
  }

  // The stub's types catch a wrong argument, here in the concise format.
  // No externalLookup is needed: checking rejects this before runtime dispatch.
  final error = await _typingError(session, 'fetch_price(42)');
  print(error);
}

Future<MontyTypingError> _typingError(MontySession session, String code) async {
  try {
    await session.feedRun(code);
  } on MontyTypingError catch (e) {
    return e;
  }
  throw StateError('the type check accepted: $code');
}
