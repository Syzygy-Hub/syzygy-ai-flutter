import 'dart:async';
import 'dart:convert';

import 'package:syzygy_ai_flutter/syzygy_ai_flutter.dart';
import 'package:syzygy_foundation_flutter/syzygy_foundation_flutter.dart';
import 'package:test/test.dart';

import 'support/fake_transport.dart';

final _hi = LLMRequest(
    model: 'asked', messages: [LLMMessage.fromText(MessageRole.user, 'hi')]);

CustomLLMProvider _custom(
  FakeTransport transport, {
  String url = 'https://example.test/chat',
  bool insecure = false,
  List<LLMStreamEvent> Function(String line)? read,
  Map<String, String> headers = const {},
}) =>
    CustomLLMProvider(
      CustomLLMSpec(
        buildRequest: (_, {required stream}) =>
            CustomHttpRequest(url: url, headers: headers, body: '{}'),
        readResponse: (body) => LLMResponse(parts: [TextPart(body)]),
        newStreamReader: () => read ?? (_) => const [],
      ),
      allowInsecureHttp: insecure,
      transport: transport,
    );

String _claudeMessage({Object? content, String? model}) => jsonEncode({
      'type': 'message',
      if (model != null) 'model': model,
      'content': content ??
          [
            {'type': 'text', 'text': 'ok'}
          ],
    });

String _claudeError(String type, String message) => jsonEncode({
      'type': 'error',
      'error': {'type': type, 'message': message},
    });

