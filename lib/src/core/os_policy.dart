/// OsPolicy and RandomSeed validation and Configure encoding.
/// Fixed timezone values use MontyTimeZone.
///
/// Typed policies select clock, timezone and random initialization forms.
/// Checkout rejects values refused by upstream with its message.
library;

import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:dart_monty/src/core/resource_limits.dart';
import 'package:dart_monty/src/core/tz_names.g.dart';
import 'package:dart_monty/src/protocol/proto/monty/v1/monty.pb.dart' as pb;
import 'package:dart_monty/src/protocol/python_rules.dart'
    show surrogateEncodeError;
import 'package:dart_monty/src/protocol/values/monty_value.dart'
    show MontyBytes, MontyTimeZone;
import 'package:dart_monty/src/transport/zone_database.dart';
import 'package:fixnum/fixnum.dart';
import 'package:meta/meta.dart';

enum _DateTimeMode { system, callHost, fixed }

/// The session's clock source.
@immutable
final class DateTimePolicy {
  /// Uses the worker's clock.
  const DateTimePolicy.system() : _mode = .system, _fixedValue = null;

  /// Delegates clock calls to the host.
  const DateTimePolicy.callHost() : _mode = .callHost, _fixedValue = null;

  /// Freezes the clock at [value].
  const DateTimePolicy.fixed(DateTime value)
    : _mode = .fixed,
      _fixedValue = value;

  final _DateTimeMode _mode;
  final DateTime? _fixedValue;

  void _encode(pb.OsPolicy policy) => switch ((_mode, _fixedValue)) {
    (.system, _) => policy.system = pb.Unit(),
    (.callHost, _) => policy.callHost = pb.Unit(),
    (.fixed, final DateTime value) => policy.fixed = _fixed(value),
    (.fixed, null) => throw StateError('missing fixed clock'),
  };

