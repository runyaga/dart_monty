part of 'host_answers.dart';

/// A feed's mount table and the route its OS calls take.
///
/// The route is the table's own call, or the one the host injected: a
/// supplied route replaces the table's call, it does not follow it.
final class _HostAnswersMounts {
  const _HostAnswersMounts(this.table, this.route);

  /// The feed's overlay and budgets, absent without mounts.
  final MountFeedTable? table;

  /// Where an OS call goes before the OS handler.
  final _MountRoute? route;
}

/// The mount table for [mount], and the route its calls take: the injected
/// [route] when there is one, else the table's own call.
_HostAnswersMounts _mountsFor(List<MountDir>? mount, _MountRoute? route) {
  final table = beginMountFeed(mount);

  return _HostAnswersMounts(table, route ?? table?.call);
}
