/// AI Agent Suspend/Resume + HostClass Policies + .pyi ExternalModule demo.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:dart_monty/dart_monty.dart';
import 'package:web_example/demo_bridge.dart';
import 'package:web_example/demo_pool.dart';
import 'package:web_example/demo_ready.dart';

Monty? _pool;
MontySession? _agentSession;
FunctionSnapshot? _pendingCall;
final List<String> _agentPrints = <String>[];

const _agentLimits = ResourceLimits(
  maxFeedDuration: Duration(seconds: 5),
  maxMemory: 16 * 1024 * 1024,
);

// ---------------------------------------------------------------------------
// Tab 1: Human-in-the-loop AI Agent (FunctionSnapshot suspend/resume + dump)
// ---------------------------------------------------------------------------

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

Map<String, Object?> _describeSnapshot(MontySnapshot snapshot) {
  if (snapshot is FunctionSnapshot) {
    _pendingCall = snapshot;
    final args = snapshot.args.map(jsonSafeValue).toList();
    final kwargs = {
      for (final MapEntry(:key, :value) in snapshot.kwargs.entries)
        key: jsonSafeValue(value),
    };

    return {
      'ok': true,
      'state': 'suspended',
      'functionName': snapshot.functionName,
      'args': args,
      'kwargs': kwargs,
      'defaultResult': _defaultToolResult(snapshot.functionName, args),
      'prints': _agentPrints.join(),
    };
  }
  _pendingCall = null;
  if (snapshot is MontyComplete) {
    return {
      'ok': true,
      'state': 'complete',
      'value': jsonSafeValue(snapshot.output),
      'prints': _agentPrints.join(),
    };
  }

  return {'ok': false, 'error': 'Unexpected snapshot: ${snapshot.runtimeType}'};
}

Future<MontySnapshot> _advanceToToolCall(MontySnapshot start) async {
  var current = start;
  while (current is NameLookupSnapshot || current is FutureSnapshot) {
    current = switch (current) {
      final NameLookupSnapshot lookup => await lookup.resumeAuto(),
      final FutureSnapshot pending => await pending.resumeAuto(),
      _ => current,
    };
  }

  return current;
}

Future<void> _closeAgentSession() async {
  _pendingCall = null;
  final existing = _agentSession;
  _agentSession = null;
  if (existing != null) await existing.close();
}

Future<Map<String, Object?>> _agentStart(String code) async {
  await _closeAgentSession();
  _agentPrints.clear();
  final pool = _pool ?? await startDemoPool(maxProcesses: 2);
  _pool = pool;
  final session = await pool.checkout(limits: _agentLimits);
  _agentSession = session;
  final first = await session.feedStart(
    code,
    printCallback: (_, text) => _agentPrints.add(text),
  );
  final next = await _advanceToToolCall(first);
  if (next is MontyComplete) await _closeAgentSession();

  return _describeSnapshot(next);
}

Future<Map<String, Object?>> _agentResume(String actionJson) async {
  final call = _pendingCall;
  if (call == null) return {'ok': false, 'error': 'No suspended tool call'};
  final action = jsonDecode(actionJson) as Map<String, Object?>;
  final kind = action['kind'] as String? ?? 'approve';
  final ExternalResult answer = kind == 'reject'
      ? ExternalException(
          action['excType'] as String? ?? 'PermissionError',
          action['message'] as String? ?? 'Tool call rejected by reviewer',
        )
      : ExternalReturnValue(MontyValue.fromDart(action['value']));
  _pendingCall = null;
  try {
    final resumed = await call.resume(answer);
    final next = await _advanceToToolCall(resumed);
    if (next is MontyComplete) await _closeAgentSession();

    return _describeSnapshot(next);
  } on Object catch (error) {
    await _closeAgentSession();

    return {
      'ok': false,
      'state': 'error',
      'error': formatDemoError(error),
      'prints': _agentPrints.join(),
    };
  }
}

Future<Map<String, Object?>> _agentDumpSuspended() async {
  final call = _pendingCall;
  if (call == null) return {'ok': false, 'error': 'No suspended call to dump'};
  final bytes = await call.dump();

  return {'ok': true, 'bytes': bytes.length, 'base64': base64Encode(bytes)};
}

Future<Map<String, Object?>> _agentWipe() async {
  await _closeAgentSession();

  return {'ok': true, 'state': 'idle', 'message': 'Agent session destroyed.'};
}

Future<Map<String, Object?>> _agentUploadSuspended(String base64Data) async {
  final Uint8List bytes;
  try {
    bytes = base64Decode(base64Data.trim());
  } on FormatException catch (error) {
    return {'ok': false, 'error': 'Invalid snapshot bytes: $error'};
  }
  await _closeAgentSession();
  final pool = _pool ?? await startDemoPool(maxProcesses: 2);
  _pool = pool;
  final session = await pool.checkout(limits: _agentLimits);
  _agentSession = session;
  final restored = await session.loadSnapshot(
    bytes,
    printCallback: (_, text) => _agentPrints.add(text),
  );
  final next = await _advanceToToolCall(restored);

  return _describeSnapshot(next);
}

// ---------------------------------------------------------------------------
// Tab 2: HostClass Policies + Nested ExternalModule + .pyi Type Checking
// ---------------------------------------------------------------------------

