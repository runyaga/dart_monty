/// AI Agent Suspend/Resume + HostClass Policies + .pyi ExternalModule demo.
///
/// Browser caller, Python presets and policy-toggle payloads: `web/agent.html`.
/// Build with `bash example/web/run.sh` from the package root. Every action
/// returns a JSON string through a Promise, so the caller uses
/// `JSON.parse(await ...)`.
///
/// `feedRun` returns the value of the last expression as a `MontyValue`, or
/// `MontyNone()` when the code ends in a statement. `feedStart` returns a
/// `MontySnapshot`, and the final one is `MontyComplete` with the same value
/// in `output`. Tab 2 uses `feedRun`, so `Wallet.deposit(...)` arrives as
/// `MontyInt` and a string expression as `MontyString`.
///
/// `ExternalException(PythonException.typeError, message)` raises the selected
/// Python exception with the supplied `str()` value.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:dart_monty/dart_monty.dart';
import 'package:web_example/demo_bridge.dart';
import 'package:web_example/demo_pool.dart';
import 'package:web_example/demo_ready.dart';

// maxMemory is in bytes. See packages/dart_monty/docs/concepts/resource-limits.md.
const _agentLimits = ResourceLimits(
  maxFeedDuration: Duration(seconds: 5),
  maxMemory: 16 * 1024 * 1024,
);

Object? _defaultToolResult(String name, List<Object?> args) {
  final firstArg = switch (args) {
    [final first, ...] => '$first',
    _ => null,
  };

  return switch (name) {
    'search_docs' => r'Refunds under $500 are auto-eligible within 30 days.',
    'read_invoice' => {
      'id': firstArg ?? 'INV-402',
      'customer': 'Ada Lovelace',
      'amount': 320,
      'status': 'paid',
    },
    'send_email' => {'sent': true, 'to': firstArg ?? ''},
    _ => {'ok': true, 'tool': name},
  };
}

/// Tab 1: the human-in-the-loop AI agent. The controller owns the checked-out
/// session, the suspended tool call and the printed output.
final class _AgentController {
  _AgentController(this._pool);

  final Monty _pool;
  MontySession? _session;
  FunctionSnapshot? _pendingCall;
  final _prints = <String>[];

  Map<String, Object?> _describeSnapshot(MontySnapshot snapshot) =>
      switch (snapshot) {
        final FunctionSnapshot call => _describeCall(call),
        MontyComplete(:final output) => {
          'ok': true,
          'state': 'complete',
          'value': jsonSafeValue(output),
          'prints': _prints.join(),
        },
        NameLookupSnapshot() || FutureSnapshot() => {
          'ok': false,
          'error': 'Unexpected snapshot: ${snapshot.runtimeType}',
        },
      };

  Map<String, Object?> _describeCall(FunctionSnapshot call) {
    final args = call.args.map(jsonSafeValue).toList();
    final kwargs = {
      for (final MapEntry(:key, :value) in call.kwargs.entries)
        key: jsonSafeValue(value),
    };

    return {
      'ok': true,
      'state': 'suspended',
      'functionName': call.functionName,
      'args': args,
      'kwargs': kwargs,
      'defaultResult': _defaultToolResult(call.functionName, args),
      'prints': _prints.join(),
    };
  }

  /// Records [next] as the suspended call, or clears it, and describes it.
  Map<String, Object?> _settle(MontySnapshot next) {
    _pendingCall = next is FunctionSnapshot ? next : null;

    return _describeSnapshot(next);
  }

  /// Resumes lookups and futures automatically and stops at the first
  /// `FunctionSnapshot`. A direct call to an undefined tool name suspends as
  /// a `FunctionSnapshot` without registration, while a bare undefined name is
  /// a `NameLookupSnapshot` that `resumeAuto` turns into `NameError`. This demo
  /// returns every `FunctionSnapshot` to the reviewer, including OS calls such
  /// as `open`, so `functionName` alone does not identify an application tool.
  /// The tool story uses `search_docs`, `read_invoice` and `send_email`.
  /// `ExternalReturnValue` supplies the call's result and `ExternalException`
  /// raises in Python. See packages/dart_monty/docs/api/suspend-and-resume.md
  /// and packages/dart_monty/docs/api/filesystem-and-os.md.
  Future<MontySnapshot> _advanceToToolCall(MontySnapshot start) async {
    var current = start;
    while (current is! MontyComplete) {
      switch (current) {
        case final NameLookupSnapshot lookup:
          current = await lookup.resumeAuto();
        case final FutureSnapshot pending:
          current = await pending.resumeAuto();
        case final FunctionSnapshot call:
          return call;
        case MontyComplete():
          return current;
      }
    }

    return current;
  }

