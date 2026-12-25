import '../contracts/ai_error.dart';

/// Maps a non-2xx response to an [AIError]. [body] is the decoded JSON, or
/// null when it was not JSON.
AIError httpError(
  int status,
  Map<String, String> headers,
  Object? body, {
  required String Function(Object? error) errorMessage,
  DateTime? now,
}) {
  final error = body is Map ? body['error'] : null;
  final String code;
  if (status == 401) {
    code = AIErrorCode.authentication;
  } else if (status == 403) {
    code = AIErrorCode.permissionDenied;
  } else if (status == 404) {
    code = AIErrorCode.notFound;
  } else if (status == 408) {
    code = AIErrorCode.timeout;
  } else if (status == 429) {
    code = AIErrorCode.rateLimited;
  } else if (status >= 400 && status < 500) {
    code = error is Map && error['code'] == 'context_length_exceeded'
        ? AIErrorCode.contextLengthExceeded
        : AIErrorCode.invalidRequest;
  } else {
    code = AIErrorCode.provider;
  }
  final detail = status >= 300 && status < 400
      ? 'redirects are not followed'
      : error == null
          ? null
          : errorMessage(error);
  return AIError(
    code,
    'HTTP $status${detail == null ? '' : ': $detail'}',
    status: status,
    retryAfterMs: retryAfterMs(headers['retry-after'], now: now),
  );
}

/// Parses `Retry-After`: seconds or an HTTP date.
int? retryAfterMs(String? value, {DateTime? now}) {
  if (value == null) return null;
  final text = value.trim();
  final seconds = int.tryParse(text);
  if (seconds != null) return seconds < 0 ? 0 : seconds * 1000;
  final date = _httpDate(text);
  if (date == null) return null;
  final wait = date.difference((now ?? DateTime.now()).toUtc()).inMilliseconds;
  return wait < 0 ? 0 : wait;
}

const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// The three HTTP date formats. `dart:io`'s parser is not available on web.
DateTime? _httpDate(String text) {
  // Sun, 06 Nov 1994 08:49:37 GMT and Sunday, 06-Nov-94 08:49:37 GMT
  var m = RegExp(r'^\w+, (\d\d)[ -](\w{3})[ -](\d{2,4}) '
          r'(\d\d):(\d\d):(\d\d) GMT$')
      .firstMatch(text);
  if (m != null) {
    var year = int.parse(m[3]!);
    if (year < 100) year += year < 70 ? 2000 : 1900;
    return _utc(year, m[2]!, m[1]!, m[4]!, m[5]!, m[6]!);
  }
  // Sun Nov  6 08:49:37 1994
  m = RegExp(r'^\w{3} (\w{3}) +(\d{1,2}) (\d\d):(\d\d):(\d\d) (\d{4})$')
      .firstMatch(text);
  if (m != null) {
    return _utc(int.parse(m[6]!), m[1]!, m[2]!, m[3]!, m[4]!, m[5]!);
  }
  return null;
}

DateTime? _utc(
    int year, String month, String day, String h, String min, String s) {
  final index = _months.indexOf(month);
  if (index < 0) return null;
  return DateTime.utc(year, index + 1, int.parse(day), int.parse(h),
      int.parse(min), int.parse(s));
}
