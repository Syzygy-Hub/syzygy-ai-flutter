import 'dart:async';
import 'dart:convert';

import '../contracts/ai_error.dart';
import '../contracts/llm/llm_provider.dart';
import '../contracts/llm/llm_request.dart';
import '../contracts/llm/llm_response.dart';
import '../contracts/llm/llm_stream_event.dart';
import 'default_transport_stub.dart'
    if (dart.library.io) 'default_transport_io.dart';
import 'http_errors.dart';
import 'http_llm_engine.dart' show checkNoUserInfo, trimTrailingSlashes;
import 'openai_stream_assembler.dart';
import 'openai_wire.dart';
import 'transport.dart';

/// Returns the API key, or null when there is none. Called for every request.
typedef ApiKeySupplier = Future<String?> Function();

const _maxErrorBodyBytes = 64 * 1024;

/// A provider for any server with an OpenAI-style `/chat/completions` endpoint.
///
/// Never ship a provider key inside an app. Point [baseUrl] at your own server.
///
/// It makes no retries and logs nothing. [timeoutMs] (or the request's) limits
/// the whole call for [complete]; for [stream] it limits each wait for data.
/// Zero or less means no limit.
class OpenAICompatibleProvider implements LLMProvider {
  OpenAICompatibleProvider({
    required this.baseUrl,
    this.apiKey,
    this.headers = const {},
    this.providerName = 'openai-compatible',
    this.timeoutMs = 60000,
    this.maxTokensField = 'max_tokens',
    this.includeUsageInStream = true,
    this.allowInsecureHttp = false,
    AITransport? transport,
  }) : transport = transport ?? createDefaultTransport();

  /// Includes `/v1`.
  final String baseUrl;
  final ApiKeySupplier? apiKey;

  /// Extra headers sent with every request.
  final Map<String, String> headers;
  final String providerName;
  final int timeoutMs;
  final String maxTokensField;
  final bool includeUsageInStream;

  /// Allows plain http to hosts other than this machine.
  final bool allowInsecureHttp;
  final AITransport transport;

  @override
  Future<LLMResponse> complete(LLMRequest request) async {
    final abort = Completer<void>();
    final result = Completer<LLMResponse>();
    final secrets = <String>[];
    void fail(Object error, [StackTrace? stack]) {
      if (!result.isCompleted) result.completeError(error, stack);
    }

    final unlink = request.cancellationToken?.onCancel(() => fail(_cancelled));
    final limit = request.timeoutMs ?? timeoutMs;
    final timer = limit <= 0
        ? null
        : Timer(Duration(milliseconds: limit), () => fail(_timedOut));

    if (!result.isCompleted) {
      _complete(request, abort, secrets).then(
        (response) {
          if (!result.isCompleted) result.complete(response);
        },
        onError: fail,
      );
    }
    try {
      return await result.future;
    } finally {
      timer?.cancel();
      unlink?.call();
      abort.complete();
    }
  }

  Future<LLMResponse> _complete(
    LLMRequest request,
    Completer<void> abort,
    List<String> secrets,
  ) async {
    final response = await _send(request, abort, secrets, stream: false);
    final List<int> bytes;
    try {
      bytes = await response.body.expand((chunk) => chunk).toList();
    } catch (e) {
      throw _wrap(e);
    }
    final Object? json;
    try {
      json = jsonDecode(utf8.decode(bytes));
    } on FormatException catch (e) {
      throw AIError(AIErrorCode.invalidResponse, 'The response is not JSON',
          status: response.status, cause: e);
    }
    if (json is Map && json['error'] != null && json['choices'] == null) {
      throw AIError(AIErrorCode.provider, _errorMessage(json['error'], secrets),
          status: response.status);
    }
    return responseFrom(json, providerName: providerName);
  }

  @override
  Stream<LLMStreamEvent> stream(LLMRequest request) {
    final abort = Completer<void>();
    final secrets = <String>[];
    late final StreamController<LLMStreamEvent> controller;
    late final StreamAssembler assembler;
    StreamSubscription<String>? subscription;
    void Function()? unlink;
    Timer? timer;
    var finished = false;

    void release() {
      finished = true;
      timer?.cancel();
      unlink?.call();
      if (!abort.isCompleted) abort.complete();
      // Not awaited: the connection is already being closed.
      subscription?.cancel();
    }

    void fail(Object error) {
      if (finished) return;
      release();
      controller.addError(_wrap(error));
      controller.close();
    }

    void finish({Object? cause}) {
      if (finished) return;
      try {
        assembler.close(cause: cause);
      } catch (e) {
        fail(e);
        return;
      }
      release();
      controller.close();
    }

    void restartTimer() {
      timer?.cancel();
      final limit = request.timeoutMs ?? timeoutMs;
      if (limit <= 0 || finished) return;
      timer = Timer(Duration(milliseconds: limit), () {
        // Waiting for `[DONE]` after the finish reason is not a failure.
        assembler.isComplete ? finish() : fail(_timedOut);
      });
    }

    Future<void> start() async {
      assembler = StreamAssembler(
        providerName: providerName,
        emit: (event) {
          if (!finished) controller.add(event);
        },
        errorMessage: (error) => _errorMessage(error, secrets),
      );
      unlink = request.cancellationToken?.onCancel(() => fail(_cancelled));
      if (finished) return;
      restartTimer();
      try {
        final response = await _send(request, abort, secrets, stream: true);
        if (finished) {
          unawaited(response.body.listen(null).cancel());
          return;
        }
        restartTimer();
        subscription = response.body
            .transform(const Utf8Decoder(allowMalformed: true))
            .listen(
          (text) {
            if (finished) return;
            restartTimer();
            try {
              assembler.add(text);
            } catch (e) {
              fail(e);
              return;
            }
            if (assembler.sawDone) finish();
          },
          onError: (Object e) {
            // A dropped connection after the finish reason loses nothing.
            assembler.isComplete ? finish() : finish(cause: e);
          },
          onDone: finish,
        );
        if (controller.isPaused) {
          timer?.cancel();
          subscription?.pause();
        }
      } catch (e) {
        fail(e);
      }
    }

    controller = StreamController<LLMStreamEvent>(
      onListen: () => unawaited(start()),
      onPause: () {
        // A slow consumer must not count as a silent server.
        if (subscription == null) return;
        timer?.cancel();
        subscription?.pause();
      },
      onResume: () {
        if (subscription == null) return;
        restartTimer();
        subscription?.resume();
      },
      onCancel: () {
        if (!finished) release();
      },
    );
    return controller.stream;
  }

