import 'package:dart_monty/src/protocol/values/monty_value.dart';

/// Builders for the named stat tuple accepted by the worker.
abstract final class StatResult {
  const StatResult._();

  /// A regular file, preserving full mode bits and using epoch seconds.
  static MontyNamedTuple fileStat(
    int size, [
    // stat_result_test.dart calls fileStat with explicit and default modes.
    // ignore: unnecessary-optional-parameters
    int mode = 0x1A4,
    // stat_result_test.dart supplies exact file timestamps.
    // ignore: never-passed-parameters
    double? mtime,
  ]) => _stat(mode < 0x200 ? mode | 0x8000 : mode, 1, size, mtime);

  /// A directory with two links and a conventional 4096-byte size.
  static MontyNamedTuple dirStat([
    // stat_result_test.dart supplies directory permissions and full modes.
    // ignore: never-passed-parameters
    int mode = 0x1ED,
    // stat_result_test.dart supplies exact directory timestamps.
    // ignore: never-passed-parameters
    double? mtime,
  ]) => _stat(mode < 0x200 ? mode | 0x4000 : mode, 2, 4096, mtime);
}

MontyNamedTuple _stat(int mode, int links, int size, double? mtime) {
  final time = MontyFloat(
    mtime ?? DateTime.now().microsecondsSinceEpoch / 1000000,
  );

  return MontyNamedTuple(
    typeName: 'StatResult',
    fieldNames: const [
      'st_mode',
      'st_ino',
      'st_dev',
      'st_nlink',
      'st_uid',
      'st_gid',
      'st_size',
      'st_atime',
      'st_mtime',
      'st_ctime',
    ],
    items: [
      MontyInt(mode),
      const MontyInt(0),
      const MontyInt(0),
      MontyInt(links),
      const MontyInt(0),
      const MontyInt(0),
      MontyInt(size),
      time,
      time,
      time,
    ],
  );
}
