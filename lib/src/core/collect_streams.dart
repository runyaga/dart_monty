/// Upstream's print collectors, [CollectStreams] and [CollectString]
/// (`monty-python/src/print_target.rs` at v1.1.0): pass one as a feed's
/// print callback to keep what the sandbox prints, under a byte cap. One
/// file holds both, named after the first.
///
/// Upstream's print target handles its collectors itself. A Dart print
/// callback is a function, so each collector is callable instead. Its
/// [CollectStreams.call] is what the session calls for each printed
/// fragment, and may be called directly too.
///
library;

import 'dart:async';

import 'package:dart_monty/src/core/resource_limits.dart';
import 'package:dart_monty/src/protocol/monty_error.dart';
import 'package:dart_monty/src/protocol/python_rules.dart';

/// Upstream's `DEFAULT_MAX_PRINT_COLLECT_BYTES`: each collector's default
/// cap.
const int _defaultMaxPrintCollectBytes = 10 << 20;

/// Upstream's `COLLECT_STREAMS_ENTRY_OVERHEAD`: the bytes a [CollectStreams]
/// charges for each entry beyond its text, so many tiny fragments cannot
/// outgrow the cap.
const int _collectStreamsEntryOverhead = 64;

/// Collects printed fragments as ordered stream and text records.
///
/// Each record costs its UTF-8 text length plus 64 bytes against this
/// collector's cap. The cap is independent of session memory, applies across
/// every feed using this instance, and defaults to 10 MiB. Null removes the
/// cap for trusted code. The [output] getter does not drain the records.
final class CollectStreams {
  /// Creates an empty collector and throws [ArgumentError] for a negative cap.
  CollectStreams({int? maxBytes = _defaultMaxPrintCollectBytes})
    : _maxBytes = _checkedCap(maxBytes);

  final int? _maxBytes;
  final List<(String, String)> _output = [];

  /// The bytes charged so far.
  int _charged = 0;

  /// Keeps [text] as printed to [stream], `'stdout'` or `'stderr'`. Any
  /// other [stream] throws [ArgumentError].
  ///
  /// A fragment that would take the charge past the cap is refused whole,
  /// and nothing is kept or charged: it throws [MontyRuntimeError], Python
  /// `MemoryError` with upstream's text for a memory limit
  /// ([memoryLimitError]), the error a session's feed then fails with.
  void call(String stream, String text) {
    _checkStream(stream);
    final add = utf8Length(text) + _collectStreamsEntryOverhead;
    _checkLimit(_charged, add, _maxBytes);
    _output.add((stream, text));
    _charged += add;
  }

  /// Returns the records so far in a new list.
  List<(String, String)> snapshotOutput() => List.of(_output);

  /// Returns a copy of the records so far.
  List<(String, String)> get output => snapshotOutput();

  /// Upstream's `repr`: `CollectStreams(output=[('stdout', 'text'), ...])`.
  @override
  String toString() {
    final records = _output
        .map((r) => '(${pythonRepr(r.$1)}, ${pythonRepr(r.$2)})')
        .join(', ');

    return 'CollectStreams(output=[$records])';
  }
}

/// Collects printed text from both streams in delivery order.
///
/// Text costs its UTF-8 length with no per-fragment overhead against this
/// collector's cap. The cap is independent of session memory, applies across
/// every feed using this instance, and defaults to 10 MiB. Null removes the
/// cap for trusted code. The [output] getter does not drain the text.
final class CollectString {
  /// Creates an empty collector and throws [ArgumentError] for a negative cap.
  CollectString({
    // collect_streams_test.dart supplies bounded, null, and negative caps.
    // ignore: never-passed-parameters
    int? maxBytes = _defaultMaxPrintCollectBytes,
  }) : _maxBytes = _checkedCap(maxBytes);

  final int? _maxBytes;
  final StringBuffer _output = StringBuffer();

  /// The UTF-8 length of [_output].
  int _bytes = 0;

  /// Whether [_output] ends with a lead surrogate, which a fragment that
  /// starts with a trail surrogate pairs with.
  bool _endsWithLead = false;

  /// Appends [text] as printed to [stream], `'stdout'` or `'stderr'`. The
  /// stream is not kept, and nothing separates fragments. Any other
  /// [stream] throws [ArgumentError].
  ///
  /// The charge is the UTF-8 length of the whole text: a surrogate pair
  /// split across two fragments is one 4-byte character, not two 3-byte
  /// halves. A fragment that would take the text past the cap is refused
  /// whole: it throws [MontyRuntimeError], as [CollectStreams.call] does.
  void call(String stream, String text) {
    _checkStream(stream);
    final pairs =
        _endsWithLead && text.isNotEmpty && _isTrail(text.codeUnitAt(0));
    // The lead was charged 3 alone and the trail 3; paired they are 4.
    final add = utf8Length(text) - (pairs ? 2 : 0);
    _checkLimit(_bytes, add, _maxBytes);
    _output.write(text);
    _bytes += add;
    if (text.isNotEmpty) {
      _endsWithLead = _isLead(text.codeUnitAt(text.length - 1));
    }
  }

  /// Returns the collected text.
  String snapshotOutput() => _output.toString();

  /// The text collected so far.
  String get output => snapshotOutput();

  /// Upstream's `repr`: `CollectString(output='text')`.
  @override
  String toString() => 'CollectString(output=${pythonRepr(output)})';
}

/// Per collector overflow thrown during a feed's print delivery, that
/// delivery ([deliverPrint]): only such an error passes through that feed
/// as it is (see [isCollectorOverflow]).
final Expando<Object> _overflows = Expando('print collector overflow');

/// The zone value naming the print delivery a callback runs in.
final Object _deliveryKey = Object();

/// Runs [callback] as part of [delivery], a feed's print delivery, so an
/// overflow a collector throws inside it, synchronously or after an await,
/// is known to come from that delivery.
FutureOr<void> deliverPrint(
  Object delivery,
  FutureOr<void> Function() callback,
) => runZoned(callback, zoneValues: {_deliveryKey: delivery});

/// Whether [error] is an overflow a collector threw during [delivery],
/// which that feed raises as it is, as upstream raises its collectors'
/// `MemoryError`. Anything else a print callback throws, an overflow
/// thrown elsewhere and rethrown too, is classified as a host exception.
bool isCollectorOverflow(Object error, Object delivery) =>
    error is MontyRuntimeError && identical(_overflows[error], delivery);

bool _isLead(int unit) => unit >= 0xD800 && unit <= 0xDBFF;

bool _isTrail(int unit) => unit >= 0xDC00 && unit <= 0xDFFF;

int? _checkedCap(int? maxBytes) {
  validateUnsigned(maxBytes, 'maxBytes');

  return maxBytes;
}

void _checkStream(String stream) {
  if (stream != 'stdout' && stream != 'stderr') {
    throw ArgumentError.value(
      stream,
      'stream',
      "must be 'stdout' or 'stderr'",
    );
  }
}

/// Upstream's `check_print_collect_limit`: refuses a growth by [add] of
/// [current] past [limit]. Equality fits, and a null [limit] is no cap.
void _checkLimit(int current, int add, int? limit) {
  if (limit == null) return;
  final used = current + add;
  if (used > limit) {
    final error = memoryLimitError(used, limit);
    if (Zone.current[_deliveryKey] case final Object delivery) {
      _overflows[error] = delivery;
    }
    throw error;
  }
}