  /// Sends the request and returns a 2xx response, or throws [AIError].
  Future<AITransportResponse> _send(
    LLMRequest request,
    Completer<void> abort,
    List<String> secrets, {
    required bool stream,
  }) async {
    final url = _endpoint();
    final List<int> body;
    try {
      body = utf8.encode(jsonEncode(requestBody(
        request,
        maxTokensField: maxTokensField,
        stream: stream,
        includeUsageInStream: includeUsageInStream,
      )));
    } on AIError {
      rethrow;
    } catch (e) {
      throw AIError(AIErrorCode.invalidRequest, 'The request cannot be encoded',
          cause: e);
    }

    final String? key;
    try {
      key = await apiKey?.call();
    } on AIError {
      rethrow;
    } catch (e) {
      throw AIError(AIErrorCode.authentication, 'Could not get the API key',
          cause: e);
    }

    final all = <String, String>{
      'content-type': 'application/json',
      'accept': stream ? 'text/event-stream' : 'application/json',
      for (final e in headers.entries) e.key.toLowerCase(): e.value,
      if (key != null && key.isNotEmpty) 'authorization': 'Bearer $key',
    };
    // Checked here because a transport's own error could quote the value.
    for (final value in all.values) {
      if (value.codeUnits.any((c) => (c < 0x20 && c != 0x09) || c >= 0x7F)) {
        throw const AIError(AIErrorCode.invalidRequest,
            'A header value contains a character that is not allowed');
      }
    }
    if (key != null && key.isNotEmpty) secrets.add(key);
    for (final value in headers.values) {
      secrets.add(value);
      // Also the token alone, without its scheme.
      final space = value.indexOf(' ');
      if (space >= 0) secrets.add(value.substring(space + 1));
    }

    // Cancelled or timed out while waiting for the key: send nothing.
    if (abort.isCompleted) throw _cancelled;

    final AITransportResponse response;
    try {
      response = await transport.send(AITransportRequest(
        url: url,
        headers: all,
        body: body,
        abort: abort.future,
      ));
    } catch (e) {
      throw _wrap(e);
    }
    if (response.status >= 200 && response.status < 300) return response;

    Object? json;
    try {
      final bytes = <int>[];
      await for (final chunk in response.body) {
        bytes.addAll(chunk);
        if (bytes.length > _maxErrorBodyBytes) break;
      }
      json = jsonDecode(utf8.decode(bytes));
    } catch (_) {
      // The status alone is enough to report the error.
    }
    throw httpError(
      response.status,
      response.headers,
      json,
      errorMessage: (error) => _errorMessage(error, secrets),
    );
  }

  Uri _endpoint() {
    checkNoUserInfo(baseUrl);
    final trimmed = trimTrailingSlashes(baseUrl);
    final url = Uri.tryParse('$trimmed/chat/completions');
    // The base is checked too: trimming `http://` would invent a host.
    if (url == null ||
        (Uri.tryParse(baseUrl)?.host ?? '').isEmpty ||
        (url.scheme != 'https' && url.scheme != 'http')) {
      throw const AIError(
          AIErrorCode.invalidRequest, 'baseUrl is not an http(s) URL');
    }
    const loopback = {'localhost', '127.0.0.1', '::1'};
    if (url.scheme == 'http' &&
        !allowInsecureHttp &&
        !loopback.contains(url.host)) {
      throw const AIError(AIErrorCode.invalidRequest,
          'Plain http is only allowed for this machine; use https');
    }
    return url;
  }

  static String _errorMessage(Object? error, List<String> secrets) {
    final raw = error is Map ? error['message'] : error;
    var message = raw is String ? raw : 'The provider reported an error';
    // Longest first, so a secret containing another is removed whole.
    final ordered = secrets.where((s) => s.length >= 4).toList()
      ..sort((a, b) => b.length - a.length);
    for (final secret in ordered) {
      message = message.replaceAll(secret, '[redacted]');
    }
    return message.length > 500 ? message.substring(0, 500) : message;
  }

  static const _cancelled = AIError(AIErrorCode.cancelled, 'Cancelled');
  static const _timedOut =
      AIError(AIErrorCode.timeout, 'The request timed out');

  static AIError _wrap(Object error) {
    if (error is AIError) return error;
    if (error is TimeoutException) {
      return AIError(AIErrorCode.timeout, 'The request timed out',
          cause: error);
    }
    return AIError(AIErrorCode.network, 'The network request failed',
        cause: error);
  }
}
