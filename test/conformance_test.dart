// One test per case of the shared AI conformance list; the id is in the name.
import 'dart:async';

import 'package:syzygy_ai_flutter/syzygy_ai_flutter.dart';
import 'package:test/test.dart';

import 'support/fake_server.dart';

Matcher failsWith(String code) =>
    throwsA(isA<AIError>().having((e) => e.code, 'code', code));

final _hi = [LLMMessage.fromText(MessageRole.user, 'hi')];

LLMRequest _request({ToolChoice? toolChoice, List<LLMMessage>? messages}) =>
    LLMRequest(model: 'm', messages: messages ?? _hi, toolChoice: toolChoice);

/// Records requests and answers without a network.
class _Recorder implements AITransport {
  final List<AITransportRequest> sent = [];

  @override
  Future<AITransportResponse> send(AITransportRequest request) async {
    sent.add(request);
    return AITransportResponse(
      status: 200,
      headers: const {},
      body:
          Stream.value('{"choices":[{"message":{"content":"ok"}}]}'.codeUnits),
    );
  }
}

void main() {
  final servers = <FakeServer>[];

  Future<FakeServer> serve(
      FutureOr<void> Function(Received, dynamic) handler) async {
    final server = await FakeServer.start(handler);
    servers.add(server);
    return server;
  }

  tearDown(() async {
    for (final server in servers) {
      await server.close();
    }
    servers.clear();
  });

  OpenAICompatibleProvider providerFor(FakeServer server) =>
      OpenAICompatibleProvider(baseUrl: server.baseUrl);

  /// Sends [request] and returns what the server received.
  Future<Received> sentBy(LLMRequest request) async {
    final server = await serve((_, res) => reply(res, chatCompletion()));
    await providerFor(server).complete(request);
    return server.requests.single;
  }

  Future<LLMResponse> answer(Object body,
      {int status = 200, Map<String, String> headers = const {}}) async {
    final server = await serve(
        (_, res) => reply(res, body, status: status, headers: headers));
    return providerFor(server).complete(_request());
  }

  Future<List<LLMStreamEvent>> streamed(String text, {int size = 7}) async {
    final server = await serve((_, res) => sse(res, text, size: size));
    return providerFor(server).stream(_request()).toList();
  }

  group('request', () {
    test('key-absent', () async {
      final server = await serve((_, res) => reply(res, chatCompletion()));
      await OpenAICompatibleProvider(
        baseUrl: server.baseUrl,
        apiKey: () async => null,
      ).complete(_request());
      expect(server.requests.single.headers.value('authorization'), isNull);
    });

    test('insecure-http', () async {
      final transport = _Recorder();
      final provider = OpenAICompatibleProvider(
          baseUrl: 'http://example.com/v1', transport: transport);
      await expectLater(
          provider.complete(_request()), failsWith(AIErrorCode.invalidRequest));
      await expectLater(provider.stream(_request()).toList(),
          failsWith(AIErrorCode.invalidRequest));
      expect(transport.sent, isEmpty);
    });

    test('loopback-http', () async {
      for (final base in [
        'http://127.0.0.1/v1',
        'http://localhost:8080/v1/',
        'http://[::1]/v1',
      ]) {
        final transport = _Recorder();
        await OpenAICompatibleProvider(baseUrl: base, transport: transport)
            .complete(_request());
        expect(transport.sent.single.url.path, '/v1/chat/completions');
      }
    });

    test('multi-part', () async {
      final sent = await sentBy(_request(messages: const [
        LLMMessage(role: MessageRole.user, parts: [
          TextPart('see'),
          ImagePart.base64('QUJD', mimeType: 'image/png'),
          ImagePart.url('https://x/y.png'),
          FilePart('QUJD', mimeType: 'application/pdf', filename: 'a.pdf'),
        ]),
      ]));
      expect(sent.json['messages'][0]['content'], [
        {'type': 'text', 'text': 'see'},
        {
          'type': 'image_url',
          'image_url': {'url': 'data:image/png;base64,QUJD'},
        },
        {
          'type': 'image_url',
          'image_url': {'url': 'https://x/y.png'},
        },
        {
          'type': 'file',
          'file': {
            'filename': 'a.pdf',
            'file_data': 'data:application/pdf;base64,QUJD',
          },
        },
      ]);
    });

    test('tool-choice-named', () async {
      final sent =
          await sentBy(_request(toolChoice: const ToolChoice.tool('add')));
      expect(sent.json['tool_choice'], {
        'type': 'function',
        'function': {'name': 'add'},
      });
    });

    test('thinking-not-sent', () async {
      final sent = await sentBy(_request(messages: const [
        LLMMessage(
            role: MessageRole.assistant,
            parts: [ThinkingPart('hmm'), TextPart('answer')]),
      ]));
      expect(sent.json['messages'][0]['content'], 'answer');
    });
  });

  group('response', () {
    test('unknown-finish', () async {
      final response = await answer(chatCompletion(finish: 'weird'));
      expect(response.finishReason, FinishReason.unknown);
      expect(response.rawFinishReason, 'weird');
    });

    test('bad-arguments', () async {
      final response = await answer(chatCompletion(
          toolCalls: [call('c', 'add', '{oops')], finish: 'tool_calls'));
      expect(response.toolCalls.single.arguments, isEmpty);
      expect(response.toolCalls.single.invalidArguments, '{oops');
    });

    test('empty-arguments', () async {
      final response = await answer(chatCompletion(
          toolCalls: [call('c', 'add', '')], finish: 'tool_calls'));
      expect(response.toolCalls.single.arguments, isEmpty);
      expect(response.toolCalls.single.invalidArguments, isNull);
    });
  });

  group('stream', () {
    test('done-once-last', () async {
      final all = await streamed(events([
        delta({'content': 'Hel'}),
        delta({'content': 'lo'}, 'stop'),
      ]));
      expect(all.whereType<TextDelta>().map((e) => e.text).join(), 'Hello');
      expect(all.whereType<StreamDone>(), hasLength(1));
      expect((all.last as StreamDone).response.content, 'Hello');
    });

    test('parallel-tools', () async {
      Map<String, Object?> part(int index, String args,
              [String? id, String? name]) =>
          delta({
            'tool_calls': [
              {
                'index': index,
                if (id != null) 'id': id,
                'function': {if (name != null) 'name': name, 'arguments': args},
              },
            ],
          });
      final all = await streamed(events([
        part(1, '{"b":', 'c1', 'second'),
        part(0, '{"a":', 'c0', 'first'),
        part(1, '2}'),
        part(0, '1}'),
        delta({}, 'tool_calls'),
      ]));
      final ends = all.whereType<ToolCallEnd>().toList();
      expect(ends.map((e) => e.index), [0, 1]);
      expect(ends.map((e) => e.toolCall.name), ['first', 'second']);
      expect(ends.map((e) => JsonObject(e.toolCall.arguments).stringify()),
          ['{"a":1}', '{"b":2}']);
      expect(all.indexOf(ends.last), lessThan(all.length - 1));
      expect(all.whereType<ToolCallStart>(), hasLength(2));
      expect(
          all
              .whereType<ToolCallDelta>()
              .where((e) => e.index == 1)
              .map((e) => e.argumentsDelta)
              .join(),
          '{"b":2}');
      expect((all.last as StreamDone).response.toolCalls, hasLength(2));
    });

    test('split-chunks', () async {
      const text = 'héllo — 世界 🚀';
      final all = await streamed(
          ': comment\r\n\r\n${events([
                delta({'content': text}, 'stop')
              ])}',
          size: 1);
      expect((all.last as StreamDone).response.content, text);
    });

    test('interrupted', () async {
      final server = await serve((_, res) => sse(
          res,
          events([
            delta({'content': 'partial'}),
          ], done: false)));
      final seen = <LLMStreamEvent>[];
      await expectLater(
        providerFor(server).stream(_request()).forEach(seen.add),
        failsWith(AIErrorCode.streamInterrupted),
      );
      expect(seen.whereType<StreamDone>(), isEmpty);
      expect(seen.whereType<TextDelta>(), hasLength(1));
    });

    test('usage', () async {
      final all = await streamed(events([
        delta({'content': 'a'}, 'stop'),
        {
          'choices': <Object>[],
          'usage': {
            'prompt_tokens': 3,
            'completion_tokens': 4,
            'total_tokens': 7,
            'prompt_tokens_details': {'cached_tokens': 1},
            'completion_tokens_details': {'reasoning_tokens': 2},
          },
        },
      ]));
      expect(all.whereType<UsageEvent>().single.tokenUsage.totalTokens, 7);
      final usage = (all.last as StreamDone).response.tokenUsage!;
      expect([usage.cachedPromptTokens, usage.reasoningTokens], [1, 2]);
      expect(servers.single.requests.single.json['stream_options'],
          {'include_usage': true});
    });
  });

  group('error', () {
    Future<AIError> errorFor(int status,
        {Object body = '{}', Map<String, String> headers = const {}}) async {
      try {
        await answer(body, status: status, headers: headers);
      } on AIError catch (e) {
        return e;
      }
      fail('no error');
    }

    test('unauthorized', () async {
      expect((await errorFor(401)).code, AIErrorCode.authentication);
    });

    test('rate-limited', () async {
      final error = await errorFor(429, headers: {'retry-after': '2'});
      expect(error.code, AIErrorCode.rateLimited);
      expect(error.retryAfterMs, 2000);
    });

    test('context-length', () async {
      final error = await errorFor(400, body: {
        'error': {'code': 'context_length_exceeded', 'message': 'too long'},
      });
      expect(error.code, AIErrorCode.contextLengthExceeded);
    });

    test('server', () async {
      final error = await errorFor(503);
      expect(error.code, AIErrorCode.provider);
      expect(error.status, 503);
    });

    test('redirect', () async {
      final target = await serve((_, res) => reply(res, chatCompletion()));
      final error = await errorFor(302,
          headers: {'location': '${target.baseUrl}/chat/completions'});
      expect(error.code, AIErrorCode.provider);
      expect(target.requests, isEmpty);
    });

    test('bad-body', () async {
      await expectLater(answer('nope'), failsWith(AIErrorCode.invalidResponse));
    });
  });

  group('agent', () {
    /// Answers with a tool call until [always] is false and a result exists.
    Future<FakeServer> model(
            {String name = 'add', bool always = false}) async =>
        serve((req, res) {
          final last = (req.json['messages'] as List).last as Map;
          reply(
            res,
            !always && last['role'] == 'tool'
                ? chatCompletion(content: 'done')
                : chatCompletion(
                    content: null,
                    toolCalls: [call('c1', name, '{"a":1}')],
                    finish: 'tool_calls',
                    usage: {
                      'prompt_tokens': 2,
                      'completion_tokens': 3,
                      'total_tokens': 5,
                    },
                  ),
          );
        });

    TestTool tool(
            {Future<ToolResult> Function(JsonMap)? run,
            bool approval = false,
            int timeoutMs = 30000}) =>
        TestTool(
          'add',
          run ?? (_) async => const ToolResult(output: 'sum'),
          requiresApproval: approval,
          timeoutMs: timeoutMs,
        );

    Agent agentFor(FakeServer server, {ToolApprover? approve}) => Agent(
          provider: providerFor(server),
          model: 'm',
          systemPrompt: 'be brief',
          approve: approve,
        );

    String sentToModel(FakeServer server) =>
        (server.requests.last.json['messages'] as List).last['content']
            as String;

    test('round-trip', () async {
      final server = await model();
      final add = tool();
      final result =
          await agentFor(server).run(AgentRequest(input: 'go', tools: [add]));
      expect(result.stopReason, AgentStopReason.completed);
      expect(result.finalAnswer, 'done');
      expect(result.steps.single.status, AgentStepStatus.ok);
      expect(add.runs, 1);
      expect(result.tokenUsage!.totalTokens, 5);
      expect(result.messages.map((m) => m.role), [
        MessageRole.user,
        MessageRole.assistant,
        MessageRole.tool,
        MessageRole.assistant,
      ]);
      final second = server.requests.last.json['messages'] as List;
      expect(second.map((m) => m['role']),
          ['system', 'user', 'assistant', 'tool']);
      expect(second[2], {
        'role': 'assistant',
        'content': null,
        'tool_calls': [call('c1', 'add', '{"a":1}')],
      });
      expect(
          second[3], {'role': 'tool', 'tool_call_id': 'c1', 'content': 'sum'});
    });

    test('max-steps', () async {
      final server = await model(always: true);
      final add = tool();
      final result = await agentFor(server)
          .run(AgentRequest(input: 'go', tools: [add], maxSteps: 1));
      expect(result.stopReason, AgentStopReason.maxSteps);
      expect(add.runs, 0);
      expect(server.requests, hasLength(1));
      expect(result.steps.single.status, AgentStepStatus.skipped);
      expect(result.messages.last.toolCallResult!.isError, isTrue);
    });

    test('token-limit', () async {
      final server = await model(always: true);
      final add = tool();
      final result = await agentFor(server)
          .run(AgentRequest(input: 'go', tools: [add], maxTotalTokens: 1));
      expect(result.stopReason, AgentStopReason.tokenLimit);
      expect(add.runs, 0);
      expect(result.messages.last.toolCallResult!.isError, isTrue);
    });

    test('denied', () async {
      for (final ToolApprover? approve in [null, (_) async => false]) {
        final server = await model();
        final add = tool(approval: true);
        final result = await agentFor(server, approve: approve)
            .run(AgentRequest(input: 'go', tools: [add]));
        expect(result.steps.single.status, AgentStepStatus.denied);
        expect(add.runs, 0);
        expect(result.stopReason, AgentStopReason.completed);
      }
    });

    test('unknown-tool', () async {
      final server = await model(name: 'missing');
      final result = await agentFor(server)
          .run(AgentRequest(input: 'go', tools: [tool()]));
      expect(result.steps.single.status, AgentStepStatus.notFound);
      expect(result.finalAnswer, 'done');
    });

    test('tool-throws', () async {
      final server = await model();
      final add = tool(run: (_) => throw StateError('secret detail'));
      final result =
          await agentFor(server).run(AgentRequest(input: 'go', tools: [add]));
      expect(result.steps.single.status, AgentStepStatus.error);
      expect(sentToModel(server), 'Tool execution failed');
      expect(server.requests.last.body, isNot(contains('secret detail')));
    });

    test('tool-timeout', () async {
      final server = await model();
      final add = tool(
          timeoutMs: 10,
          run: (_) => Future.delayed(const Duration(milliseconds: 500),
              () => const ToolResult(output: 'late')));
      final result =
          await agentFor(server).run(AgentRequest(input: 'go', tools: [add]));
      expect(result.steps.single.status, AgentStepStatus.timeout);
      expect(result.finalAnswer, 'done');
    });

    test('cancel', () async {
      // While waiting for the model.
      final hang = Completer<void>();
      final slow = await serve((_, res) => hang.future);
      var token = AICancellationToken();
      final waiting = agentFor(slow)
          .run(AgentRequest(input: 'go', cancellationToken: token));
      Timer(const Duration(milliseconds: 50), token.cancel);
      await expectLater(waiting, failsWith(AIErrorCode.cancelled));
      hang.complete();

      // While a tool runs.
      final server = await model();
      token = AICancellationToken();
      final add = tool(run: (_) {
        token.cancel();
        return Completer<ToolResult>().future;
      });
      await expectLater(
        agentFor(server).run(
            AgentRequest(input: 'go', tools: [add], cancellationToken: token)),
        failsWith(AIErrorCode.cancelled),
      );
      expect(server.requests, hasLength(1));
    });
  });
}
