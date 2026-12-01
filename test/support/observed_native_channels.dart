import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:dart_monty/src/protocol/frame.dart' as wire;
import 'package:dart_monty/src/protocol/monty_backend.dart';
import 'package:dart_monty/src/protocol/proto/monty/v1/monty.pb.dart' as pb;
import 'package:dart_monty/src/transport/channel_factory.dart';
import 'package:dart_monty/src/transport/in_process_bindings.dart';
import 'package:dart_monty/src/transport/in_process_channel.dart';
import 'package:dart_monty/src/transport/monty_channel.dart';
import 'package:dart_monty/src/transport/process_channel.dart';
import 'package:dart_monty/src/transport/spawn_handle.dart';
import 'package:dart_monty/src/transport/worker/worker_locator.dart';
import 'package:test/test.dart';

InProcessBindings contributorBindings() {
  final worker = Isolate.resolvePackageUriSync(
    Uri.parse('package:dart_monty/${workerPackagePath(Abi.current())}'),
  )!;
  final name = switch (Platform.operatingSystem) {
    'windows' => 'dart_monty_worker.dll',
    'macos' => 'libdart_monty_worker.dylib',
    _ => 'libdart_monty_worker.so',
  };
  return createInProcessBindings(
    libraryPath: worker.resolve(name).toFilePath(),
  );
}

final class ObservedFfi implements ChannelFactory {
  ObservedFfi({InProcessBindings Function()? load, this.rewriteRequest})
    : _load = load ?? contributorBindings;

  @override
  final Isolation isolation = Isolation.none;

  final InProcessBindings Function() _load;
  final void Function(pb.ParentRequest)? rewriteRequest;
  late final InProcessBindings bindings = _load();
  final handles = <int>[];
  final channels = <InProcessChannel>[];
  final feedDispatched = Completer<void>();
  int cancellations = 0;
  int closes = 0;

  @override
  SpawnHandle open({String? workerLocation}) => PendingSpawn((_) async {
    final channel = InProcessChannel.withPort(
      _TrackingBindings(this),
      ReceivePort(),
    );
    channels.add(channel);
    return channel;
  });

  @override
  int defaultMaxProcesses() => 2;
  @override
  int? pid(MontyChannel channel) => null;
  int get protocolVersion => bindings.protocolVersion;
  int dispatch(int handle, Uint8List frame) {
    final request = pb.ParentRequest.fromBuffer(wire.Frame.split(frame).single);
    rewriteRequest?.call(request);
    final result = bindings.dispatch(
      handle,
      rewriteRequest == null ? frame : wire.Frame.encode(request),
    );
    if (pb.ParentRequest.fromBuffer(wire.Frame.split(frame).single).hasFeed() &&
        !feedDispatched.isCompleted) {
      feedDispatched.complete();
    }
    return result;
  }

  int cancel(int handle) {
    cancellations++;
    return bindings.cancel(handle);
  }

  int close(int handle) {
    closes++;
    return bindings.close(handle);
  }

  Future<void> expectDestroyed() async {
    for (final channel in channels) {
      await channel.resourceRelease.timeout(const Duration(seconds: 70));
      expect(channel.isAlive, isFalse);
    }
    for (final handle in handles) {
      expect(bindings.cancel(handle), -1);
      expect(bindings.close(handle), -1);
      expect(bindings.dispatch(handle, Uint8List(0)), -1);
    }
  }
}

final class _TrackingBindings implements InProcessBindings {
  _TrackingBindings(this.owner);
  final ObservedFfi owner;
  @override
  int get protocolVersion => owner.protocolVersion;
  @override
  int open(int nativePort) {
    final handle = owner.bindings.open(nativePort);
    owner.handles.add(handle);
    return handle;
  }

  @override
  int dispatch(int handle, Uint8List frame) => owner.dispatch(handle, frame);
  @override
  int cancel(int handle) => owner.cancel(handle);
  @override
  int close(int handle) => owner.close(handle);
}

final class MountProcesses implements ChannelFactory {
  @override
  final Isolation isolation = Isolation.process;

  final ChannelFactory delegate = platformChannelFactory();
  final channels = <ProcessChannel>[];
  @override
  SpawnHandle open({String? workerLocation}) {
    final handle = delegate.open(workerLocation: workerLocation);
    unawaited(
      handle.ready.then((channel) => channels.add(channel as ProcessChannel)),
    );
    return handle;
  }

  @override
  int defaultMaxProcesses() => 2;
  @override
  int? pid(MontyChannel channel) => delegate.pid(channel);
}