void main() {
  test('words include combining marks', () async {
    final rag = InMemoryRAGProvider()
      ..add('1', 'हिन्दी')
      ..add('2', 'ह न द');
    expect((await rag.retrieve('हिन्दी')).map((c) => c.id), ['1']);
  });

  test('memory without a limit returns all; a re-added document moves last',
      () async {
    final memory = InMemoryMemoryManager();
    for (var i = 0; i < 30; i++) {
      await memory.addToNamespace(
          MemoryEntry(
              id: '$i',
              content: 'x',
              type: 't',
              timestamp: const SyzygyTimestamp(1)),
          'n');
    }
    expect(await memory.retrieveFromNamespace('x', 'n'), hasLength(30));
    final rag = InMemoryRAGProvider()
      ..add('a', 'x')
      ..add('b', 'x')
      ..add('a', 'x');
    expect((await rag.retrieve('x')).map((c) => c.id), ['b', 'a']);
  });

  group('custom stream', () {
    test('blank lines reach the reader; CRLF is one break', () async {
      final lines = <String>[];
      final provider = _custom(
        FakeTransport.reply('a\r\n\r\nb\n\nc\r\rend\r\n'),
        read: (line) {
          lines.add(line);
          return line == 'end'
              ? [const StreamDone(LLMResponse(parts: []))]
              : const [];
        },
      );
      await provider.stream(_hi).toList();
      expect(lines, ['a', '', 'b', '', 'c', '', 'end']);
    });

    test('an empty final done is filled from the earlier events', () async {
      const call = ToolCall(id: 'c', name: 't', arguments: {});
      const usage =
          TokenUsage(promptTokens: 1, completionTokens: 2, totalTokens: 3);
      final provider = _custom(
        FakeTransport.reply('go\nend\n'),
        read: (line) => line == 'go'
            ? const [
                ThinkingDelta('hm'),
                TextDelta('a'),
                TextDelta('b'),
                ToolCallEnd(index: 0, toolCall: call),
                UsageEvent(usage),
              ]
            : const [StreamDone(LLMResponse(parts: [], id: 'r'))],
      );
      final done = (await provider.stream(_hi).toList()).last as StreamDone;
      expect(done.response.content, 'ab');
      expect(done.response.parts.first, isA<ThinkingPart>());
      expect(done.response.toolCalls, [call]);
      expect(done.response.tokenUsage, same(usage));
      expect(done.response.id, 'r');
    });

    test('a done with its own content is kept', () async {
      final provider = _custom(
        FakeTransport.reply('end\n'),
        read: (_) => const [
          TextDelta('a'),
          StreamDone(LLMResponse(parts: [TextPart('own')])),
        ],
      );
      final done = (await provider.stream(_hi).toList()).last as StreamDone;
      expect(done.response.content, 'own');
    });
  });

  group('URLs', () {
    test('allowInsecureHttp lets Claude and Custom use plain http', () async {
      for (final insecure in [false, true]) {
        for (final (provider, transport) in [
          () {
            final t = FakeTransport.reply(_claudeMessage());
            return (
              ClaudeProvider(
                  baseUrl: 'http://example.test',
                  allowInsecureHttp: insecure,
                  transport: t) as LLMProvider,
              t
            );
          }(),
          () {
            final t = FakeTransport.reply('x');
            return (
              _custom(t, url: 'http://example.test/c', insecure: insecure)
                  as LLMProvider,
              t
            );
          }(),
        ]) {
          if (insecure) {
            await provider.complete(_hi);
          } else {
            expect((await errorOf(() => provider.complete(_hi))).code,
                AIErrorCode.invalidRequest);
          }
          expect(transport.requests, hasLength(insecure ? 1 : 0));
        }
      }
    });

    test('user@host is rejected without quoting it', () async {
      final transport = FakeTransport.reply('x');
      for (final provider in <LLMProvider>[
        ClaudeProvider(
            baseUrl: 'https://me:pw@example.test', transport: transport),
        ClaudeProvider(baseUrl: 'https://@example.test', transport: transport),
        OpenAICompatibleProvider(
            baseUrl: 'https://me@example.test/v1', transport: transport),
        _custom(transport, url: 'https://me@example.test/c'),
      ]) {
        final error = await errorOf(() => provider.complete(_hi));
        expect(error.code, AIErrorCode.invalidRequest);
        expect(error.message, isNot(contains('example')));
      }
      expect(transport.requests, isEmpty);
      await _custom(transport, url: 'https://example.test/a@b?c=d@e')
          .complete(_hi);
    });

    test('all trailing slashes are trimmed', () async {
      final claude = FakeTransport.reply(_claudeMessage());
      await ClaudeProvider(
              baseUrl: 'https://example.test///', transport: claude)
          .complete(_hi);
      expect(
          '${claude.requests.single.url}', 'https://example.test/v1/messages');
      final openAi = FakeTransport.reply('{}', status: 401);
      await errorOf(() => OpenAICompatibleProvider(
              baseUrl: 'https://example.test/v1///', transport: openAi)
          .complete(_hi));
      expect('${openAi.requests.single.url}',
          'https://example.test/v1/chat/completions');
    });
  });

  test('errors hide the key and app header values of 4 or more', () async {
    final transport = FakeTransport.reply(
        '{"error":{"message":"Bearer abcd abcd k3y9 abc"}}',
        status: 500,
        headers: {'retry-after': '2'});
    final error = await errorOf(() => _custom(transport,
            headers: {'Authorization': 'Bearer abcd', 'x-a': 'k3y9'})
        .complete(_hi));
    expect(error.message, 'HTTP 500: [redacted] [redacted] [redacted] abc');
    expect(error.retryAfterMs, 2000);
  });

  group('Claude', () {
    test("the library's content-type and anthropic-version win", () async {
      final transport = FakeTransport.reply(_claudeMessage());
      await ClaudeProvider(headers: {
        'Content-Type': 'text/plain',
        'Anthropic-Version': '1999',
      }, transport: transport)
          .complete(_hi);
      expect(transport.requests.single.headers, {
        'content-type': 'application/json',
        'anthropic-version': '2026-10-21',
      });
    });

    test('an empty system message sends no system', () async {
      final transport = FakeTransport.reply(_claudeMessage());
      await ClaudeProvider(transport: transport)
          .complete(LLMRequest(model: 'm', messages: [
        LLMMessage.fromText(MessageRole.system, ''),
        LLMMessage.fromText(MessageRole.user, 'hi'),
      ]));
      expect(transport.json, isNot(contains('system')));
    });

    test('a reply without a model gives the requested one', () async {
      final reply =
          await ClaudeProvider(transport: FakeTransport.reply(_claudeMessage()))
              .complete(_hi);
      expect(reply.modelName, 'asked');
      final events = await ClaudeProvider(
          transport: FakeTransport.reply(sseEvents([
        {'type': 'message_start', 'message': <String, Object>{}},
        {'type': 'message_stop'},
      ]))).stream(_hi).toList();
      expect((events.last as StreamDone).response.modelName, 'asked');
    });

    test('a tool_use without a name is invalid_response', () async {
      for (final name in [null, '']) {
        final block = {
          'type': 'tool_use',
          'id': 't',
          if (name != null) 'name': name,
        };
        final complete = await errorOf(() => ClaudeProvider(
                transport:
                    FakeTransport.reply(_claudeMessage(content: [block])))
            .complete(_hi));
        expect(complete.code, AIErrorCode.invalidResponse);
        final streamed = await errorOf(() => ClaudeProvider(
                transport: FakeTransport.reply(sseEvents([
              {
                'type': 'content_block_start',
                'index': 0,
                'content_block': block
              },
            ]))).stream(_hi).toList());
        expect(streamed.code, AIErrorCode.invalidResponse);
      }
    });

    test('errors in a 2xx reply or the stream map by type', () async {
      for (final (type, message, code) in const [
        (
          'invalid_request_error',
          'Prompt is too long: 9 tokens',
          AIErrorCode.contextLengthExceeded
        ),
        ('invalid_request_error', 'no', AIErrorCode.invalidRequest),
        ('overloaded_error', 'busy', AIErrorCode.provider),
        ('rate_limit_error', 'slow', AIErrorCode.rateLimited),
      ]) {
        final body = _claudeError(type, message);
        expect(
            (await errorOf(() =>
                    ClaudeProvider(transport: FakeTransport.reply(body))
                        .complete(_hi)))
                .code,
            code);
        expect(
            (await errorOf(() => ClaudeProvider(
                        transport: FakeTransport.reply('data: $body\n\n'))
                    .stream(_hi)
                    .toList()))
                .code,
            code);
      }
    });

    test('a 200 stream reply that is not an event stream is interrupted',
        () async {
      final error = await errorOf(() =>
          ClaudeProvider(transport: FakeTransport.reply(_claudeMessage()))
              .stream(_hi)
              .toList());
      expect(error.code, AIErrorCode.streamInterrupted);
    });
  });

  test('the timeout covers the key function, and its AIError passes through',
      () async {
    const mine = AIError(AIErrorCode.permissionDenied, 'mine');
    for (final stream in [false, true]) {
      for (final (key, matcher) in [
        (
          () => Completer<String?>().future,
          isA<AIError>().having((e) => e.code, 'code', AIErrorCode.timeout)
        ),
        (() async => throw mine, same(mine)),
      ]) {
        final transport = FakeTransport.reply('');
        for (final provider in <LLMProvider>[
          ClaudeProvider(apiKey: key, timeoutMs: 20, transport: transport),
          OpenAICompatibleProvider(
              baseUrl: 'https://example.test/v1',
              apiKey: key,
              timeoutMs: 20,
              transport: transport),
        ]) {
          await expectLater(
              stream ? provider.stream(_hi).toList() : provider.complete(_hi),
              throwsA(matcher));
        }
        expect(transport.requests, isEmpty);
      }
    }
  });

  test('the fake counts a tool result once and waits before failing', () async {
    final reply = await const FakeLLMProvider(delayMs: 0)
        .complete(const LLMRequest(model: 'm', messages: [
      LLMMessage(
          role: MessageRole.tool,
          parts: [TextPart('theme set')],
          toolCallResult:
              ToolCallResult(toolCallId: 'a', content: 'theme set')),
    ]));
    expect(reply.tokenUsage?.promptTokens, 2);
    const failing = FakeLLMProvider(delayMs: 40, failWith: AIErrorCode.network);
    for (final run in [
      () => failing.complete(_hi),
      () => failing.stream(_hi).toList(),
    ]) {
      final watch = Stopwatch()..start();
      final error = await errorOf(run);
      expect(watch.elapsedMilliseconds, greaterThanOrEqualTo(35));
      expect(error.message, 'The fake provider was told to fail');
    }
  });
}
