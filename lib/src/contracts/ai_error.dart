/// The stable values of [AIError.code].
abstract final class AIErrorCode {
  static const authentication = 'authentication';
  static const permissionDenied = 'permission_denied';
  static const rateLimited = 'rate_limited';
  static const network = 'network';
  static const timeout = 'timeout';
  static const invalidRequest = 'invalid_request';
  static const notFound = 'not_found';
  static const contextLengthExceeded = 'context_length_exceeded';
  static const provider = 'provider';
  static const invalidResponse = 'invalid_response';
  static const streamInterrupted = 'stream_interrupted';
  static const cancelled = 'cancelled';
}

/// The error thrown by providers and agents.
final class AIError implements Exception {
  const AIError(
    this.code,
    this.message, {
    this.status,
    this.retryAfterMs,
    this.cause,
  });

  /// One of the [AIErrorCode] values.
  final String code;
  final String message;

  /// HTTP status, when the error came from an HTTP response.
  final int? status;

  /// How long the server asked the caller to wait, in milliseconds.
  final int? retryAfterMs;

  /// The underlying error. It is not part of [toString].
  final Object? cause;

  @override
  String toString() =>
      'AIError($code${status == null ? '' : ', $status'}): $message';
}
