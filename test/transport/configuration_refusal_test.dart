import 'package:dart_monty/src/core/monty.dart';
import 'package:dart_monty/src/core/proto_session.dart';
import 'package:dart_monty/src/core/worker_pool.dart';
import 'package:dart_monty/src/protocol/proto/monty/v1/monty.pb.dart' as pb;
import 'package:dart_monty/src/transport/spawn_handle.dart';
import 'package:test/test.dart';

import '../legacy/core/unit/worker/_scripted_channel.dart';

void main() {
  test(
    'Configure refusal keeps the channel available for another Configure',
    () async {
      final channel = ScriptedChannel([
        answer([
          pb.ChildEvent(
            sessionRefused: pb.SessionRefused(message: 'invalid settings'),
          ),
        ]),
        answer([ok()]),
        answer([completeNone()]),
      ]);
      addTearDown(channel.close);
      await expectLater(ProtoSession.open(channel), throwsArgumentError);
      expect(channel.kills, 0);
      expect(channel.isAlive, isTrue);
      final session = await ProtoSession.open(channel);
      await session.feed('None');
      expect(channel.requests.map((request) => request.whichKind()), [
        pb.ParentRequest_Kind.configure,
        pb.ParentRequest_Kind.configure,
        pb.ParentRequest_Kind.feed,
      ]);
    },
  );

  test(
    'configuration refusal releases pool capacity for another checkout',
    () async {
      final refused = ScriptedChannel([
        answer([
          pb.ChildEvent(
            sessionRefused: pb.SessionRefused(message: 'invalid settings'),
          ),
        ]),
      ]);
      final accepted = ScriptedChannel([
        answer([ok()]),
        answer([completeNone()]),
        answer([ok()]),
      ]);
      var opens = 0;
      final pool = await startMonty(
        const PoolOptions(maxProcesses: 1),
        open: () =>
            PendingSpawn((_) async => opens++ == 0 ? refused : accepted),
      );
      addTearDown(pool.close);
      await expectLater(pool.checkout(), throwsArgumentError);
      expect(refused.kills, 1);
      final session = await pool.checkout();
      await session.feedRun('None');
      await session.close();
      expect(opens, 2);
    },
  );
}