  pb.SandboxTimeZone? _zone() {
    final value = _fixedValue;
    if (value == null || value.isUtc) return null;

    return _timeZoneToProto(
      MontyTimeZone(
        offsetSeconds: value.timeZoneOffset.inSeconds,
        name: value.timeZoneName,
      ),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is DateTimePolicy &&
      (_mode, _fixedValue) == (other._mode, other._fixedValue);

  @override
  int get hashCode => Object.hash(_mode, _fixedValue);
}

/// The session's local timezone.
@immutable
final class TimeZonePolicy {
  /// Uses UTC.
  const TimeZonePolicy.utc() : _zoneName = 'utc', _fixedZone = null;

  /// Uses a timezone name checked at checkout.
  const TimeZonePolicy.named(String name) : _zoneName = name, _fixedZone = null;

  /// Uses a fixed offset and optional name.
  const TimeZonePolicy.fixed(MontyTimeZone value)
    : _zoneName = null,
      _fixedZone = value;

  final String? _zoneName;
  final MontyTimeZone? _fixedZone;

  void _validate() {
    if (_zoneName case final String name) _validateZoneName(name);
    if (_fixedZone case final MontyTimeZone zone) _validateTimeZone(zone);
  }

  pb.SandboxTimeZone _toProto() => switch ((_zoneName, _fixedZone)) {
    (_, final MontyTimeZone zone) => _timeZoneToProto(zone),
    ('utc', null) => pb.SandboxTimeZone(utc: pb.Unit()),
    (final String name, null) => pb.SandboxTimeZone(named: name),
    (null, null) => throw StateError('missing timezone'),
  };

  (String?, MontyTimeZone?, String?) get _identity =>
      (_zoneName, _fixedZone, _fixedZone?.name);

  @override
  bool operator ==(Object other) =>
      other is TimeZonePolicy && _identity == other._identity;

  @override
  int get hashCode => _identity.hashCode;
}

enum _RandomStartMode { system, callHost, seeded }

/// The session's initial random state.
@immutable
final class RandomStartPolicy {
  /// Uses the worker's OS entropy.
  const RandomStartPolicy.system() : _mode = .system, _seed = null;

  /// Requests initial entropy from the host.
  const RandomStartPolicy.callHost() : _mode = .callHost, _seed = null;

  /// Initializes randomness with [seed].
  const RandomStartPolicy.seeded(RandomSeed seed)
    : _mode = .seeded,
      _seed = seed;

  final _RandomStartMode _mode;
  final RandomSeed? _seed;

  void _validate() => _seed?._validate();

  void _encode(pb.OsPolicy policy) => switch ((_mode, _seed)) {
    (.system, _) => policy.randomSystem = pb.Unit(),
    (.callHost, _) => policy.randomCallHost = pb.Unit(),
    (.seeded, final RandomSeed seed) => policy.seed = seed.toProto(),
    (.seeded, null) => throw StateError('missing random seed'),
  };

  @override
  bool operator ==(Object other) =>
      other is RandomStartPolicy &&
      (_mode, _seed) == (other._mode, other._seed);

  @override
  int get hashCode => Object.hash(_mode, _seed);
}

/// Upstream's `OSPolicy`: the clock, zone, sleep, process clock and initial
/// randomness a session gets, and which of them it asks the host for.
///
/// Each null keeps upstream's default: the system clock in UTC, system
/// sleeps capped at 10 s, a zero process clock, and OS entropy.
@immutable
final class OsPolicy {
  /// The session's OS settings.
  const OsPolicy({
    // The constructor parameter supports injected datetime behavior.
    // ignore: never-passed-parameters
    this.datetime,
    // The constructor parameter supports injected timezone behavior.
    // ignore: never-passed-parameters
    this.timezone,
    // The constructor parameter supports injected sleep behavior.
    // ignore: never-passed-parameters
    this.sleep,
    // The constructor parameter supports injected system sleep limits.
    // ignore: never-passed-parameters
    this.sleepSystemMax,
    // The constructor parameter supports injected process time behavior.
    // ignore: never-passed-parameters
    this.processTime,
    // The constructor parameter supports injected random start behavior.
    // ignore: never-passed-parameters
    this.randomStart,
  });

  /// The clock source, optionally frozen to microsecond precision.
  /// A fixed local instant implies its zone unless [timezone] is set.
  final DateTimePolicy? datetime;

  /// The sandbox's local timezone, checked at checkout.
  final TimeZonePolicy? timezone;

  /// The `time.sleep()` behavior: [SleepMode.system] (the default) waits on
  /// the system clock, [SleepMode.callHost] makes an OS call, and
  /// [SleepMode.zero] skips the wait.
  final SleepMode? sleep;

  /// The longest one system sleep waits. Longer ones are cut to it. Null is
  /// 10 s. [uncappedSleep] disables the cap, upstream's `float('inf')`. Only
  /// with [sleep] [SleepMode.system].
  final Duration? sleepSystemMax;

  /// What `time.process_time()` reports: [ProcessTimeMode.zero] (the
  /// default) or [ProcessTimeMode.elapsed].
  final ProcessTimeMode? processTime;

  /// The source of the initial random state.
  final RandomStartPolicy? randomStart;

  @override
  bool operator ==(Object other) =>
      other is OsPolicy &&
      _sameClockPolicy(other, this) &&
      other.sleep == sleep &&
      other.sleepSystemMax == sleepSystemMax &&
      other.processTime == processTime &&
      other.randomStart == randomStart;

  @override
  int get hashCode => Object.hash(
    datetime,
    timezone,
    sleep,
    sleepSystemMax,
    processTime,
    randomStart,
  );

  /// Checks timezone names, offsets, seeds and sleep/process settings.
  void _validate() {
    timezone?._validate();
    randomStart?._validate();
    _validateSleepMax();
  }

  /// The longest one system sleep is charged, in nanoseconds: the
  /// system-sleep maximum, or Rust's `Duration::MAX` for [uncappedSleep],
  /// as upstream's `float('inf')`.
  BigInt get _systemSleepCapNanos {
    final max = _systemSleepMax;

    return max == uncappedSleep ? durationMaxNanos : nanosOf(max);
  }

  /// The longest one system sleep waits: [sleepSystemMax] under the system
  /// mode, else upstream's 10 s (the parent's ceiling whatever the mode).
  Duration get _systemSleepMax =>
      (sleep ?? .system) == .system ? sleepSystemMax ?? _sleepMax : _sleepMax;

  /// The wire form, every arm set, as upstream's encoder sends it.
  pb.OsPolicy _toProto() {
    final policy = pb.OsPolicy(
      timezone: _zone(),
      sleep: switch (sleep ?? .system) {
        .callHost => pb.SleepMode(callHost: pb.Unit()),
        .zero => pb.SleepMode(zero: pb.Unit()),
        .system => pb.SleepMode(
          system: pb.SystemSleep(maxMicros: _sleepMicros(_systemSleepMax)),
        ),
      },
    );
    (datetime ?? const DateTimePolicy.system())._encode(policy);
    (randomStart ?? const RandomStartPolicy.system())._encode(policy);
    if (processTime == .elapsed) {
      policy.elapsed = pb.Unit();
    } else {
      policy.zero = pb.Unit();
    }

    return policy;
  }

  /// [sleepSystemMax] must be a duration, and only with the system sleep.
  void _validateSleepMax() {
    final max = sleepSystemMax;
    if (max == null) return;
    final refusal = durationRefusal(max);
    if (refusal != null) {
      throw ArgumentError.value(
        max,
        'sleepSystemMax',
        'invalid sleep_system_max: $refusal',
      );
    }
    final mode = sleep ?? .system;
    if (mode == .system) return;
    throw ArgumentError.value(
      max,
      'sleepSystemMax',
      "sleep_system_max only applies to sleep='system', not "
          "'${_sleepModeName(mode)}'",
    );
  }

  /// Uses the explicit zone, the fixed instant's zone, or UTC.
  pb.SandboxTimeZone _zone() {
    final explicit = timezone;
    if (explicit != null) return explicit._toProto();

    return datetime?._zone() ?? pb.SandboxTimeZone(utc: pb.Unit());
  }
}

/// Selects how Python sleep calls are handled.
enum SleepMode {
  /// Waits on the system clock, up to [OsPolicy.sleepSystemMax].
  system,

  /// Sends sleep calls to the OS handler.
  callHost,

  /// Returns from sleep calls without waiting.
  zero,
}

/// Selects the value returned by `time.process_time()`.
enum ProcessTimeMode {
  /// Returns zero.
  zero,

  /// Returns elapsed process time.
  elapsed,
}

String _sleepModeName(SleepMode mode) => switch (mode) {
  .system => 'system',
  .callHost => 'call_host',
  .zero => 'zero',
};

/// Throws upstream's refusal of [name] as the `timezone` argument: a string
/// with no UTF-8 form, then a name that is neither `'utc'` nor one the tz
/// database resolves (monty-types `NamedZone::resolve`).
void _validateZoneName(String name) {
  final unencodable = surrogateEncodeError(name);
  if (unencodable != null) {
    throw ArgumentError.value(name, 'timezone', unencodable);
  }
  if (name == 'utc' || isKnownZone(name)) return;
  throw ArgumentError.value(name, 'timezone', "unknown timezone '$name'");
}

/// Whether the worker's tz database resolves [name] to a named zone, as
/// monty-types `NamedZone::resolve` asks it: at most 100 bytes, each
/// `/`-part non-empty, not `.` or `..`, of ASCII letters, digits and
/// `._+-`, then looked up ignoring ASCII case.
///
/// The database is jiff's: the host's zoneinfo directory where a native
/// worker reads one, else the copy compiled into every worker ([tzNames]).
// This public check supports timezone validation at the transport boundary.
// ignore: unnecessarily-public-code
bool isKnownZone(String name) {
  if (name.length > 100) return false;
  for (final part in name.split('/')) {
    if (part.isEmpty || part == '.' || part == '..') return false;
    if (!_zonePart.hasMatch(part)) return false;
  }
  // jiff's special names, whatever the database (tz/db/mod.rs
  // `special_time_zone`): `Etc/Unknown` has no IANA name, so upstream
  // refuses it.
  switch (name.toLowerCase()) {
    case 'utc':
      return true;
    case 'etc/unknown':
      return false;
  }

  return platformZoneDatabase().hostZoneKnown(name) ?? isBundledZone(name);
}

/// Whether the copy of the tz database every worker holds ([tzNames]) has
/// [name], ignoring ASCII case: the database where there is no host one.
// This public check exposes the bundled timezone lookup.
// ignore: unnecessarily-public-code
bool isBundledZone(String name) =>
    _zonesByLowerName.contains(name.toLowerCase());

final RegExp _zonePart = RegExp(r'^[A-Za-z0-9._+-]+$');

/// [tzNames] as the database matches them, ignoring ASCII case.
final Set<String> _zonesByLowerName = {
  for (final name in tzNames) name.toLowerCase(),
};

/// Upstream's `SleepMode::DEFAULT_MAX`.
const Duration _sleepMax = Duration(seconds: 10);

/// The `Duration` that spells an uncapped system sleep: 2^53 - 1
/// microseconds, exact on every compiler.
const Duration uncappedSleep = Duration(microseconds: 9007199254740991);

void _validateTimeZone(MontyTimeZone zone) {
  final offsetSeconds = zone.offsetSeconds;
  final name = zone.name;
  if (offsetSeconds < _minI32 || offsetSeconds > _maxI32) {
    throw ArgumentError.value(
      offsetSeconds,
      'offsetSeconds',
      'number too ${offsetSeconds < 0 ? 'small' : 'large'} to fit in '
          'target type',
    );
  }
  final zoneName = name;
  final unencodable = zoneName == null ? null : surrogateEncodeError(zoneName);
  if (unencodable != null) {
    throw ArgumentError.value(zoneName, 'name', unencodable);
  }
  if (offsetSeconds < _minOffset || offsetSeconds > _maxOffset) {
    throw ArgumentError.value(
      offsetSeconds,
      'offsetSeconds',
      'timezone offset_seconds must be within '
          '$_minOffset..=$_maxOffset, got $offsetSeconds',
    );
  }
}

pb.SandboxTimeZone _timeZoneToProto(MontyTimeZone zone) =>
    zone.offsetSeconds == 0 && zone.name == 'UTC'
    ? pb.SandboxTimeZone(utc: pb.Unit())
    : pb.SandboxTimeZone(
        fixed: pb.TimeZone(offsetSeconds: zone.offsetSeconds, name: zone.name),
      );

/// Upstream's `MIN_TIMEZONE_OFFSET_SECONDS` and `MAX_...`.
const int _minOffset = -86399;
const int _maxOffset = 86399;

/// The range of the `i32` upstream extracts an offset into.
const int _minI32 = -0x80000000;
const int _maxI32 = 0x7FFFFFFF;

/// Upstream's `RandomSeed`: a `random.seed()` argument, one constructor per
/// kind, so dart2js, where `1` and `1.0` are one value, still sends the
/// kind the caller meant.
@immutable
final class RandomSeed {
  /// An integer seed.
  const RandomSeed.integer(BigInt seed) : _seed = seed;

  /// A float seed. OsPolicy validation rejects a non-finite value.
  const RandomSeed.float(double seed) : _seed = seed;

  /// A string seed.
  const RandomSeed.string(String seed) : _seed = seed;

  /// A bytes seed, a copy of [seed]; a value outside 0..255 is an
  /// [ArgumentError], as for [MontyBytes].
  // Not const: the copy keeps the seed immutable.
  RandomSeed.bytes(List<int> seed) : _seed = MontyBytes(seed).value;

  /// The seed: a [BigInt], a `double`, a [String] or a [Uint8List].
  final Object _seed;

  /// Equal as upstream's dicts are: an integer and a float seed of equal
  /// value are equal, compared exactly, as Python compares them.
  @override
  bool operator ==(Object other) =>
      other is RandomSeed &&
      switch ((_seed, other._seed)) {
        (final Uint8List a, final Uint8List b) => _bytes.equals(a, b),
        (final BigInt a, final double b) ||
        (final double b, final BigInt a) => _integral(b) == a,
        (final double a, final double b) => a == b,
        (final a, final b) => a == b,
      };

  /// An integer seed and the float equal to it hash alike.
  @override
  int get hashCode => switch (_seed) {
    final Uint8List bytes => _bytes.hash(bytes),
    final double f => Object.hash(double, _integral(f) ?? f),
    final BigInt n => Object.hash(double, n),
    final seed => Object.hash(seed.runtimeType, seed),
  };

  /// Throws [ArgumentError] for what upstream's parsing refuses, with its
  /// message: a float seed that is not finite, a string seed with no UTF-8
  /// form.
  void _validate() {
    final seed = _seed;
    if (seed is String) {
      final unencodable = surrogateEncodeError(seed);
      if (unencodable == null) return;
      throw ArgumentError.value(seed, 'randomStart', unencodable);
    }
    if (seed is! double || seed.isFinite) return;
    // Rust's Display for a non-finite f64.
    var shown = seed.isNegative ? '-inf' : 'inf';
    if (seed.isNaN) shown = 'NaN';
    throw ArgumentError.value(
      seed,
      'randomStart',
      'random_start seed must be finite, not $shown',
    );
  }

  /// The wire form. An integer as its two's-complement bytes.
  pb.RandomSeed _toProto() => switch (_seed) {
    final BigInt n => pb.RandomSeed(int_1: signedBytesLe(n)),
    final double f => pb.RandomSeed(float: f),
    final String s => pb.RandomSeed(str: s),
    final Uint8List b => pb.RandomSeed(bytes: b),
    _ => throw StateError('unreachable seed $_seed'),
  };
}

const ListEquality<int> _bytes = ListEquality();

/// [f] as the integer it equals, or null when it is not integral.
BigInt? _integral(double f) =>
    f.isFinite && f == f.truncateToDouble() ? BigInt.from(f) : null;

/// [n] in two's complement, little-endian, in the fewest bytes (num-bigint's
/// `to_signed_bytes_le`, which the worker decodes).
// This encoder preserves signed two's-complement boundaries.
// ignore: unnecessarily-public-code
List<int> signedBytesLe(BigInt n) {
  final out = <int>[];
  final byteMask = BigInt.from(0xff);
  final minusOne = BigInt.from(-1);
  var rest = n;
  for (;;) {
    final byte = (rest & byteMask).toInt();
    rest = rest >> 8;
    out.add(byte);
    final signClear = byte & 0x80 == 0;
    if ((rest == BigInt.zero && signClear) ||
        (rest == minusOne && !signClear)) {
      return out;
    }
  }
}

/// [instant] as the wire's seconds and microsecond, from its milliseconds
/// and its sub-millisecond microseconds: exact on dart2js too, where the
/// microseconds since the epoch can pass 2^53.
pb.FixedDateTime _fixed(DateTime instant) {
  final ms = instant.millisecondsSinceEpoch;
  final rest = ms % 1000;

  return pb.FixedDateTime(
    unixSeconds: Int64((ms - rest) ~/ 1000),
    microsecond: rest * 1000 + instant.microsecond,
  );
}

/// [max] in wire microseconds. [uncappedSleep] is `u64::MAX`, which the
/// uint64 field holds as the 64-bit pattern of -1.
Int64 _sleepMicros(Duration max) =>
    max == uncappedSleep ? Int64(-1) : durationMicros(max);

/// [OsPolicy]'s internal validation and wire encoding stay outside public
/// show lists.
extension OsPolicyInternal on OsPolicy {
  /// See the private member.
  void validate() => _validate();

  /// See the private member.
  BigInt get systemSleepCapNanos => _systemSleepCapNanos;

  /// See the private member.
  Duration get systemSleepMax => _systemSleepMax;

  /// See the private member.
  pb.OsPolicy toProto() => _toProto();
}

/// [RandomSeed]'s wire encoding stays outside public show lists.
extension RandomSeedInternal on RandomSeed {
  /// See the private member.
  // Wire arms preserve immutable byte copies.
  // ignore: unnecessarily-public-code
  pb.RandomSeed toProto() => _toProto();
}

bool _sameClockPolicy(OsPolicy a, OsPolicy b) =>
    a.datetime == b.datetime && a.timezone == b.timezone;