final class _AgentDemo {
  _AgentDemo(this.owner, this.balance);
  final String owner;
  int balance;
}

const _billingStubs = '''
def apply_discount(amount: int, pct: int) -> int: ...
''';

const _ratesStubs = '''
TAX_PCT: int
''';

HostClass<_AgentDemo> _buildWalletClass(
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
      'deposit': (w, args, _) => _mutateWallet(w, args, 1, wireLog),
      'withdraw': (w, args, _) => _mutateWallet(w, args, -1, wireLog),
    },
  ),
  construct: (args, _) => _constructWallet(args, wireLog),
);

MontyInt _mutateWallet(
  _AgentDemo wallet,
  List<MontyValue> args,
  int sign,
  List<Map<String, Object?>> wireLog,
) {
  final op = sign > 0 ? 'deposit' : 'withdraw';
  if (args case [final MontyInt delta] when delta.value > 0) {
    wallet.balance += sign * delta.value;
    wireLog.add({
      'dir': 'Py -> Dart',
      'target': 'Wallet.$op(${delta.value})',
      'detail': 'mutated Dart object => balance=${wallet.balance}',
    });

    return MontyInt(wallet.balance);
  }
  throw ExternalException('ValueError', '$op() requires a positive int');
}

_AgentDemo _constructWallet(
  List<MontyValue> args,
  List<Map<String, Object?>> wireLog,
) {
  if (args case [final MontyString owner, final MontyInt balance]) {
    wireLog.add({
      'dir': 'Py -> Dart',
      'target': 'Wallet(${owner.value}, ${balance.value})',
      'detail': 'constructed live Dart instance',
    });

    return _AgentDemo(owner.value, balance.value);
  }
  throw const ExternalException(
    'TypeError',
    'Wallet(owner: str, balance: int)',
  );
}

ExternalModule _buildBillingModule(List<Map<String, Object?>> wireLog) =>
    ExternalModule(
      {
        'apply_discount': MontyHostFunction('apply_discount', (args, _) {
          if (args case [final MontyInt amount, final MontyInt pct]) {
            final discounted = (amount.value * (100 - pct.value)) ~/ 100;
            wireLog.add({
              'dir': 'Py -> Dart',
              'target': 'billing.apply_discount(${amount.value}, ${pct.value})',
              'detail': 'returned MontyInt($discounted)',
            });

            return MontyInt(discounted);
          }
          throw const ExternalException(
            'TypeError',
            'apply_discount(amount: int, pct: int)',
          );
        }),
        'rates': ExternalModule({'TAX_PCT': 8}, stubs: _ratesStubs),
        '_secret_key': 'never-exposed-to-python',
      },
      stubs: _billingStubs,
    );

({Object? eagerAttrs, Object? lazyAttrs, Object? allowedMethods})
_walletPolicies(Map<String, Object?> cfg) => (
  eagerAttrs: cfg['eagerOwner'] == true ? <String>['owner'] : null,
  lazyAttrs: cfg['lazyBalance'] == true ? <String>['balance'] : null,
  allowedMethods: <String>[
    if (cfg['allowDeposit'] == true) 'deposit',
    if (cfg['allowWithdraw'] == true) 'withdraw',
  ],
);

const _interopInputStubs = '''
class Wallet:
    owner: str
    balance: int
    def __init__(self, owner: str, balance: int) -> None: ...
    def deposit(self, amount: int) -> int: ...
    def withdraw(self, amount: int) -> int: ...

wallet: Wallet
''';

Future<Map<String, Object?>> _runInterop(String payloadJson) async {
  final cfg = jsonDecode(payloadJson) as Map<String, Object?>;
  final wireLog = <Map<String, Object?>>[];
  final policies = _walletPolicies(cfg);
  final walletType = ClassType(
    _buildWalletClass(wireLog),
    init: cfg['allowInit'] == true,
    instancePolicies: policies,
  );
  final liveWallet = _AgentDemo('Acme Treasury', 250);
  final walletInstance = ClassInstance(
    liveWallet,
    classType: walletType,
    policies: policies,
  );

  final pool = _pool ?? await startDemoPool(maxProcesses: 2);
  _pool = pool;
  final result = await pool.withSession(
    limits: _agentLimits,
    typeCheck: cfg['typeCheck'] == true,
    typeCheckStubs: _interopInputStubs,
    externalModules: {'billing': () => _buildBillingModule(wireLog)},
    (session) => runFeedWithPrints(
      session,
      cfg['code'] as String? ?? '',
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
  try {
    _pool = await startDemoPool(maxProcesses: 2);
  } on Object catch (error) {
    montyDemoFailed('agent_demo', 'Monty.start failed: $error');

    return;
  }

  exposeDemoApi('AgentDemo', {
    'start': asyncJsonAction1(_agentStart),
    'resume': asyncJsonAction1(_agentResume),
    'dumpSuspended': asyncJsonAction(_agentDumpSuspended),
    'wipe': asyncJsonAction(_agentWipe),
    'uploadSuspended': asyncJsonAction1(_agentUploadSuspended),
    'runInterop': asyncJsonAction1(_runInterop),
  });
  montyDemoReady('agent_demo');
}