  Future<void> _closeSession() async {
    _pendingCall = null;
    final existing = _session;
    _session = null;
    if (existing != null) await existing.close();
  }

  /// Runs [body] on a fresh session. The session stays open only when [body]
  /// returns a suspended tool call, and closes on completion and on failure.
  Future<Map<String, Object?>> _runOnNewSession(
    Future<MontySnapshot> Function(MontySession session) body,
  ) async {
    // Checkout keeps the session open across browser actions while a tool call
    // is suspended. `withSession` would close it when its callback returns.
    final session = await _pool.checkout(limits: _agentLimits);
    _session = session;
    var keep = false;
    try {
      final next = await _advanceToToolCall(await body(session));
      final response = _settle(next);
      keep = next is FunctionSnapshot;

      return response;
    } on Exception catch (error) {
      return _errorResponse(error);
    } finally {
      if (!keep) await _closeSession();
    }
  }

  Future<Map<String, Object?>> start(String code) async {
    await _closeSession();
    _prints.clear();

    // Tool names have no definition: calls suspend for the UI to answer. The
    // UI's `defaultResult` is a suggestion, and approval sends its own `value`.
    // No search, invoice or email service runs.
    return _runOnNewSession(
      (session) => session.feedStart(
        code,
        printCallback: (_, text) => _prints.add(text),
      ),
    );
  }

  Future<Map<String, Object?>> resume(String actionJson) async {
    final call = _pendingCall;
    if (call == null) return {'ok': false, 'error': 'No suspended tool call'};
    var keep = false;
    try {
      final action = decodeJsonObject(actionJson);
      final ExternalResult answer = switch (jsonStringField(
        action,
        'kind',
        'approve',
      )) {
        'reject' => ExternalException(
          _actionException(
            jsonStringField(action, 'excType', 'PermissionError'),
          ),
          jsonStringField(action, 'message', 'Tool call rejected by reviewer'),
        ),
        _ => ExternalReturnValue(MontyValue.fromDart(action['value'])),
      };
      _pendingCall = null;
      final next = await _advanceToToolCall(await call.resume(answer));
      final response = _settle(next);
      keep = next is FunctionSnapshot;

      return response;
    } on Exception catch (error) {
      _pendingCall = null;
      return _errorResponse(error);
    } finally {
      if (!keep) await _closeSession();
    }
  }

  Map<String, Object?> _errorResponse(Object error) => {
    'ok': false,
    'state': 'error',
    'error': formatDemoError(error),
    'prints': _prints.join(),
  };

  Future<Map<String, Object?>> dumpSuspended() async {
    final call = _pendingCall;
    if (call == null) {
      return {'ok': false, 'error': 'No suspended call to dump'};
    }
    // Serializes the pending execution frame. Upload loads it into a new
    // session and reattaches the print callback.
    final bytes = await call.dump();

    return {'ok': true, 'bytes': bytes.length, 'base64': base64Encode(bytes)};
  }

  Future<Map<String, Object?>> wipe() async {
    await _closeSession();
    // The Dart-side print buffer is separate from the serialized Python frame.
    _prints.clear();

    return {'ok': true, 'state': 'idle', 'message': 'Agent session destroyed.'};
  }

  Future<Map<String, Object?>> uploadSuspended(String base64Data) async {
    final Uint8List bytes;
    try {
      bytes = base64Decode(base64Data.trim());
    } on FormatException catch (error) {
      return {'ok': false, 'error': 'Invalid snapshot bytes: $error'};
    }
    await _closeSession();
    _prints.clear();

    try {
      return await _runOnNewSession(
        (session) async {
          final snapshot = await session.loadSnapshot(
            bytes,
            printCallback: (_, text) => _prints.add(text),
          );
          if (snapshot is! FunctionSnapshot) {
            throw const FormatException(
              'Agent demo accepts only FunctionSnapshot dumps '
              '(suspended function or OS calls).',
            );
          }

          return snapshot;
        },
      );
    } on MontyError catch (error) {
      return {'ok': false, 'error': formatDemoError(error)};
    }
  }
}

