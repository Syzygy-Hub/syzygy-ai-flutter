import 'package:syzygy_ai_flutter/syzygy_ai_flutter.dart';
import 'package:test/test.dart';

import 'support/fake_transport.dart';

LLMRequest ask(String text, {AICancellationToken? token}) => LLMRequest(
      model: 'any',
      messages: [LLMMessage.fromText(MessageRole.user, text)],
      cancellationToken: token,
    );

const fake = FakeLLMProvider(delayMs: 0);

void main() {
  const demo = 'This is a demo reply. No AI service is connected.';

  for (final (input, reply, theme) in [
    ('Turn on DARK Mode please', 'Switching to dark mode.', 'dark'),
    ('light mode', 'Switching to light mode.', 'light'),
    ('hello', demo, null),
  ]) {
    test('answers "$input"', () async {
      final response = await fake.complete(ask(input));
      expect(response.content, reply);
      expect(response.id, 'fake-1');
      expect(response.modelName, 'fake');
      expect(response.providerName, 'fake');
      if (theme == null) {
        expect(response.toolCalls, isEmpty);
        expect(response.finishReason, FinishReason.stop);
      } else {
        final call = response.toolCalls.single;
        expect(call.id, 'fake-call-1');
        expect(call.name, 'set_theme');
        expect(call.arguments['theme']?.stringValue, theme);
        expect(response.finishReason, FinishReason.toolCall);
      }
    });
  }

  test('usage counts words and repeats give the same reply', () async {
    final first = await fake.complete(ask('one two three'));
    final second = await fake.complete(ask('one two three'));
    expect(first.tokenUsage?.promptTokens, 3);
    expect(first.tokenUsage?.completionTokens, 10);
    expect(first.tokenUsage?.totalTokens, 13);
    expect(second.content, first.content);
  });

  test('usage counts the words of all messages', () async {
    final response = await fake.complete(LLMRequest(model: 'm', messages: [
      LLMMessage.fromText(MessageRole.system, 'be brief'),
      LLMMessage.fromText(MessageRole.assistant, 'hello there friend'),
      const LLMMessage.toolResult(
          ToolCallResult(toolCallId: 'a', content: 'theme set')),
      LLMMessage.fromText(MessageRole.user, 'thanks'),
    ]));
    expect(response.tokenUsage?.promptTokens, 8);
  });

  test('a tool result gets "Done."', () async {
    final response =
        await fake.complete(const LLMRequest(model: 'm', messages: [
      LLMMessage.toolResult(
          ToolCallResult(toolCallId: 'fake-call-1', content: 'dark mode')),
    ]));
    expect(response.content, 'Done.');
    expect(response.toolCalls, isEmpty);
  });

  test('streams words, then the tool call, usage and done', () async {
    final events = await fake.stream(ask('dark mode')).toList();
    expect(events.whereType<TextDelta>().map((e) => e.text),
        ['Switching ', 'to ', 'dark ', 'mode.']);
    expect(events.skip(4).map((e) => e.runtimeType), [
      ToolCallStart,
      ToolCallDelta,
      ToolCallEnd,
      UsageEvent,
      StreamDone,
    ]);
    expect((events[5] as ToolCallDelta).argumentsDelta, '{"theme":"dark"}');
    expect((events.last as StreamDone).response.content,
        'Switching to dark mode.');
  });

  test('cancelling the token stops both calls', () async {
    const slow = FakeLLMProvider(delayMs: 20);
    final token = AICancellationToken();
    final seen = <LLMStreamEvent>[];
    final error = await errorOf(() async {
      await for (final event in slow.stream(ask('hi', token: token))) {
        seen.add(event);
        token.cancel();
      }
      return null;
    });
    expect(error.code, AIErrorCode.cancelled);
    expect(seen, hasLength(1));
    final completeError =
        await errorOf(() => slow.complete(ask('hi', token: token)));
    expect(completeError.code, AIErrorCode.cancelled);
  });

  test('cancelling the subscription stops the stream', () async {
    var count = 0;
    final subscription = const FakeLLMProvider(delayMs: 5)
        .stream(ask('hi'))
        .listen((_) => count++);
    await Future<void>.delayed(const Duration(milliseconds: 15));
    await subscription.cancel();
    final atCancel = count;
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(count, atCancel);
  });

  test('failWith fails both calls', () async {
    const failing =
        FakeLLMProvider(delayMs: 0, failWith: AIErrorCode.rateLimited);
    expect((await errorOf(() => failing.complete(ask('hi')))).code,
        AIErrorCode.rateLimited);
    expect((await errorOf(() => failing.stream(ask('hi')).toList())).code,
        AIErrorCode.rateLimited);
  });

  test('works with the agent', () async {
    final result = await Agent(provider: fake, model: 'm')
        .run(AgentRequest(input: 'dark mode', tools: [_Theme()]));
    expect(result.finalAnswer, 'Done.');
    expect(result.steps.single.status, AgentStepStatus.ok);
  });
}

class _Theme extends AgentTool {
  @override
  ToolDefinition get definition => const ToolDefinition(
      name: 'set_theme', description: 'Sets the theme', inputSchema: {});

  @override
  Future<ToolResult> execute(JsonMap arguments) async =>
      const ToolResult(output: 'ok');
}
