import 'dart:io';

import '../contracts/ai_error.dart';
import 'transport.dart';

/// The `dart:io` transport. Each request has its own client, so closing it
/// always closes the connection.
AITransport createDefaultTransport() => _IoTransport();

class _IoTransport implements AITransport {
  @override
  Future<AITransportResponse> send(AITransportRequest request) async {
    final client = HttpClient();
    // Loopback traffic never goes through a proxy from the environment.
    const loopback = {'localhost', '127.0.0.1', '::1'};
    if (loopback.contains(request.url.host)) client.findProxy = (_) => 'DIRECT';

    var aborted = false;
    request.abort.then((_) {
      aborted = true;
      client.close(force: true);
    });

    try {
      final outgoing = await client.postUrl(request.url);
      if (aborted) {
        outgoing.abort();
        throw const AIError(AIErrorCode.cancelled, 'Cancelled');
      }
      outgoing.followRedirects = false;
      request.headers.forEach(outgoing.headers.set);
      outgoing.contentLength = request.body.length;
      outgoing.add(request.body);
      final response = await outgoing.close();

      final headers = <String, String>{};
      response.headers.forEach((name, values) {
        headers[name.toLowerCase()] = values.join(', ');
      });
      return AITransportResponse(
        status: response.statusCode,
        headers: headers,
        body: _body(response, client),
      );
    } catch (_) {
      client.close(force: true);
      rethrow;
    }
  }

  static Stream<List<int>> _body(
      HttpClientResponse response, HttpClient client) async* {
    try {
      yield* response;
    } finally {
      client.close(force: true);
    }
  }
}