PythonException _actionException(String name) {
  for (final value in PythonException.values) {
    if (value.name == name) return value;
  }
  throw FormatException('unknown action exception type: $name');
}

// Tab 2: HostClass policies, nested ExternalModule and .pyi type checking.

/// The host object behind the `wallet` input. `Wallet(...)` in Python builds a
/// separate instance, so `dartWallet` keeps reporting the injected one.
final class _Wallet {
  _Wallet(this.owner, this.balance);
  final String owner;
  int balance;
}

const _billingStubs = '''
def apply_discount(amount: int, pct: int, /) -> int: ...
''';

const _ratesStubs = '''
TAX_PCT: int
''';

HostClass<_Wallet> _buildWalletClass(
  List<Map<String, Object?>> wireLog,
) => HostClass(
  'Wallet',
  isDataclass: true,
  instance: (
    fields: {'owner': (w) => MontyString(w.owner)},
    properties: {
      'balance': (w) {
        wireLog.add({
          'dir': 'Py -> Dart',
          'target': 'Wallet.balance (lazyAttr)',
          'detail': 'read => ${w.balance}',
        });

        return MontyInt(w.balance);
      },
    },
    methods: {
      'deposit': (w, args, kw) => _mutateWallet(w, args, kw, 1, wireLog),
      'withdraw': (w, args, kw) => _mutateWallet(w, args, kw, -1, wireLog),
    },
  ),
  construct: (args, kw) => _constructWallet(args, kw, wireLog),
);

MontyInt _mutateWallet(
  _Wallet wallet,
  List<MontyValue> args,
  Map<String, MontyValue> kwargs,
  int sign,
  List<Map<String, Object?>> wireLog,
) {
  final op = sign > 0 ? 'deposit' : 'withdraw';
  if (args case [MontyInt(value: final delta)] when kwargs.isEmpty) {
    if (delta <= 0) {
      throw ExternalException(
        PythonException.valueError,
        '$op() requires a positive int',
      );
    }
    wallet.balance += sign * delta;
    wireLog.add({
      'dir': 'Py -> Dart',
      'target': 'Wallet.$op($delta)',
      'detail': 'mutated Dart object => balance=${wallet.balance}',
    });

    return MontyInt(wallet.balance);
  }
  throw ExternalException(
    PythonException.typeError,
    kwargs.isNotEmpty ? '$op() takes no keyword arguments' : '$op(amount: int)',
  );
}

_Wallet _constructWallet(
  List<MontyValue> args,
  Map<String, MontyValue> kwargs,
  List<Map<String, Object?>> wireLog,
) {
  if (args case [
    MontyString(value: final owner),
    MontyInt(value: final balance),
  ] when kwargs.isEmpty) {
    wireLog.add({
      'dir': 'Py -> Dart',
      'target': 'Wallet($owner, $balance)',
      'detail': 'constructed live Dart instance',
    });

    return _Wallet(owner, balance);
  }
  throw ExternalException(
    PythonException.typeError,
    kwargs.isNotEmpty
        ? 'Wallet() takes no keyword arguments'
        : 'Wallet(owner: str, balance: int)',
  );
}

ExternalModule _buildBillingModule(
  List<Map<String, Object?>> wireLog,
) => ExternalModule(
  {
    'apply_discount': ExternalFunction('apply_discount', (args, kw) {
      if (args case [
        MontyInt(value: final amount),
        MontyInt(value: final pct),
      ] when kw.isEmpty) {
        final discounted = (amount * (100 - pct)) ~/ 100;
        wireLog.add({
          'dir': 'Py -> Dart',
          'target': 'billing.apply_discount($amount, $pct)',
          'detail': 'returned MontyInt($discounted)',
        });

        return MontyInt(discounted);
      }
      throw ExternalException(
        PythonException.typeError,
        kw.isNotEmpty
            ? 'apply_discount() takes no keyword arguments'
            : 'apply_discount(amount: int, pct: int)',
      );
    }),
    // Nested module for the preset's `import billing.rates`. It supplies
    // `TAX_PCT`.
    'rates': ExternalModule({'TAX_PCT': 8}, stubs: _ratesStubs),
    // `ExternalModule.publicAttrs` hides underscore-prefixed names, so Python
    // sees `AttributeError: module 'billing' has no attribute '_secret_key'`.
    '_secret_key': 'never-exposed-to-python',
  },
  stubs: _billingStubs,
);

