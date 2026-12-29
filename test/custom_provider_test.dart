import 'dart:async';

import 'package:syzygy_ai_flutter/syzygy_ai_flutter.dart';
import 'package:test/test.dart';

import 'support/fake_transport.dart';

CustomLLMProvider custom(FakeTransport transport,
        {String url = 'https://example.test/chat', int timeoutMs = 1000}) =>
    CustomLLMProvider(
      CustomLLMSpec(
        buildRequest: (request, {required stream}) => CustomHttpRequest(
          url: url,
          headers: {'Authorization': 'Bearer tok-test-123'},
          body: '${request.messages.last.text}|$stream',
        ),
        readResponse: (body) => body == 'bad'
            ? throw const FormatException('bad')
            : LLMResponse(parts: [TextPart(body)]),
        newStreamReader: () {
          final text = StringBuffer();
          return (line) {
            if (line.isEmpty) return const [];
            if (line == 'end') {
              return [
                StreamDone(LLMResponse(parts: [TextPart('$text')]))
              ];
            }
            text.write(line);
            return [TextDelta(line)];
          };
        },
      ),
      timeoutMs: timeoutMs,
      transport: transport,
    );

final hi = LLMRequest(
    model: 'm', messages: [LLMMessage.fromText(MessageRole.user, 'hi')]);

void main() {
  test('sends the built request and reads the reply', () async {
    final transport = FakeTransport.reply('hello');
    final response = await custom(transport).complete(hi);
    expect(response.content, 'hello');
    final sent = transport.requests.single;
    expect('${sent.url}', 'https://example.test/chat');
    expect(sent.headers['authorization'], 'Bearer tok-test-123');
    expect(sent.headers['content-type'], 'application/json');
    expect(String.fromCharCodes(sent.body), 'hi|false');
  });

  test('reads stream lines, one reader per stream', () async {
    final provider = custom(FakeTransport.reply('ab\n\ncd\r\nend\nignored'));
    for (var i = 0; i < 2; i++) {
      final events = await provider.stream(hi).toList();
      expect(events.whereType<TextDelta>().map((e) => e.text), ['ab', 'cd']);
      expect((events.last as StreamDone).response.content, 'abcd');
    }
  });

  test('a stream that ends early is stream_interrupted', () async {
    final error = await errorOf(
        () => custom(FakeTransport.reply('ab\n')).stream(hi).toList());
    expect(error.code, AIErrorCode.streamInterrupted);
  });

  test('maps HTTP errors and hides header secrets', () async {
    final transport = FakeTransport.reply(
        '{"error":{"message":"bad tok-test-123"}}',
        status: 401);
    final error = await errorOf(() => custom(transport).complete(hi));
    expect(error.code, AIErrorCode.authentication);
    expect('$error', isNot(contains('tok-test-123')));
  });

  test('HTTP 408 is timeout', () async {
    final error = await errorOf(
        () => custom(FakeTransport.reply('', status: 408)).complete(hi));
    expect(error.code, AIErrorCode.timeout);
  });

  test('applies the https rule', () async {
    final transport = FakeTransport.reply('x');
    final error = await errorOf(
        () => custom(transport, url: 'http://example.test/chat').complete(hi));
    expect(error.code, AIErrorCode.invalidRequest);
    expect(transport.requests, isEmpty);
    await custom(transport, url: 'http://127.0.0.1:1/chat').complete(hi);
    expect(transport.requests, hasLength(1));
  });

  test('times out and aborts', () async {
    final transport =
        FakeTransport((_) => Completer<AITransportResponse>().future);
    final error =
        await errorOf(() => custom(transport, timeoutMs: 20).complete(hi));
    expect(error.code, AIErrorCode.timeout);
    await Future<void>.delayed(Duration.zero);
    expect(transport.aborted, isTrue);
  });

  test('a reader that throws is invalid_response', () async {
    final error =
        await errorOf(() => custom(FakeTransport.reply('bad')).complete(hi));
    expect(error.code, AIErrorCode.invalidResponse);
  });

  test('a network failure is reported', () async {
    final transport = FakeTransport((_) => throw StateError('down'));
    final error = await errorOf(() => custom(transport).complete(hi));
    expect(error.code, AIErrorCode.network);
  });
}
