import 'dart:async';
import 'dart:convert';

import 'package:syzygy_ai_flutter/syzygy_ai_flutter.dart';

/// Answers from a function, with no network.
class FakeTransport implements AITransport {
  FakeTransport(this.answer);

  /// A transport that always replies with [body], cut into small pieces.
  FakeTransport.reply(String body,
      {int status = 200, Map<String, String> headers = const {}})
      : answer = ((_) => response(body, status: status, headers: headers));

  final FutureOr<AITransportResponse> Function(AITransportRequest) answer;
  final List<AITransportRequest> requests = [];
  bool aborted = false;

  Map<String, dynamic> get json =>
      jsonDecode(utf8.decode(requests.single.body)) as Map<String, dynamic>;

  @override
  Future<AITransportResponse> send(AITransportRequest request) async {
    requests.add(request);
    unawaited(request.abort.then((_) => aborted = true));
    return answer(request);
  }

  static AITransportResponse response(String body,
      {int status = 200, Map<String, String> headers = const {}}) {
    final bytes = utf8.encode(body);
    return AITransportResponse(
      status: status,
      headers: headers,
      body: Stream.fromIterable([
        for (var i = 0; i < bytes.length; i += 7)
          bytes.sublist(i, i + 7 > bytes.length ? bytes.length : i + 7),
      ]),
    );
  }
}

/// SSE text with one event for each object.
String sseEvents(List<Map<String, Object?>> events) => [
      for (final e in events)
        'event: ${e['type']}\r\ndata: ${jsonEncode(e)}\r\n\r\n',
    ].join();

/// The [AIError] that [action] fails with.
Future<AIError> errorOf(Future<Object?> Function() action) async {
  try {
    await action();
  } on AIError catch (e) {
    return e;
  }
  throw StateError('Expected an AIError');
}
