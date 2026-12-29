/// The transport work shared by the Claude and custom providers. Not exported.
library;

import 'dart:async';
import 'dart:convert';

import '../contracts/ai_error.dart';
import '../contracts/llm/llm_request.dart';
import '../contracts/llm/llm_response.dart';
import '../contracts/llm/llm_stream_event.dart';
import 'transport.dart';

const _maxErrorBodyBytes = 64 * 1024;

const _cancelled = AIError(AIErrorCode.cancelled, 'Cancelled');
const _timedOut = AIError(AIErrorCode.timeout, 'The request timed out');

final _userInfo = RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://[^/?#]*@');

/// Refuses `user@host`. The message does not quote [url].
void checkNoUserInfo(String url) {
  if (_userInfo.hasMatch(url)) {
    throw const AIError(AIErrorCode.invalidRequest,
        'The URL must not contain a user name or password');
  }
}

/// [url] without any slashes at its end.
String trimTrailingSlashes(String url) {
  var end = url.length;
  while (end > 0 && url.codeUnitAt(end - 1) == 0x2F) {
    end--;
  }
  return url.substring(0, end);
}

/// A request ready to send.
class PreparedRequest {
  const PreparedRequest({
    required this.url,
    required this.headers,
    required this.body,
    this.secrets = const [],
  });

  final String url;

  /// Header names are lower case.
  final Map<String, String> headers;
  final String body;

  /// Removed from the server's error messages.
  final List<String> secrets;
}

/// Removes secrets from a server's error message.
typedef ErrorMessage = String Function(Object? error);

/// Turns one stream line, which may be blank, into events.
typedef LineReader = List<LLMStreamEvent> Function(
    String line, ErrorMessage errorMessage);

class HttpLLMEngine {
  const HttpLLMEngine({
    required this.transport,
    required this.timeoutMs,
    required this.prepare,
    required this.readResponse,
    required this.newReader,
    required this.httpError,
    this.allowInsecureHttp = false,
  });

  /// Allows plain http to hosts other than this machine.
  final bool allowInsecureHttp;

  final AITransport transport;
  final int timeoutMs;
  final FutureOr<PreparedRequest> Function(LLMRequest request, bool stream)
      prepare;
  final LLMResponse Function(
      LLMRequest request, String body, ErrorMessage errorMessage) readResponse;

  /// A new reader for each stream, so it may keep state.
  final LineReader Function(LLMRequest request) newReader;

  /// Maps a non-2xx response. [body] is the decoded JSON, or null.
  final AIError Function(int status, Map<String, String> headers, Object? body,
      ErrorMessage errorMessage) httpError;

