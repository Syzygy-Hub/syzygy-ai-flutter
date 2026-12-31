import 'dart:async';
import 'dart:convert';

import 'package:syzygy_ai_flutter/syzygy_ai_flutter.dart';
import 'package:test/test.dart';

import 'support/fake_transport.dart';

const key = 'sk-test-not-a-real-key';

ClaudeProvider claude(FakeTransport transport) => ClaudeProvider(
      apiKey: () async => key,
      headers: {'X-App': 'demo'},
      transport: transport,
    );

final hi = LLMRequest(
    model: 'm1', messages: [LLMMessage.fromText(MessageRole.user, 'hi')]);

String message({
  List<Object> content = const [
    {'type': 'text', 'text': 'ok'},
  ],
  String stop = 'end_turn',
  Object? usage,
}) =>
    jsonEncode({
      'type': 'message',
      'id': 'msg_1',
      'model': 'm1',
      'content': content,
      'stop_reason': stop,
      if (usage != null) 'usage': usage,
    });

Map<String, Object?> start(int index, Map<String, Object?> block) =>
    {'type': 'content_block_start', 'index': index, 'content_block': block};

Map<String, Object?> blockDelta(int index, Map<String, Object?> delta) =>
    {'type': 'content_block_delta', 'index': index, 'delta': delta};

Map<String, Object?> stop(int index) =>
    {'type': 'content_block_stop', 'index': index};

