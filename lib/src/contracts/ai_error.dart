import 'package:syzygy_foundation_flutter/syzygy_foundation_flutter.dart';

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

  /// This error as a Foundation [SyzygyError], for code that handles any
  /// Syzygy error.
  SyzygyError toSyzygyError() => AISyzygyError(this);

  @override
  String toString() =>
      'AIError($code${status == null ? '' : ', $status'}): $message';
}

/// An [AIError] seen as a Foundation [SyzygyError].
///
/// [AIError] cannot be one itself, because its [AIError.code] is a `String`.
/// [underlyingError] is the [AIError].
final class AISyzygyError extends SyzygyError {
  const AISyzygyError(this.error);

  final AIError error;

  @override
  SyzygyErrorCode get code => switch (error.code) {
        AIErrorCode.authentication => SyzygyErrorCode.unauthenticated,
        AIErrorCode.permissionDenied => SyzygyErrorCode.forbidden,
        AIErrorCode.rateLimited ||
        AIErrorCode.provider =>
          SyzygyErrorCode.serverError,
        AIErrorCode.network ||
        AIErrorCode.streamInterrupted =>
          SyzygyErrorCode.networkUnavailable,
        AIErrorCode.timeout => SyzygyErrorCode.timeout,
        AIErrorCode.notFound => SyzygyErrorCode.notFound,
        AIErrorCode.invalidResponse => SyzygyErrorCode.decodingFailed,
        AIErrorCode.cancelled => SyzygyErrorCode.cancelled,
        // `invalid_request` and `context_length_exceeded` keep their names.
        _ => SyzygyErrorCode(error.code),
      };

  @override
  String get message => error.message;

  @override
  SyzygyErrorSeverity get severity => error.code == AIErrorCode.cancelled
      ? SyzygyErrorSeverity.info
      : SyzygyErrorSeverity.error;

  @override
  Object get underlyingError => error;
}
