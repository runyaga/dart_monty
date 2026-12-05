part of 'os_access.dart';

const _randomSizeTypeError = ExternalException(
  .typeError,
  'size must be an integer',
);
const _randomSizeError = ExternalException(
  .valueError,
  'negative argument not allowed',
);
const _sleepTypeError = ExternalException(.typeError, 'sleep expects a number');
const _sleepNaNError = ExternalException(
  .valueError,
  'Invalid value NaN (not a number)',
);
const _sleepOverflowError = ExternalException(
  .overflowError,
  'timestamp out of range for platform time_t',
);
const _negativeSleepError = ExternalException(
  .valueError,
  'sleep length must be non-negative',
);

final class _OsAccessDefaults {
  _OsAccessDefaults(this.maxUrandomBytes, this.maxSleep) {
    if (maxUrandomBytes < 0) {
      throw ArgumentError('max_urandom_bytes must be non-negative');
    }
    if (maxSleep?.isNegative ?? false) {
      throw ArgumentError('max_sleep must be non-negative');
    }
  }
  final int maxUrandomBytes;
  final Duration? maxSleep;
  FutureOr<MontyValue> call(String name, List<MontyValue> args) =>
      switch (name) {
        'date.today' => _today(),
        'datetime.now' => _now(args.firstOrNull),
        'time.time' => MontyFloat(
          DateTime.now().microsecondsSinceEpoch / 1000000,
        ),
        'os.urandom' => _random(args.firstOrNull),
        'time.sleep' ||
        'asyncio.sleep' ||
        'system.sleep' ||
        'system.async_sleep' => _sleep(args.firstOrNull),
        _ => throw const OsCallNotHandledException(),
      };
  MontyBytes _random(MontyValue? arg) {
    if (arg is! MontyInt) {
      throw _randomSizeTypeError;
    }
    final size = arg.value;
    if (size > maxUrandomBytes) {
      throw ExternalException(
        .memoryError,
        'os.urandom() size exceeds max_urandom_bytes ($maxUrandomBytes)',
      );
    }
    if (size < 0) {
      throw _randomSizeError;
    }
    final random = Random.secure();

    return MontyBytes(List.generate(size, (_) => random.nextInt(256)));
  }

  Future<MontyValue> _sleep(MontyValue? arg) async {
    final seconds = switch (arg) {
      MontyInt(:final value) => value.toDouble(),
      MontyFloat(:final value) => value,
      _ => throw _sleepTypeError,
    };
    final cap = maxSleep?.inMicroseconds;
    final capSeconds = cap == null ? null : cap / 1000000;
    final capped = capSeconds == null || seconds <= capSeconds
        ? seconds
        : capSeconds;
    if (capped.isNaN) {
      throw _sleepNaNError;
    }
    // As CPython's time.sleep: a non-finite value fails conversion
    // (OverflowError) before the sign check, so -inf is OverflowError.
    if (!capped.isFinite) {
      throw _sleepOverflowError;
    }
    if (capped < 0) {
      throw _negativeSleepError;
    }
    await Future<void>.delayed(
      Duration(microseconds: (capped * 1000000).round()),
    );

    return const MontyNone();
  }
}

MontyDate _today() {
  final now = DateTime.now();

  return MontyDate(year: now.year, month: now.month, day: now.day);
}

MontyDateTime _now(MontyValue? zone) {
  final tz = zone is MontyTimeZone ? zone : null;
  final now = tz == null
      ? DateTime.now()
      : DateTime.now().toUtc().add(Duration(seconds: tz.offsetSeconds));

  return MontyDateTime(
    year: now.year,
    month: now.month,
    day: now.day,
    hour: now.hour,
    minute: now.minute,
    second: now.second,
    microsecond: now.millisecond * 1000 + now.microsecond,
    offsetSeconds: tz?.offsetSeconds,
    timeZoneName: tz?.name,
  );
}
