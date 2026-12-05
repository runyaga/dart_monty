part of 'monty_value.dart';

// ---------------------------------------------------------------------------
// DateTime types
// ---------------------------------------------------------------------------

/// Represents a Python `datetime.date` value.
@immutable
final class MontyDate extends MontyValue {
  /// Creates a [MontyDate] with the given [year], [month], and [day].
  const MontyDate({required this.year, required this.month, required this.day});

  /// The year component.
  final int year;

  /// The month component (1-12).
  final int month;

  /// The day component (1-31).
  final int day;

  @override
  int get _graphKind => _kFixed;

  @override
  DateTime toDart() => dartValue;

  @override
  DateTime get dartValue => DateTime(year, month, day);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is MontyDate &&
          other.year == year &&
          other.month == month &&
          other.day == day);

  @override
  int get hashCode => Object.hash(year, month, day);

  @override
  String toString() =>
      'MontyDate($year-${month.toString().padLeft(2, '0')}'
      '-${day.toString().padLeft(2, '0')})';

  @override
  Map<String, Object?> _toJson() => {
    '__type': 'date',
    'year': year,
    'month': month,
    'day': day,
  };
}

/// Represents a Python `datetime.datetime` value.
@immutable
final class MontyDateTime extends MontyValue {
  /// Creates a [MontyDateTime] with the given components.
  const MontyDateTime({
    required this.year,
    required this.month,
    required this.day,
    required this.hour,
    required this.minute,
    required this.second,
    this.microsecond = 0,
    this.offsetSeconds,
    this.timeZoneName,
    this.fold = 0,
  });

  /// The year component.
  final int year;

  /// The month component (1-12).
  final int month;

  /// The day component (1-31).
  final int day;

  /// The hour component (0-23).
  final int hour;

  /// The minute component (0-59).
  final int minute;

  /// The second component (0-59).
  final int second;

  /// The microsecond component (0-999999).
  final int microsecond;

  /// The UTC offset in seconds, or `null` for naive datetimes.
  final int? offsetSeconds;

  /// The timezone name, or `null` for naive datetimes.
  final String? timeZoneName;

  /// Python's repeated-wall-time flag, retained on this Dart wrapper.
  /// The upstream datetime wire value does not carry this flag.
  final int fold;

  /// Returns an aware datetime as a UTC [DateTime] at its instant and a
  /// naive datetime as a local [DateTime] from its fields. A [DateTime] has no
  /// zone name, so
  /// [timeZoneName] stays on this value only.
  @override
  DateTime toDart() => dartValue;

  @override
  DateTime get dartValue => switch (offsetSeconds) {
    final offset? => DateTime.utc(
      year,
      month,
      day,
      hour,
      minute,
      second - offset,
      0,
      microsecond,
    ),
    null => DateTime(year, month, day, hour, minute, second, 0, microsecond),
  };

  /// Two aware datetimes are equal at the same instant, regardless of offset
  /// or zone name. Two naive datetimes are equal when their fields match.
  /// A naive datetime never equals an aware datetime, as in Python.
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is MontyDateTime &&
          (offsetSeconds == null) == (other.offsetSeconds == null) &&
          (offsetSeconds == null
              ? _naiveEquals(other)
              : _instantSeconds == other._instantSeconds &&
                    microsecond == other.microsecond));

  @override
  String toString() =>
      'MontyDateTime($year-${month.toString().padLeft(2, '0')}'
      '-${day.toString().padLeft(2, '0')}T'
      '${hour.toString().padLeft(2, '0')}:'
      '${minute.toString().padLeft(2, '0')}:'
      '${second.toString().padLeft(2, '0')})';

  bool _naiveEquals(MontyDateTime o) =>
      o.year == year &&
      o.month == month &&
      o.day == day &&
      o.hour == hour &&
      o.minute == minute &&
      o.second == second &&
      o.microsecond == microsecond;

  /// The whole seconds from 1970-01-01T00:00Z to an aware datetime's
  /// instant. Exact on every compiler (under 2^53 for any Python date).
  int get _instantSeconds =>
      _daysFromCivil(year, month, day) * 86400 +
      hour * 3600 +
      minute * 60 +
      second -
      (offsetSeconds ?? 0);

  /// The hash of what [==] compares: the instant, or the naive fields.
  @override
  int get hashCode => offsetSeconds == null
      ? Object.hash(year, month, day, hour, minute, second, microsecond)
      : Object.hash(_instantSeconds, microsecond);

  @override
  Map<String, Object?> _toJson() => {
    '__type': 'datetime',
    'year': year,
    'month': month,
    'day': day,
    'hour': hour,
    'minute': minute,
    'second': second,
    'microsecond': microsecond,
    'offset_seconds': offsetSeconds,
    'timezone_name': timeZoneName,
  };
}

/// Represents a Python `datetime.timedelta` value.
@immutable
final class MontyTimeDelta extends MontyValue {
  /// Creates a [MontyTimeDelta] with the given components.
  const MontyTimeDelta({
    required this.days,
    required this.seconds,
    this.microseconds = 0,
  });

  /// The number of days.
  final int days;

  /// The number of seconds (0-86399).
  final int seconds;

  /// The number of microseconds (0-999999).
  final int microseconds;

  @override
  int get _graphKind => _kFixed;

  /// The [Duration] of exactly this timedelta.
  ///
  /// Throws [DurationConversionException] when a [Duration] cannot hold it
  /// exactly on this
  /// platform (an `int` cannot hold the microsecond count exactly: beyond
  /// 2^63, or, on dart2js, a count a double cannot represent), rather than
  /// truncating. The value itself stays usable.
  @override
  Duration toDart() => dartValue;

