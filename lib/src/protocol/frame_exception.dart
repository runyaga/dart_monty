/// Framing errors ([FrameException] and its subclasses) from `monty-proto`.
library;

/// A failure that leaves the byte stream unusable: the next byte can no longer
/// be trusted to start a frame.
///
/// An oversized, truncated, or malformed worker reply becomes
/// `MontyCrashedError` and finishes the session.
sealed class FrameException implements Exception {
  const FrameException();
}

/// A length prefix, or a body about to be sent, exceeds the maximum.
///
/// Public session calls map this exception to their documented errors. An
/// oversized reply desynchronizes the stream, throws `MontyCrashedError`, and
/// ends the session.
final class FrameTooLargeException extends FrameException {
  /// Creates the error for a frame of [length] bytes against [max].
  const FrameTooLargeException(this.length, this.max);

  /// The length the prefix claimed, or the size of the body to send.
  final int length;

  /// The maximum in force.
  final int max;

  @override
  String toString() =>
      'FrameTooLargeException: frame of $length bytes exceeds maximum of '
      '$max bytes';
}

/// A whole frame arrived whose body does not decode as upstream decodes it:
/// malformed protobuf, invalid UTF-8, a node upstream rejects, or a frame
/// that exhausts the decode budget.
///
/// Upstream's `FrameError::Decode`; its pool discards the worker.
final class FrameDecodeException extends FrameException {
  /// Creates the error for the reason upstream's decoder would give.
  const FrameDecodeException(this.reason);

  /// What was wrong with the body.
  final String reason;

  @override
  String toString() => 'FrameDecodeException: frame decode error: $reason';
}

/// The stream ended inside a frame: the peer died while writing.
///
/// Upstream's `FrameError::Truncated`.
final class FrameTruncatedException extends FrameException {
  /// Creates the error for a stream that ended [_pendingBytes] into a frame.
  const FrameTruncatedException(this._pendingBytes);

  /// Bytes of the unfinished frame received before the end, prefix included.
  final int _pendingBytes;

  @override
  String toString() =>
      'FrameTruncatedException: stream ended mid-frame, $_pendingBytes '
      'bytes into it';
}
