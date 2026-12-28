import 'dart:async';

import '../contracts/llm/llm_provider.dart';
import '../contracts/llm/llm_request.dart';
import '../contracts/llm/llm_response.dart';
import '../contracts/llm/llm_stream_event.dart';
import 'default_transport_stub.dart'
    if (dart.library.io) 'default_transport_io.dart';
import 'http_errors.dart';
import 'http_llm_engine.dart';
import 'transport.dart';

/// The POST request to send for an [LLMRequest].
class CustomHttpRequest {
  const CustomHttpRequest({
    required this.url,
    this.headers = const {},
    required this.body,
  });

  /// https, or http to this machine only.
  final String url;

  /// `content-type` is `application/json` unless given here.
  final Map<String, String> headers;
  final String body;
}

/// What a [CustomLLMProvider] needs to know about a server.
class CustomLLMSpec {
  const CustomLLMSpec({
    required this.buildRequest,
    required this.readResponse,
    required this.newStreamReader,
  });

  /// Builds the request. [stream] says which of the two calls it is for.
  final FutureOr<CustomHttpRequest> Function(LLMRequest request,
      {required bool stream}) buildRequest;

  /// Reads a whole 2xx reply.
  final LLMResponse Function(String body) readResponse;

  /// Returns the line reader of one stream, so it can collect the reply.
  ///
  /// The reader gets each non-empty line and returns its events. It must end
  /// with a [StreamDone]; a body that ends without one fails with
  /// `stream_interrupted`.
  final List<LLMStreamEvent> Function(String line) Function() newStreamReader;
}

/// A provider for any other server, described by a [CustomLLMSpec].
///
/// The library does the transport, the https rule, timeouts, cancellation and
/// HTTP error mapping. It makes no retries, follows no redirects and logs
/// nothing. Errors other than `AIError` thrown by the spec are reported as
/// `invalid_request` when building and `invalid_response` when reading.
class CustomLLMProvider implements LLMProvider {
  CustomLLMProvider(
    this.spec, {
    this.timeoutMs = 60000,
    AITransport? transport,
  }) : transport = transport ?? createDefaultTransport();

  final CustomLLMSpec spec;

  /// Limits the whole call for [complete], and each wait for data for [stream].
  final int timeoutMs;
  final AITransport transport;

  late final HttpLLMEngine _engine = HttpLLMEngine(
    transport: transport,
    timeoutMs: timeoutMs,
    prepare: (request, stream) async {
      final built = await spec.buildRequest(request, stream: stream);
      return PreparedRequest(
        url: built.url,
        headers: {
          'content-type': 'application/json',
          for (final e in built.headers.entries) e.key.toLowerCase(): e.value,
        },
        body: built.body,
        secrets: headerSecrets(built.headers.values),
      );
    },
    readResponse: (body, _) => spec.readResponse(body),
    newReader: () {
      final read = spec.newStreamReader();
      return (line, _) => read(line);
    },
    httpError: (status, headers, body, errorMessage) =>
        httpError(status, headers, body, errorMessage: errorMessage),
  );

  @override
  Future<LLMResponse> complete(LLMRequest request) => _engine.complete(request);

  @override
  Stream<LLMStreamEvent> stream(LLMRequest request) => _engine.stream(request);
}