/// Host policies for `wallet` and `Wallet`. `Wallet` is the host class exposed
/// through `ClassType`, and `wallet` wraps `liveWallet`. Eager `owner` travels
/// with the instance, and lazy `balance` runs its Dart getter when Python reads
/// it. Each policy is all members, selected names or no members, so an empty
/// `allowedMethods` list exposes no method. Stub declarations never grant
/// permission. See
/// packages/dart_monty/docs/concepts/host-objects.md.
ExposurePolicies _walletPolicies(Map<String, Object?> cfg) => ExposurePolicies(
  eagerAttrs: cfg['eagerOwner'] == true
      ? ExposurePolicy.named(const ['owner'])
      : const ExposurePolicy.none(),
  lazyAttrs: cfg['lazyBalance'] == true
      ? ExposurePolicy.named(const ['balance'])
      : const ExposurePolicy.none(),
  allowedMethods: ExposurePolicy.named(<String>[
    if (cfg['allowDeposit'] == true) 'deposit',
    if (cfg['allowWithdraw'] == true) 'withdraw',
  ]),
);

// Inline `.pyi` declarations describe the inputs. They implement nothing and
// grant no policy access. With `typeCheck` on, checking runs before Python
// executes. See packages/dart_monty/docs/api/host-modules.md.
const _interopInputStubs = '''
class Wallet:
    owner: str
    balance: int
    def __init__(self, owner: str, balance: int, /) -> None: ...
    def deposit(self, amount: int, /) -> int: ...
    def withdraw(self, amount: int, /) -> int: ...

wallet: Wallet
''';

Future<Map<String, Object?>> _runInterop(
  Monty pool,
  String payloadJson,
) async {
  final cfg = decodeJsonObject(payloadJson);
  final wireLog = <Map<String, Object?>>[];
  final policies = _walletPolicies(cfg);
  final walletType = ClassType(
    _buildWalletClass(wireLog),
    init: cfg['allowInit'] == true,
    instancePolicies: policies,
  );
  final liveWallet = _Wallet('Acme Treasury', 250);
  final walletInstance = ClassInstance(
    liveWallet,
    classType: walletType,
    policies: policies,
  );

  final result = await pool.withSession(
    limits: _agentLimits,
    typeCheck: cfg['typeCheck'] == true,
    typeCheckStubs: _interopInputStubs,
    externalModules: {'billing': .factory(() => _buildBillingModule(wireLog))},
    (session) => runFeedWithPrints(
      session,
      jsonStringField(cfg, 'code'),
      inputs: {'wallet': walletInstance, 'Wallet': walletType},
    ),
  );

  return {
    ...result,
    'dartWallet': {'owner': liveWallet.owner, 'balance': liveWallet.balance},
    'wireLog': wireLog,
  };
}

Future<void> main() async {
  final Monty pool;
  try {
    // Caps the pool at 2 browser workers. The caller owns the pool and keeps it
    // open for the page's later actions.
    pool = await startDemoPool(maxProcesses: 2);
  } on Exception catch (error) {
    montyDemoFailed('agent_demo', 'Monty.start failed: $error');

    return;
  }

  final agent = _AgentController(pool);
  exposeDemoApi('AgentDemo', {
    'start': asyncJsonAction1(agent.start),
    'resume': asyncJsonAction1(agent.resume),
    'dumpSuspended': asyncJsonAction(agent.dumpSuspended),
    'wipe': asyncJsonAction(agent.wipe),
    'uploadSuspended': asyncJsonAction1(agent.uploadSuspended),
    'runInterop': asyncJsonAction1((payload) => _runInterop(pool, payload)),
  });
  montyDemoReady('agent_demo');
}