void main() {
  group('request', () {
    test('URL, headers and defaults', () async {
      final transport = FakeTransport.reply(message());
      await claude(transport).complete(LLMRequest(
        model: 'm1',
        temperature: 0.5,
        topP: 0.9,
        messages: [LLMMessage.fromText(MessageRole.user, 'hi')],
      ));
      final sent = transport.requests.single;
      expect('${sent.url}', 'https://api.anthropic.com/v1/messages');
      expect(sent.headers, {
        'content-type': 'application/json',
        'anthropic-version': '2026-10-21',
        'x-app': 'demo',
        'x-api-key': key,
      });
      expect(transport.json, {
        'model': 'm1',
        'max_tokens': 16000,
        'messages': [
          {
            'role': 'user',
            'content': [
              {'type': 'text', 'text': 'hi'},
            ],
          },
        ],
      });
    });

    test('no key sends no x-api-key header', () async {
      for (final apiKey in [null, () async => '', () async => null]) {
        final transport = FakeTransport.reply(message());
        await ClaudeProvider(apiKey: apiKey, transport: transport).complete(hi);
        expect(transport.requests.single.headers, isNot(contains('x-api-key')));
      }
    });

    test('an x-api-key among the app headers is ignored', () async {
      for (final apiKey in [null, () async => key]) {
        final transport = FakeTransport.reply(message());
        await ClaudeProvider(
          apiKey: apiKey,
          headers: {'X-API-Key': 'other', 'x-api-key': 'another'},
          transport: transport,
        ).complete(hi);
        final sent = transport.requests.single.headers;
        expect(sent['x-api-key'], apiKey == null ? null : key);
        expect(sent.values, isNot(contains('other')));
      }
    });

    test('system, tools, results, images and options', () async {
      final transport = FakeTransport.reply(message());
      await claude(transport).complete(LLMRequest(
        model: 'm1',
        maxTokens: 50,
        stopSequences: ['END'],
        toolChoice: const ToolChoice.required(),
        tools: const [
          ToolDefinition(name: 't', description: 'd', inputSchema: {
            'type': JsonString('object'),
          }),
        ],
        responseFormat: const ResponseFormat.jsonSchema(
            name: 'n', schema: {'type': JsonString('object')}),
        messages: [
          LLMMessage.fromText(MessageRole.system, 'one'),
          const LLMMessage(role: MessageRole.user, parts: [
            ImagePart.url('https://example.test/a.png'),
            ImagePart.base64('QUJD', mimeType: 'image/png'),
          ]),
          const LLMMessage(role: MessageRole.assistant, parts: [
            ThinkingPart('secret thought'),
          ], toolCalls: [
            ToolCall(id: 'a', name: 't', arguments: {'n': JsonNumber(1)}),
            ToolCall(id: 'b', name: 't', arguments: {}),
          ]),
          const LLMMessage.toolResult(
              ToolCallResult(toolCallId: 'a', content: 'A')),
          const LLMMessage.toolResult(
              ToolCallResult(toolCallId: 'b', content: 'B', isError: true)),
          LLMMessage.fromText(MessageRole.system, 'two'),
        ],
      ));
      final body = transport.json;
      expect(body['system'], 'one\n\ntwo');
      expect(body['max_tokens'], 50);
      expect(body['stop_sequences'], ['END']);
      expect(body['tool_choice'], {'type': 'any'});
      expect(body['tools'], [
        {
          'name': 't',
          'description': 'd',
          'input_schema': {'type': 'object'},
        },
      ]);
      expect(body['output_config'], {
        'format': {
          'type': 'json_schema',
          'schema': {'type': 'object'},
        },
      });
      expect(body['messages'], [
        {
          'role': 'user',
          'content': [
            {
              'type': 'image',
              'source': {'type': 'url', 'url': 'https://example.test/a.png'},
            },
            {
              'type': 'image',
              'source': {
                'type': 'base64',
                'media_type': 'image/png',
                'data': 'QUJD',
              },
            },
          ],
        },
        {
          'role': 'assistant',
          'content': [
            {
              'type': 'tool_use',
              'id': 'a',
              'name': 't',
              'input': {'n': 1},
            },
            {
              'type': 'tool_use',
              'id': 'b',
              'name': 't',
              'input': <String, Object?>{},
            },
          ],
        },
        {
          'role': 'user',
          'content': [
            {'type': 'tool_result', 'tool_use_id': 'a', 'content': 'A'},
            {
              'type': 'tool_result',
              'tool_use_id': 'b',
              'content': 'B',
              'is_error': true,
            },
          ],
        },
      ]);
    });

    test('tool choices', () async {
      for (final (choice, wire) in const [
        (ToolChoice.auto(), {'type': 'auto'}),
        (ToolChoice.none(), {'type': 'none'}),
        (ToolChoice.tool('t'), {'type': 'tool', 'name': 't'}),
      ]) {
        final transport = FakeTransport.reply(message());
        await claude(transport).complete(
            LLMRequest(model: 'm', messages: hi.messages, toolChoice: choice));
        expect(transport.json['tool_choice'], wire);
      }
    });

    test('plain JSON format, files and plain http are refused', () async {
      final transport = FakeTransport.reply(message());
      for (final request in [
        LLMRequest(
            model: 'm',
            messages: hi.messages,
            responseFormat: const ResponseFormat.jsonObject()),
        const LLMRequest(model: 'm', messages: [
          LLMMessage(
              role: MessageRole.user,
              parts: [FilePart('QUJD', mimeType: 'application/pdf')]),
        ]),
      ]) {
        final error = await errorOf(() => claude(transport).complete(request));
        expect(error.code, AIErrorCode.invalidRequest);
      }
      for (final url in ['http://example.test', 'http://', 'ftp://x']) {
        final provider = ClaudeProvider(baseUrl: url, transport: transport);
        final error = await errorOf(() => provider.complete(hi));
        expect(error.code, AIErrorCode.invalidRequest, reason: url);
      }
      expect(transport.requests, isEmpty);
    });
  });

  group('response', () {
    test('parts, tool calls, usage and ignored blocks', () async {
      final response = await claude(FakeTransport.reply(message(
        content: [
          {'type': 'thinking', 'thinking': 'hmm', 'signature': 's'},
          {'type': 'text', 'text': 'hello'},
          {'type': 'something_new', 'x': 1},
          {
            'type': 'tool_use',
            'id': 'tu',
            'name': 't',
            'input': {'a': 'b'},
          },
        ],
        stop: 'tool_use',
        usage: {
          'input_tokens': 1,
          'cache_read_input_tokens': 2,
          'cache_creation_input_tokens': 3,
          'output_tokens': 4,
        },
      ))).complete(hi);
      expect(response.content, 'hello');
      expect((response.parts.first as ThinkingPart).signature, 's');
      expect(response.toolCalls.single.arguments['a']?.stringValue, 'b');
      expect(response.finishReason, FinishReason.toolCall);
      expect(response.rawFinishReason, 'tool_use');
      expect(response.tokenUsage?.promptTokens, 6);
      expect(response.tokenUsage?.cachedPromptTokens, 2);
      expect(response.tokenUsage?.completionTokens, 4);
      expect(response.tokenUsage?.totalTokens, 10);
      expect(response.id, 'msg_1');
      expect(response.providerName, 'claude');
    });

    test('finish reasons', () async {
      for (final (raw, reason) in const [
        ('end_turn', FinishReason.stop),
        ('stop_sequence', FinishReason.stop),
        ('max_tokens', FinishReason.length),
        ('model_context_window_exceeded', FinishReason.length),
        ('refusal', FinishReason.contentFilter),
        ('pause_turn', FinishReason.unknown),
      ]) {
        final response =
            await claude(FakeTransport.reply(message(stop: raw))).complete(hi);
        expect(response.finishReason, reason, reason: raw);
        expect(response.rawFinishReason, raw);
      }
    });

    test('an unreadable body is invalid_response', () async {
      for (final body in ['<html>', '[]', '{}']) {
        final error =
            await errorOf(() => claude(FakeTransport.reply(body)).complete(hi));
        expect(error.code, AIErrorCode.invalidResponse, reason: body);
      }
    });
  });

  group('stream', () {
    final events = <Map<String, Object?>>[
      {
        'type': 'message_start',
        'message': {
          'id': 'msg_2',
          'model': 'm2',
          'usage': {'input_tokens': 5, 'output_tokens': 1},
        },
      },
      {'type': 'ping'},
      start(0, {'type': 'thinking', 'thinking': ''}),
      blockDelta(0, {'type': 'thinking_delta', 'thinking': 'hm'}),
      blockDelta(0, {'type': 'signature_delta', 'signature': 'sig'}),
      stop(0),
      start(1, {'type': 'text', 'text': ''}),
      blockDelta(1, {'type': 'text_delta', 'text': 'Hel'}),
      blockDelta(1, {'type': 'text_delta', 'text': 'lo'}),
      blockDelta(1, {'type': 'something_new'}),
      stop(1),
      start(2, {'type': 'tool_use', 'id': 'tu', 'name': 't', 'input': {}}),
      blockDelta(2, {'type': 'input_json_delta', 'partial_json': '{"a":'}),
      blockDelta(2, {'type': 'input_json_delta', 'partial_json': '1}'}),
      stop(2),
      {'type': 'something_new'},
      {
        'type': 'message_delta',
        'delta': {'stop_reason': 'tool_use'},
        'usage': {'output_tokens': 9},
      },
      {'type': 'message_stop'},
    ];

    test('maps deltas to events', () async {
      final transport = FakeTransport.reply(sseEvents(events));
      final seen = await claude(transport).stream(hi).toList();
      expect(transport.json['stream'], true);
      expect(seen.map((e) => e.runtimeType), [
        ThinkingDelta,
        TextDelta,
        TextDelta,
        ToolCallStart,
        ToolCallDelta,
        ToolCallDelta,
        ToolCallEnd,
        UsageEvent,
        StreamDone,
      ]);
      final response = (seen.last as StreamDone).response;
      expect(response.content, 'Hello');
      expect((response.parts.first as ThinkingPart).signature, 'sig');
      expect(response.toolCalls.single.arguments['a']?.intValue, 1);
      expect(response.finishReason, FinishReason.toolCall);
      expect(response.tokenUsage?.promptTokens, 5);
      expect(response.tokenUsage?.completionTokens, 9);
      expect(response.modelName, 'm2');
      expect(response.id, 'msg_2');
    });

    test('ending before message_stop is stream_interrupted', () async {
      final transport =
          FakeTransport.reply(sseEvents(events.sublist(0, events.length - 1)));
      final error = await errorOf(() => claude(transport).stream(hi).toList());
      expect(error.code, AIErrorCode.streamInterrupted);
    });

    test('error events fail the stream', () async {
      for (final (type, code) in const [
        ('overloaded_error', AIErrorCode.provider),
        ('api_error', AIErrorCode.provider),
        ('rate_limit_error', AIErrorCode.rateLimited),
      ]) {
        final transport = FakeTransport.reply(sseEvents([
          {
            'type': 'error',
            'error': {'type': type, 'message': 'bad $key'},
          },
        ]));
        final error =
            await errorOf(() => claude(transport).stream(hi).toList());
        expect(error.code, code, reason: type);
        expect('$error', isNot(contains(key)));
      }
    });

    test('cancelling aborts the request', () async {
      final body = StreamController<List<int>>();
      final transport = FakeTransport((_) =>
          AITransportResponse(status: 200, headers: {}, body: body.stream));
      final token = AICancellationToken();
      final done = errorOf(() => claude(transport)
          .stream(LLMRequest(
              model: 'm', messages: hi.messages, cancellationToken: token))
          .toList());
      await Future<void>.delayed(const Duration(milliseconds: 5));
      token.cancel();
      expect((await done).code, AIErrorCode.cancelled);
      expect(transport.aborted, isTrue);
    });
  });

  test('HTTP errors', () async {
    for (final (status, text, code) in const [
      (401, 'no', AIErrorCode.authentication),
      (402, 'no', AIErrorCode.permissionDenied),
      (403, 'no', AIErrorCode.permissionDenied),
      (404, 'no', AIErrorCode.notFound),
      (408, 'no', AIErrorCode.timeout),
      (429, 'no', AIErrorCode.rateLimited),
      (400, 'prompt is too long: 9 > 8', AIErrorCode.contextLengthExceeded),
      (400, 'no', AIErrorCode.invalidRequest),
      (409, 'no', AIErrorCode.invalidRequest),
      (413, 'no', AIErrorCode.invalidRequest),
      (504, 'no', AIErrorCode.timeout),
      (500, 'no', AIErrorCode.provider),
      (529, 'no', AIErrorCode.provider),
      (302, 'no', AIErrorCode.provider),
    ]) {
      final transport = FakeTransport.reply(
        jsonEncode({
          'type': 'error',
          'error': {'type': 'x', 'message': '$text $key'},
        }),
        status: status,
        headers: {'retry-after': '2'},
      );
      final error = await errorOf(() => claude(transport).complete(hi));
      expect(error.code, code, reason: '$status $text');
      expect(error.status, status);
      expect(error.retryAfterMs, 2000);
      expect('$error', isNot(contains(key)));
      expect(transport.requests, hasLength(1));
    }
  });
}
