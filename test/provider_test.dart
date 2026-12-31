import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:syzygy_ai_flutter/syzygy_ai_flutter.dart';
import 'package:test/test.dart';

import 'support/fake_server.dart';

Matcher failsWith(String code) =>
    throwsA(isA<AIError>().having((e) => e.code, 'code', code));

LLMRequest _request({int? timeoutMs, AICancellationToken? token}) => LLMRequest(
      model: 'm',
      messages: [LLMMessage.fromText(MessageRole.user, 'hi')],
      timeoutMs: timeoutMs,
      cancellationToken: token,
    );

/// A raw server that sends [head] and then holds the connection open, so that
/// the test can see the client closing it.
class _Hanging {
  _Hanging._(this.server);

  final ServerSocket server;
  final Completer<void> received = Completer<void>();
  final Completer<void> closed = Completer<void>();

  String get baseUrl => 'http://127.0.0.1:${server.port}/v1';

  static Future<_Hanging> start(String head) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final hanging = _Hanging._(server);
    server.listen((socket) {
      void gone() {
        if (!hanging.closed.isCompleted) hanging.closed.complete();
        socket.destroy();
      }

      socket.listen(
        (_) {
          if (hanging.received.isCompleted) return;
          hanging.received.complete();
          socket.write(head);
        },
        onDone: gone,
        onError: (Object _) => gone(),
      );
      socket.done.catchError((Object _) => gone());
    });
    addTearDown(server.close);
    return hanging;
  }

  Future<void> expectClosed() =>
      closed.future.timeout(const Duration(seconds: 5));
}

String _chunked(String body) => 'HTTP/1.1 200 OK\r\n'
    'content-type: text/event-stream\r\n'
    'transfer-encoding: chunked\r\n\r\n'
    '${utf8.encode(body).length.toRadixString(16)}\r\n$body\r\n';

