/// What a host answered, read back from the requests it sent: the recording
/// `FakeMontySession` keeps, and the contract suite takes from a real
/// session's channel to compare with it.
///
/// `dart_monty_testing.dart` exports `FakeAnswer`.
library;

import 'package:dart_monty/src/protocol/arena_reader.dart';
import 'package:dart_monty/src/protocol/monty_snapshot.dart';
import 'package:dart_monty/src/protocol/proto/monty/v1/monty.pb.dart' as pb;
import 'package:dart_monty/src/protocol/python_exception.g.dart'
    show PythonException;
import 'package:dart_monty/src/protocol/raised_record.dart';
import 'package:dart_monty/src/protocol/values/monty_value.dart';

/// One host answer recorded by a fake session.
///
/// `callId` is null for a lookup. `batch` is null for a call or lookup,
/// restarts at zero for each feed, and is shared by futures settled in the
/// same batch. `answer` is null for `not_found`, `not_handled`, or an
/// undefined name.
/// `FakeAnswer` is the public record type for recorded host answers.
typedef FakeAnswer = ({int? callId, int? batch, ExternalResult? answer});

/// The answers in the requests a session sends, in order.
final class FakeAnswers {
  /// The answers so far.
  final List<FakeAnswer> answers = [];

  int _batch = 0;

  /// Records the answers [request] carries. A feed restarts the batch
  /// numbering, as call ids restart with each feed.
  // _contract.dart's RecordingChannel.turn records every request through add.
  // ignore: cyclomatic-complexity
  void add(pb.ParentRequest request) {
    switch (request.whichKind()) {
      case pb.ParentRequest_Kind.feed:
        _batch = 0;
      case pb.ParentRequest_Kind.resumeCall:
        final resume = request.resumeCall;
        answers.add((
          callId: resume.callId,
          batch: null,
          answer: _resultOf(resume.result, resume.values),
        ));
      case pb.ParentRequest_Kind.resumeNameLookup:
        answers.add((
          callId: null,
          batch: null,
          answer: _lookupOf(request.resumeNameLookup),
        ));
      case pb.ParentRequest_Kind.resumeFutures:
        final batch = _batch++;
        final resume = request.resumeFutures;
        for (final result in resume.results) {
          answers.add((
            callId: result.callId,
            batch: batch,
            answer: _resultOf(result.result, resume.values),
          ));
        }
      case pb.ParentRequest_Kind.configure ||
          pb.ParentRequest_Kind.installDependencies ||
          pb.ParentRequest_Kind.dump ||
          pb.ParentRequest_Kind.load ||
          pb.ParentRequest_Kind.reset ||
          pb.ParentRequest_Kind.shutdown ||
          pb.ParentRequest_Kind.abortFeed ||
          pb.ParentRequest_Kind.pong ||
          pb.ParentRequest_Kind.notSet:
        return;
    }
  }
}

/// The answer [result] carries, its values in [values].
ExternalResult? _resultOf(pb.ExtFunctionResult result, pb.Arena values) =>
    switch (result.whichKind()) {
      pb.ExtFunctionResult_Kind.returnValue => ExternalReturnValue(
        ArenaReader(values)[result.returnValue],
      ),
      pb.ExtFunctionResult_Kind.error => exceptionOf(result.error),
      pb.ExtFunctionResult_Kind.future => const ExternalFuture(),
      pb.ExtFunctionResult_Kind.moduleFile ||
      pb.ExtFunctionResult_Kind.notFound ||
      pb.ExtFunctionResult_Kind.notHandled ||
      pb.ExtFunctionResult_Kind.notSet => null,
    };

/// The answer [lookup] carries: the bound value, the exception, or null for
/// an undefined name.
ExternalResult? _lookupOf(pb.ResumeNameLookup lookup) => switch (lookup
    .whichKind()) {
  pb.ResumeNameLookup_Kind.value => ExternalReturnValue(
    ArenaReader(lookup.values)[lookup.value],
  ),
  pb.ResumeNameLookup_Kind.error => exceptionOf(lookup.error),
  pb.ResumeNameLookup_Kind.undefined || pb.ResumeNameLookup_Kind.notSet => null,
};

/// [raised] as the [ExternalException] a host sent.
// exception_attributes_test.dart reads replayed exception attributes.
// ignore: unnecessarily-public-code
ExternalException exceptionOf(pb.RaisedException raised) => ExternalException(
  _pythonException(raised.excType),
  _exceptionMessage(raised),
  attributes: _exceptionAttributes(raised),
);

String? _exceptionMessage(pb.RaisedException raised) => _messageFor(
  raised.excType,
  raised.hasMessage() ? raised.message : null,
);

Map<String, MontyValue> _exceptionAttributes(pb.RaisedException raised) =>
    raised.hasData()
    ? payloadOf(
            raised.data,
            raised.hasMessage() ? raised.message : null,
          )?.attributes ??
          const {}
    : const {};

PythonException _pythonException(String name) {
  for (final value in PythonException.values) {
    if (value.name == name) return value;
  }
  return PythonException.exception;
}

String? _messageFor(String name, String? message) {
  if (PythonException.values.any((value) => value.name == name)) return message;
  return message == null || message.isEmpty ? name : '$name: $message';
}
