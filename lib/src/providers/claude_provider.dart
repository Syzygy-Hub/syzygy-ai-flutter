import 'dart:async';
import 'dart:convert';

import '../contracts/ai_error.dart';
import '../contracts/llm/llm_provider.dart';
import '../contracts/llm/llm_request.dart';
import '../contracts/llm/llm_response.dart';
import '../contracts/llm/llm_stream_event.dart';
import 'claude_wire.dart';
import 'default_transport_stub.dart'
    if (dart.library.io) 'default_transport_io.dart';
import 'http_llm_engine.dart';
import 'openai_compatible_provider.dart' show ApiKeySupplier;
import 'transport.dart';

/// A provider for the Claude Messages API, API version `2026-10-21`.
///
/// Never ship a provider key inside an app. Point [baseUrl] at your own server.
///
/// `LLMRequest.temperature` and `topP` are not sent, because this API version
/// rejects them. Files are not supported, and thinking parts are not sent back.
/// `maxTokens` defaults to 16000.
///
/// It makes no retries and logs nothing. [timeoutMs] (or the request's) limits
/// the whole call for [complete]; for [stream] it limits each wait for data.
class ClaudeProvider implements LLMProvider {
  ClaudeProvider({
    this.apiKey,
    this.baseUrl = 'https://api.anthropic.com',
    this.headers = const {},
    this.providerName = 'claude',
    this.timeoutMs = 60000,
    AITransport? transport,
  }) : transport = transport ?? createDefaultTransport();

  /// Without `/v1`.
  final String baseUrl;

  /// Sent as `x-api-key`.
  final ApiKeySupplier? apiKey;

  /// Extra headers sent with every request. An `x-api-key` here is ignored.
  final Map<String, String> headers;
  final String providerName;
  final int timeoutMs;
  final AITransport transport;

  late final HttpLLMEngine _engine = HttpLLMEngine(
    transport: transport,
    timeoutMs: timeoutMs,
    prepare: _prepare,
    readResponse: (body, errorMessage) =>
        claudeResponse(body, errorMessage, providerName: providerName),
    newReader: () => ClaudeStreamReader(providerName: providerName).read,
    httpError: claudeHttpError,
  );

  @override
  Future<LLMResponse> complete(LLMRequest request) => _engine.complete(request);

  @override
  Stream<LLMStreamEvent> stream(LLMRequest request) => _engine.stream(request);

  Future<PreparedRequest> _prepare(LLMRequest request, bool stream) async {
    // Trimming `http://` would invent a host, so the base is checked first.
    if ((Uri.tryParse(baseUrl)?.host ?? '').isEmpty) {
      throw const AIError(
          AIErrorCode.invalidRequest, 'baseUrl is not an http(s) URL');
    }
    final body = jsonEncode(claudeRequestBody(request, stream: stream));
    final String? key;
    try {
      key = await apiKey?.call();
    } on AIError {
      rethrow;
    } catch (e) {
      throw AIError(AIErrorCode.authentication, 'Could not get the API key',
          cause: e);
    }
    final trimmed = baseUrl.endsWith('/')
        ? baseUrl.substring(0, baseUrl.length - 1)
        : baseUrl;
    return PreparedRequest(
      url: '$trimmed/v1/messages',
      headers: {
        'content-type': 'application/json',
        'anthropic-version': '2026-10-21',
        // The key comes from [apiKey] only.
        for (final e in headers.entries)
          if (e.key.toLowerCase() != 'x-api-key') e.key.toLowerCase(): e.value,
        if (key != null && key.isNotEmpty) 'x-api-key': key,
      },
      body: body,
      secrets: [
        if (key != null) key,
        ...headerSecrets(headers.values),
      ],
    );
  }
}