  Future<LLMResponse> complete(LLMRequest request) async {
    final abort = Completer<void>();
    final result = Completer<LLMResponse>();
    void fail(Object error, [StackTrace? stack]) {
      if (!result.isCompleted) result.completeError(error, stack);
    }

    final unlink = request.cancellationToken?.onCancel(() => fail(_cancelled));
    final limit = request.timeoutMs ?? timeoutMs;
    final timer = limit <= 0
        ? null
        : Timer(Duration(milliseconds: limit), () => fail(_timedOut));

    if (!result.isCompleted) {
      _complete(request, abort).then(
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
      LLMRequest request, Completer<void> abort) async {
    final (response, errorMessage) = await _send(request, abort, false);
    final String text;
    try {
      final bytes = await response.body.expand((chunk) => chunk).toList();
      text = utf8.decode(bytes, allowMalformed: true);
    } catch (e) {
      throw _wrap(e);
    }
    try {
      return readResponse(request, text, errorMessage);
    } on AIError {
      rethrow;
    } catch (_) {
      // No cause: a parse error quotes the body.
      throw AIError(
          AIErrorCode.invalidResponse, 'The response could not be read',
          status: response.status);
    }
  }

  Stream<LLMStreamEvent> stream(LLMRequest request) {
    final abort = Completer<void>();
    late final StreamController<LLMStreamEvent> controller;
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

    void restartTimer() {
      timer?.cancel();
      final limit = request.timeoutMs ?? timeoutMs;
      if (limit <= 0 || finished) return;
      timer = Timer(Duration(milliseconds: limit), () => fail(_timedOut));
    }

    Future<void> start() async {
      unlink = request.cancellationToken?.onCancel(() => fail(_cancelled));
      if (finished) return;
      restartTimer();
      try {
        final (response, errorMessage) = await _send(request, abort, true);
        if (finished) {
          unawaited(response.body.listen(null).cancel());
          return;
        }
        restartTimer();
        final read = newReader(request);
        var afterReturn = false;
        final buffer = StringBuffer();

        void handle(String line) {
          if (finished) return;
          final List<LLMStreamEvent> events;
          try {
            events = read(line, errorMessage);
          } on AIError catch (e) {
            fail(e);
            return;
          } catch (_) {
            fail(const AIError(
                AIErrorCode.invalidResponse, 'Unreadable stream data'));
            return;
          }
          for (final event in events) {
            if (finished) return;
            controller.add(event);
            if (event is StreamDone) {
              release();
              controller.close();
            }
          }
        }

        void end([Object? cause]) {
          if (finished) return;
          // The last line may lack its newline; a truncated one is dropped.
          final rest = buffer.toString();
          buffer.clear();
          if (rest.isNotEmpty) {
            try {
              for (final event in read(rest, errorMessage)) {
                if (finished) return;
                controller.add(event);
                if (event is StreamDone) {
                  release();
                  controller.close();
                }
              }
            } on AIError catch (e) {
              if (e.code != AIErrorCode.invalidResponse) return fail(e);
            } catch (_) {}
          }
          fail(AIError(AIErrorCode.streamInterrupted,
              'The stream ended before the response was complete',
              cause: cause));
        }

        subscription = response.body
            .transform(const Utf8Decoder(allowMalformed: true))
            .listen(
          (text) {
            if (finished) return;
            restartTimer();
            var start = 0;
            for (var i = 0; i < text.length && !finished; i++) {
              final unit = text.codeUnitAt(i);
              // The "\n" of a "\r\n" ends no second line.
              final secondHalf = afterReturn && unit == 0x0A;
              afterReturn = unit == 0x0D;
              if (secondHalf) {
                start = i + 1;
                continue;
              }
              if (unit != 0x0A && unit != 0x0D) continue;
              buffer.write(text.substring(start, i));
              start = i + 1;
              final line = buffer.toString();
              buffer.clear();
              handle(line);
            }
            if (!finished) buffer.write(text.substring(start));
          },
          onError: (Object e) => end(e),
          onDone: end,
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
  Future<(AITransportResponse, ErrorMessage)> _send(
      LLMRequest request, Completer<void> abort, bool stream) async {
    final PreparedRequest prepared;
    final List<int> body;
    try {
      prepared = await prepare(request, stream);
      body = utf8.encode(prepared.body);
    } on AIError {
      rethrow;
    } catch (e) {
      throw AIError(AIErrorCode.invalidRequest, 'The request cannot be built',
          cause: e);
    }
    final url = _checkedUrl(prepared.url);

    // Checked here because a transport's own error could quote the value.
    for (final value in prepared.headers.values) {
      if (value.codeUnits.any((c) => (c < 0x20 && c != 0x09) || c >= 0x7F)) {
        throw const AIError(AIErrorCode.invalidRequest,
            'A header value contains a character that is not allowed');
      }
    }
    String errorMessage(Object? error) => _redact(error, prepared.secrets);

    // Cancelled or timed out while preparing: send nothing.
    if (abort.isCompleted) throw _cancelled;

    final AITransportResponse response;
    try {
      response = await transport.send(AITransportRequest(
        url: url,
        headers: prepared.headers,
        body: body,
        abort: abort.future,
      ));
    } catch (e) {
      throw _wrap(e);
    }
    if (response.status >= 200 && response.status < 300) {
      return (response, errorMessage);
    }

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
    throw httpError(response.status, response.headers, json, errorMessage);
  }

  /// https, or http to this machine only unless [allowInsecureHttp].
  Uri _checkedUrl(String text) {
    checkNoUserInfo(text);
    final url = Uri.tryParse(text);
    if (url == null ||
        url.host.isEmpty ||
        (url.scheme != 'https' && url.scheme != 'http')) {
      throw const AIError(
          AIErrorCode.invalidRequest, 'The URL is not an http(s) URL');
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

  static String _redact(Object? error, List<String> secrets) {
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

/// The header values to redact, each also without its scheme.
List<String> headerSecrets(Iterable<String> values) => [
      for (final value in values) ...[
        value,
        if (value.contains(' ')) value.substring(value.indexOf(' ') + 1),
      ],
    ];