  /// The [Duration] of exactly this timedelta.
  ///
  /// Throws [DurationConversionException] when a [Duration] cannot hold the
  /// exact microsecond count on this platform.
  @override
  Duration get dartValue {
    final total =
        (BigInt.from(days) * BigInt.from(86400) + BigInt.from(seconds)) *
            BigInt.from(1000000) +
        BigInt.from(microseconds);
    if (!total.isValidInt) {
      throw DurationConversionException(
        'timedelta(days=$days, seconds=$seconds, microseconds=$microseconds) '
        'is $total microseconds, which a Duration cannot hold exactly here',
      );
    }

    return Duration(microseconds: total.toInt());
  }

  /// Converts this timedelta to a Dart [Duration].
  ///
  /// Throws [DurationConversionException] when the exact microsecond count
  /// cannot fit in a [Duration] on this platform.
  Duration toDuration() => dartValue;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is MontyTimeDelta &&
          other.days == days &&
          other.seconds == seconds &&
          other.microseconds == microseconds);

  @override
  int get hashCode => Object.hash(days, seconds, microseconds);

  @override
  String toString() => 'MontyTimeDelta(days=$days, seconds=$seconds)';

  @override
  Map<String, Object?> _toJson() => {
    '__type': 'timedelta',
    'days': days,
    'seconds': seconds,
    'microseconds': microseconds,
  };
}

/// Represents a Python `datetime.timezone` value.
@immutable
final class MontyTimeZone extends MontyValue {
  /// Creates a [MontyTimeZone] with the given [offsetSeconds] and [name].
  const MontyTimeZone({required this.offsetSeconds, this.name});

  /// The UTC offset in seconds.
  final int offsetSeconds;

  /// The timezone name, or `null` if unnamed.
  final String? name;

  @override
  Map<String, Object?> toDart() => dartValue;

  @override
  Map<String, Object?> get dartValue => _markDartValue(_toJson(), 'timezone');

  /// As Python's `timezone.__eq__`: by offset. The name is not compared.
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is MontyTimeZone && other.offsetSeconds == offsetSeconds);

  @override
  int get hashCode => offsetSeconds.hashCode;

  @override
  String toString() => 'MontyTimeZone(offset=$offsetSeconds, name=$name)';

  @override
  Map<String, Object?> _toJson() => {
    '__type': 'timezone',
    'offset_seconds': offsetSeconds,
    'name': name,
  };
}

/// Python's `datetime.time`.
///
/// Carries the same fields as the Rust arm, including the tz-aware ones: a
/// `time` can hold a UTC offset and a fold flag exactly as a `datetime` can.
@immutable
final class MontyTime extends MontyValue {
  /// Creates a [MontyTime].
  const MontyTime({
    required this.hour,
    required this.minute,
    required this.second,
    this.microsecond = 0,
    this.offsetSeconds,
    this.timeZoneName,
    this.fold = 0,
  });

  /// Hour, 0-23.
  final int hour;

  /// Minute, 0-59.
  final int minute;

  /// Second, 0-59.
  final int second;

  /// Microsecond, 0-999999.
  final int microsecond;

  /// UTC offset in seconds, or null for a naive time.
  final int? offsetSeconds;

  /// The tzinfo name, if the time carries one.
  final String? timeZoneName;

  /// Python's `fold`, disambiguating a repeated wall-clock time.
  final int fold;

  /// Dart has no time-of-day type in `dart:core`, so this represents itself
  /// rather than lying about being a [DateTime] on an arbitrary date.
  @override
  MontyTime toDart() => dartValue;

  @override
  MontyTime get dartValue => this;

  @override
  String toString() =>
      'MontyTime($hour:$minute:$second.$microsecond'
      '${offsetSeconds == null ? '' : ' offset=$offsetSeconds'})';

  /// Compares naive times by their fields and aware times by microseconds
  /// of the day minus their UTC offsets, without wrapping at midnight.
  /// A naive time never equals an aware time. The comparison excludes [fold]
  /// and [timeZoneName], as upstream's `Time::py_eq_impl` does.
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is MontyTime &&
          (offsetSeconds == null) == (other.offsetSeconds == null) &&
          other._adjustedMicros == _adjustedMicros);

  /// The microseconds of the day [==] compares: less the offset when aware
  /// (upstream `Time::adjusted_micros`, crates/monty/src/types/time.rs:139).
  int get _adjustedMicros =>
      ((hour * 60 + minute) * 60 + second - (offsetSeconds ?? 0)) * 1000000 +
      microsecond;

  /// The hash of what [==] compares.
  @override
  int get hashCode => Object.hash(offsetSeconds == null, _adjustedMicros);

  @override
  Map<String, Object?> _toJson() => {
    '__type': 'time',
    'hour': hour,
    'minute': minute,
    'second': second,
    'microsecond': microsecond,
    'offset_seconds': offsetSeconds,
    'timezone_name': timeZoneName,
    'fold': fold,
  };
}

/// The days from 1970-01-01 to the proleptic Gregorian date [y]-[m]-[d]
/// (Howard Hinnant's `days_from_civil`), exact for any Python date.
int _daysFromCivil(int y, int m, int d) {
  final yy = m <= 2 ? y - 1 : y;
  final era = (yy < 0 ? yy - 399 : yy) ~/ 400;
  final yoe = yy - era * 400;
  final shifted = m + (m < 3 ? 9 : -3); // March is month 0
  final doy = (shifted * 153 + 2) ~/ 5 + d - 1;
  final doe = yoe * 365 + yoe ~/ 4 - yoe ~/ 100 + doy;

  return era * 146097 + doe - 719468;
}
