/// An HTTP POST made by a provider.
class AITransportRequest {
  const AITransportRequest({
    required this.url,
    required this.headers,
    required this.body,
    required this.abort,
  });

  final Uri url;

  /// Header names are lower case.
  final Map<String, String> headers;
  final List<int> body;

  /// Completes when the provider is finished with the request, including when
  /// it was cancelled or timed out. The transport must then close the
  /// connection.
  final Future<void> abort;
}

class AITransportResponse {
  const AITransportResponse({
    required this.status,
    required this.headers,
    required this.body,
  });

  final int status;

  /// Header names must be lower case.
  final Map<String, String> headers;

  /// The body as it arrives. Cancelling the subscription must close the
  /// connection.
  final Stream<List<int>> body;
}

/// Sends a provider's HTTP requests.
///
/// The built-in transport uses `dart:io`. It is not available on the web, so
/// web apps must supply their own. A transport must not follow redirects,
/// because that could send the API key to another server.
abstract interface class AITransport {
  Future<AITransportResponse> send(AITransportRequest request);
}
