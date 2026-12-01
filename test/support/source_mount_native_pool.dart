import 'package:dart_monty/dart_monty.dart';
import 'package:dart_monty/src/core/monty.dart';
import 'package:dart_monty/src/core/proto_session.dart';
import 'package:dart_monty/src/core/worker_pool.dart';
import 'package:dart_monty/src/transport/channel_factory.dart';
import 'package:test/test.dart';

import 'observed_native_channels.dart';

const _limits = ResourceLimits(maxTurnDuration: Duration(seconds: 30));

/// Supplies explicit limits to every direct FFI checkout.
final class SourceMountPool {
  SourceMountPool(this.pool);
  final Monty pool;

  final _sessions = <MontySession>[];

  Future<MontySession> checkout() async {
    final session = await pool.checkout(limits: _limits);
    _sessions.add(session);
    return session;
  }

  Future<T> withSession<T>(Future<T> Function(MontySession) body) =>
      pool.withSession(body, limits: _limits);
}

Future<T> withSourceMountPool<T>(
  String transport,
  Future<T> Function(SourceMountPool) body, {
  int maxProcesses = 1,
  Duration? requestTimeout,
}) async {
  if (transport == 'ffiWasm') {
    final pool = await Monty.start(
      maxProcesses: maxProcesses,
      backend: MontyBackend.ffiWasm,
      requestTimeout: requestTimeout,
    );
    try {
      return await body(SourceMountPool(pool));
    } finally {
      await pool.close();
    }
  }
  final ffi = ObservedFfi();
  final processes = MountProcesses();
  final channels = transport == 'ffi' ? ffi : processes;
  final pool = await startMonty(
    PoolOptions(
      backend: transport == 'ffi' ? MontyBackend.ffi : MontyBackend.process,
      maxProcesses: maxProcesses,
      requestTimeout: requestTimeout,
    ),
    open: channels.open,
  );
  final scoped = SourceMountPool(pool);
  try {
    return await body(scoped);
  } finally {
    await pool.close();
    for (final session in scoped._sessions) {
      await session.close();
    }
    if (transport == 'ffi') {
      expect(ffi.handles, isNotEmpty);
      await ffi.expectDestroyed();
    } else {
      expect(processes.channels, isNotEmpty);
      for (final channel in processes.channels) {
        expect(await channel.exitCode, isA<int>());
        expect(channel.isAlive, false);
      }
    }
  }
}

Future<void> withSourceMountInterpreter(
  String transport,
  Future<void> Function(ProtoSession) body,
) async {
  if (transport == 'ffiWasm') {
    final channel = await platformChannelFactory(
      MontyBackend.ffiWasm,
    ).open().ready;
    final session = await ProtoSession.open(channel);
    try {
      await body(session);
    } finally {
      await session.close();
    }
    return;
  }
  final ffi = ObservedFfi();
  final processes = MountProcesses();
  final channels = transport == 'ffi' ? ffi : processes;
  final channel = await channels.open().ready;
  final session = await ProtoSession.open(channel);
  try {
    await body(session);
  } finally {
    await session.close();
    if (transport == 'ffi') {
      expect(ffi.handles, isNotEmpty);
      await ffi.expectDestroyed();
    } else {
      for (final process in processes.channels) {
        expect(await process.exitCode, isA<int>());
        expect(process.isAlive, false);
      }
    }
  }
}