void main() {
  Future<FakeServer> serve(
      FutureOr<void> Function(Received, HttpResponse) handler) async {
    final server = await FakeServer.start(handler);
    addTearDown(server.close);
    return server;
  }

  group('request', () {
    test('sends every option, the key and extra headers', () async {
      final server = await serve((_, res) => reply(res, chatCompletion()));
      var reads = 0;
      final provider = OpenAICompatibleProvider(
        baseUrl: '${server.baseUrl}/',
        apiKey: () async => 'key-${++reads}',
        headers: {'X-App': 'demo', 'Authorization': 'Bearer other'},
        maxTokensField: 'max_completion_tokens',
      );
      final request = LLMRequest(
        model: 'm',
        messages: [
          LLMMessage.fromText(MessageRole.system, 's'),
          LLMMessage.fromText(MessageRole.user, 'u'),
        ],
        temperature: 0.5,
        topP: 0.9,
        maxTokens: 5,
        stopSequences: ['x'],
        tools: [
          ToolDefinition(
            name: 'add',
            description: 'Adds',
            inputSchema:
                JsonObject.from({'type': 'object', 'maxItems': 2}).value,
          ),
        ],
        toolChoice: const ToolChoice.required(),
        responseFormat: ResponseFormat.jsonSchema(
          name: 'n',
          schema: JsonObject.from({'type': 'object'}).value,
          strict: true,
        ),
      );
      await provider.complete(request);
      await provider.complete(request);

      final sent = server.requests.first;
      expect(sent.method, 'POST');
      expect(sent.path, '/v1/chat/completions');
      expect(sent.headers.value('authorization'), 'Bearer key-1');
      expect(
          server.requests.last.headers.value('authorization'), 'Bearer key-2');
      expect(sent.headers.value('x-app'), 'demo');
      expect(sent.body, contains('"maxItems":2}'));
      expect(sent.json, {
        'model': 'm',
        'messages': [
          {'role': 'system', 'content': 's'},
          {'role': 'user', 'content': 'u'},
        ],
        'temperature': 0.5,
        'top_p': 0.9,
        'stop': ['x'],
        'max_completion_tokens': 5,
        'tools': [
          {
            'type': 'function',
            'function': {
              'name': 'add',
              'description': 'Adds',
              'parameters': {'type': 'object', 'maxItems': 2},
            },
          },
        ],
        'tool_choice': 'required',
        'response_format': {
          'type': 'json_schema',
          'json_schema': {
            'name': 'n',
            'schema': {'type': 'object'},
            'strict': true,
          },
        },
      });
    });

    test('omits empty options; an empty key sends no header', () async {
      final server = await serve((_, res) => reply(res, chatCompletion()));
      await OpenAICompatibleProvider(
              baseUrl: server.baseUrl, apiKey: () async => '')
          .complete(const LLMRequest(
              model: 'm', messages: [], responseFormat: ResponseFormat.text()));
      expect(server.requests.single.json.keys, ['model', 'messages']);
      expect(server.requests.single.headers.value('authorization'), isNull);
    });

    test('without a key a caller Authorization header is kept', () async {
      final server = await serve((_, res) => reply(res, chatCompletion()));
      await OpenAICompatibleProvider(
        baseUrl: server.baseUrl,
        apiKey: () async => null,
        headers: {'Authorization': 'Bearer user'},
      ).complete(_request());
      expect(
          server.requests.single.headers.value('authorization'), 'Bearer user');
    });

    test('invalid arguments are sent as {}, a file without a name omits it',
        () async {
      final server = await serve((_, res) => reply(res, chatCompletion()));
      await OpenAICompatibleProvider(baseUrl: server.baseUrl)
          .complete(const LLMRequest(model: 'm', messages: [
        LLMMessage(role: MessageRole.user, parts: [
          FilePart('QUJD', mimeType: 'text/plain'),
        ]),
        LLMMessage(role: MessageRole.assistant, toolCalls: [
          ToolCall(
              id: 'c', name: 'n', arguments: {}, invalidArguments: '{oops'),
        ]),
      ]));
      final messages = server.requests.single.json['messages'] as List;
      expect(messages[0]['content'][0]['file'],
          {'file_data': 'data:text/plain;base64,QUJD'});
      expect(messages[1]['tool_calls'][0]['function']['arguments'], '{}');
    });

    test('allowInsecureHttp and bad URLs', () async {
      for (final url in ['ftp://127.0.0.1/v1', 'nonsense', 'http://', '']) {
        await expectLater(
            OpenAICompatibleProvider(baseUrl: url, allowInsecureHttp: true)
                .complete(_request()),
            failsWith(AIErrorCode.invalidRequest));
      }
      // Userinfo must not pass for a loopback host.
      await expectLater(
          OpenAICompatibleProvider(baseUrl: 'http://localhost@example.com/v1')
              .complete(_request()),
          failsWith(AIErrorCode.invalidRequest));
    });

    test('a key with a line break is rejected without being quoted', () async {
      final server = await serve((_, res) => reply(res, chatCompletion()));
      final provider = OpenAICompatibleProvider(
          baseUrl: server.baseUrl, apiKey: () async => 'sk-secret\n');
      try {
        await provider.complete(_request());
        fail('no error');
      } on AIError catch (e) {
        expect(e.code, AIErrorCode.invalidRequest);
        expect('$e ${e.cause}', isNot(contains('sk-secret')));
      }
      expect(server.requests, isEmpty);
    });

    test('a timeout while waiting for the key sends nothing', () async {
      final server = await serve((_, res) => reply(res, chatCompletion()));
      final key = Completer<String?>();
      final provider = OpenAICompatibleProvider(
          baseUrl: server.baseUrl, apiKey: () => key.future);
      await expectLater(provider.complete(_request(timeoutMs: 50)),
          failsWith(AIErrorCode.timeout));
      key.complete('late');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(server.requests, isEmpty);
    });

    test('a failing key supplier is an authentication error', () async {
      await expectLater(
          OpenAICompatibleProvider(
            baseUrl: 'https://example.invalid/v1',
            apiKey: () async => throw StateError('locked'),
          ).complete(_request()),
          failsWith(AIErrorCode.authentication));
    });
  });

  group('response and errors', () {
    test('reads reasoning, ids and finish reasons', () async {
      for (final entry in {
        'stop': FinishReason.stop,
        'length': FinishReason.length,
        'tool_calls': FinishReason.toolCall,
        'function_call': FinishReason.toolCall,
        'content_filter': FinishReason.contentFilter,
      }.entries) {
        final server = await serve((_, res) => reply(
            res, chatCompletion(finish: entry.key, reasoning: 'because')));
        final response = await OpenAICompatibleProvider(baseUrl: server.baseUrl)
            .complete(_request());
        expect(response.finishReason, entry.value);
        expect((response.parts.first as ThinkingPart).text, 'because');
        expect(response.content, 'ok');
        expect([response.id, response.modelName, response.providerName],
            ['r1', 'm1', 'openai-compatible']);
      }
    });

    test('maps statuses and hides secrets', () async {
      for (final entry in {
        400: AIErrorCode.invalidRequest,
        403: AIErrorCode.permissionDenied,
        404: AIErrorCode.notFound,
        408: AIErrorCode.timeout,
        422: AIErrorCode.invalidRequest,
        500: AIErrorCode.provider,
      }.entries) {
        final server = await serve((_, res) => reply(
            res,
            {
              'error': {'message': 'bad sk-secret-1 and user-token-9'},
            },
            status: entry.key));
        try {
          await OpenAICompatibleProvider(
            baseUrl: server.baseUrl,
            apiKey: () async => 'sk-secret-1',
            headers: {'x-session': 'Token user-token-9'},
          ).complete(_request());
          fail('no error');
        } on AIError catch (e) {
          expect(e.code, entry.value);
          expect(e.status, entry.key);
          expect(e.message, 'HTTP ${entry.key}: bad [redacted] and [redacted]');
        }
      }
    });

    test('context_length_exceeded only applies to other 4xx', () async {
      for (final entry in {
        413: AIErrorCode.contextLengthExceeded,
        429: AIErrorCode.rateLimited,
        500: AIErrorCode.provider,
      }.entries) {
        final server = await serve((_, res) => reply(
            res,
            {
              'error': {'code': 'context_length_exceeded'},
            },
            status: entry.key));
        await expectLater(
            OpenAICompatibleProvider(baseUrl: server.baseUrl)
                .complete(_request()),
            failsWith(entry.value));
      }
    });

    test('Retry-After as an HTTP date', () async {
      final when = DateTime.now().toUtc().add(const Duration(minutes: 1));
      final server = await serve((_, res) => reply(res, 'slow down',
          status: 429, headers: {'retry-after': HttpDate.format(when)}));
      try {
        await OpenAICompatibleProvider(baseUrl: server.baseUrl)
            .complete(_request());
        fail('no error');
      } on AIError catch (e) {
        expect(e.retryAfterMs, inInclusiveRange(50000, 60000));
      }
    });

    test('bodies that are not completions', () async {
      for (final entry in {
        '{}': AIErrorCode.invalidResponse,
        '[1]': AIErrorCode.invalidResponse,
        '{"choices":[{}]}': AIErrorCode.invalidResponse,
        '{"error":{"message":"x"}}': AIErrorCode.provider,
      }.entries) {
        final server = await serve((_, res) => reply(res, entry.key));
        await expectLater(
            OpenAICompatibleProvider(baseUrl: server.baseUrl)
                .complete(_request()),
            failsWith(entry.value));
      }
    });

    test('a refused connection is a network error', () async {
      final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = socket.port;
      await socket.close();
      final provider =
          OpenAICompatibleProvider(baseUrl: 'http://127.0.0.1:$port/v1');
      await expectLater(
          provider.complete(_request()), failsWith(AIErrorCode.network));
      await expectLater(
          provider.stream(_request()).toList(), failsWith(AIErrorCode.network));
    });
  });

  group('stream', () {
    Future<List<LLMStreamEvent>> streamed(String text) async {
      final server = await serve((_, res) => sse(res, text, size: 64));
      return OpenAICompatibleProvider(baseUrl: server.baseUrl)
          .stream(_request())
          .toList();
    }

    test('closing after finish_reason without [DONE] is fine', () async {
      for (final text in [
        events([
          delta({'content': 'a'}, 'stop')
        ], done: false),
        events([
          delta({'content': 'a'}, 'stop')
        ], done: false)
            .trimRight(),
      ]) {
        expect((await streamed(text)).last, isA<StreamDone>());
      }
    });

    test('a truncated last line is an interruption', () async {
      await expectLater(streamed('data: {"choices":[{"del'),
          failsWith(AIErrorCode.streamInterrupted));
    });

    test('[DONE] without finish_reason is an interruption', () async {
      await expectLater(
          streamed(events([
            delta({'content': 'a'})
          ])),
          failsWith(AIErrorCode.streamInterrupted));
    });

    test('a dropped connection is an interruption', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((socket) {
        socket.listen((_) async {
          socket.write(_chunked(events([
            delta({'content': 'a'})
          ], done: false)));
          await socket.flush();
          socket.destroy();
        });
      });
      await expectLater(
          OpenAICompatibleProvider(
                  baseUrl: 'http://127.0.0.1:${server.port}/v1')
              .stream(_request())
              .toList(),
          failsWith(AIErrorCode.streamInterrupted));
    });

    test('a 2xx body that is not SSE is an invalid response', () async {
      for (final body in ['', 'nope', '{"choices":[]}', '<html>\n</html>\n']) {
        await expectLater(
            streamed(body), failsWith(AIErrorCode.invalidResponse));
      }
      await expectLater(streamed(': keep-alive\n\n'),
          failsWith(AIErrorCode.streamInterrupted));
    });

    test('events before an error are delivered first', () async {
      final server = await serve((_, res) => sse(
          res,
          '${events([
                delta({'content': 'a'})
              ], done: false)}'
          'data: nope\n\n',
          size: 4096));
      final seen = <Object>[];
      final done = Completer<void>();
      OpenAICompatibleProvider(baseUrl: server.baseUrl)
          .stream(_request())
          .listen(seen.add, onError: seen.add, onDone: done.complete);
      await done.future;
      expect(seen, [isA<TextDelta>(), isA<AIError>()]);
    });

    test('an error object throws provider', () async {
      await expectLater(
          streamed(events([
            {
              'error': {'message': 'boom'},
            },
          ])),
          failsWith(AIErrorCode.provider));
    });

    test('unreadable data and HTTP errors', () async {
      await expectLater(
          streamed('data: nope\n\n'), failsWith(AIErrorCode.invalidResponse));
      final server = await serve((_, res) => reply(res, '{}', status: 401));
      await expectLater(
          OpenAICompatibleProvider(baseUrl: server.baseUrl)
              .stream(_request())
              .toList(),
          failsWith(AIErrorCode.authentication));
    });

    test('thinking, late names and calls without an index', () async {
      final all = await streamed(events([
        delta({'reasoning': 'r'}),
        delta({
          'tool_calls': [
            {
              'id': 'a',
              'function': {'arguments': '{"x"'},
            },
          ],
        }),
        delta({
          'tool_calls': [
            {
              'function': {'name': 'one', 'arguments': ':1}'},
            },
          ],
        }),
        delta({
          'tool_calls': [
            {
              'id': 'b',
              'function': {'name': 'two', 'arguments': '{oops'},
            },
          ],
        }, 'tool_calls'),
      ]));
      expect((all.first as ThinkingDelta).text, 'r');
      final response = (all.last as StreamDone).response;
      expect(response.toolCalls.map((c) => c.name), ['one', 'two']);
      expect(response.toolCalls.first.arguments['x']!.intValue, 1);
      expect(response.toolCalls.last.invalidArguments, '{oops');
      expect((response.parts.single as ThinkingPart).text, 'r');
    });

    test('a paused consumer gets everything', () async {
      final server = await serve((_, res) => sse(
          res,
          events([
            delta({'content': 'a'}),
            delta({'content': 'b'}, 'stop'),
          ])));
      final seen = <LLMStreamEvent>[];
      final done = Completer<void>();
      late final StreamSubscription<LLMStreamEvent> subscription;
      subscription =
          OpenAICompatibleProvider(baseUrl: server.baseUrl, timeoutMs: 100)
              .stream(_request())
              .listen((event) {
        seen.add(event);
        if (seen.length == 1) {
          subscription
              .pause(Future<void>.delayed(const Duration(milliseconds: 250)));
        }
      }, onDone: done.complete, onError: done.completeError);
      await done.future;
      expect(seen.last, isA<StreamDone>());
    });
  });

  group('cancellation and timeout', () {
    OpenAICompatibleProvider to(_Hanging server, {int timeoutMs = 60000}) =>
        OpenAICompatibleProvider(baseUrl: server.baseUrl, timeoutMs: timeoutMs);

    test('cancelling a stream subscription aborts the request', () async {
      final server = await _Hanging.start(_chunked(events([
        delta({'content': 'a'})
      ], done: false)));
      final first = Completer<void>();
      final subscription =
          to(server).stream(_request()).listen((_) => first.complete());
      await first.future;
      await subscription.cancel();
      await server.expectClosed();
    });

    test('cancelling before the response arrives aborts the request', () async {
      final server = await _Hanging.start('');
      final subscription = to(server).stream(_request()).listen((_) {});
      await server.received.future;
      await subscription.cancel();
      await server.expectClosed();
    });

    test('a token cancels complete and stream', () async {
      for (final streaming in [false, true]) {
        final server = await _Hanging.start('');
        final token = AICancellationToken();
        final request = _request(token: token);
        final Future<Object?> result = streaming
            ? to(server).stream(request).toList()
            : to(server).complete(request);
        final expectation =
            expectLater(result, failsWith(AIErrorCode.cancelled));
        await server.received.future;
        token.cancel();
        await expectation;
        await server.expectClosed();
        // An already cancelled token sends nothing.
        await expectLater(
            to(server).complete(request), failsWith(AIErrorCode.cancelled));
        await expectLater(to(server).stream(request).toList(),
            failsWith(AIErrorCode.cancelled));
      }
    });

    test('timeout of complete and of a silent stream', () async {
      final server = await _Hanging.start('');
      await expectLater(to(server, timeoutMs: 100).complete(_request()),
          failsWith(AIErrorCode.timeout));
      await server.expectClosed();

      final quiet = await _Hanging.start(_chunked(events([
        delta({'content': 'a'})
      ], done: false)));
      await expectLater(to(quiet).stream(_request(timeoutMs: 100)).toList(),
          failsWith(AIErrorCode.timeout));
      await quiet.expectClosed();
    });

    test('silence after finish_reason still completes the stream', () async {
      final server = await _Hanging.start(_chunked(events([
        delta({'content': 'a'}, 'stop')
      ], done: false)));
      final all = await to(server, timeoutMs: 100).stream(_request()).toList();
      expect(all.last, isA<StreamDone>());
      await server.expectClosed();
    });
  });
}
