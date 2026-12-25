import 'dart:async';

import 'package:syzygy_ai_flutter/syzygy_ai_flutter.dart';
import 'package:test/test.dart';

import 'support/fake_server.dart';

Matcher failsWith(String code) =>
    throwsA(isA<AIError>().having((e) => e.code, 'code', code));

/// Returns the scripted responses in order, repeating the last one.
class _Scripted implements LLMProvider {
  _Scripted(this.responses);

  final List<Future<LLMResponse> Function()> responses;
  final List<LLMRequest> requests = [];

  @override
  Future<LLMResponse> complete(LLMRequest request) {
    requests.add(request);
    final i = requests.length - 1;
    return responses[i < responses.length ? i : responses.length - 1]();
  }

  @override
  Stream<LLMStreamEvent> stream(LLMRequest request) => const Stream.empty();
}

Future<LLMResponse> Function() _says(LLMResponse response) =>
    () async => response;

const _done =
    LLMResponse(parts: [TextPart('done')], finishReason: FinishReason.stop);

LLMResponse _calls(List<ToolCall> calls, {FinishReason? finish}) => LLMResponse(
      toolCalls: calls,
      finishReason: finish ?? FinishReason.toolCall,
      tokenUsage: const TokenUsage(
          promptTokens: 1,
          completionTokens: 1,
          totalTokens: 2,
          cachedPromptTokens: 1),
    );

const _add = ToolCall(id: 'c', name: 'add', arguments: {});

void main() {
  Agent agent(LLMProvider provider, {ToolApprover? approve}) =>
      Agent(provider: provider, model: 'm', approve: approve);

  TestTool tool([Future<ToolResult> Function(JsonMap)? run]) =>
      TestTool('add', run ?? (_) async => const ToolResult(output: 'sum'));

  test('runs calls in order and sums usage', () async {
    final order = <int>[];
    final add = tool((args) async {
      order.add(args['n']!.intValue!);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      order.add(-args['n']!.intValue!);
      return const ToolResult(output: 'x', metadata: {'k': 'v'});
    });
    final provider = _Scripted([
      _says(_calls([
        ToolCall(id: '1', name: 'add', arguments: {'n': const JsonNumber(1)}),
        ToolCall(id: '2', name: 'add', arguments: {'n': const JsonNumber(2)}),
      ])),
      _says(_calls([
        ToolCall(id: '3', name: 'add', arguments: {'n': const JsonNumber(3)}),
      ])),
      _says(_done),
    ]);
    final result =
        await agent(provider).run(AgentRequest(input: 'go', tools: [add]));
    expect(order, [1, -1, 2, -2, 3, -3]);
    expect(result.tokenUsage!.totalTokens, 4);
    expect(result.tokenUsage!.cachedPromptTokens, 2);
    expect(result.steps.first.result.metadata, {'k': 'v'});
    expect(provider.requests.first.tools.single.name, 'add');
  });

  test('sends the system prompt and history; keeps only history', () async {
    final provider = _Scripted([_says(_done)]);
    final result =
        await Agent(provider: provider, model: 'm', systemPrompt: 's')
            .run(AgentRequest(input: 'now', history: [
      LLMMessage.fromText(MessageRole.user, 'before'),
    ]));
    expect(provider.requests.single.messages.map((m) => m.text),
        ['s', 'before', 'now']);
    expect(result.messages.map((m) => m.text), ['before', 'now', 'done']);
    expect(result.tokenUsage, isNull);
  });

  test('length and contentFilter run no tools', () async {
    for (final entry in {
      FinishReason.length: AgentStopReason.length,
      FinishReason.contentFilter: AgentStopReason.contentFilter,
    }.entries) {
      final add = tool();
      final result = await agent(_Scripted([
        _says(_calls([_add], finish: entry.key)),
      ])).run(AgentRequest(input: 'go', tools: [add]));
      expect(result.stopReason, entry.value);
      expect(result.steps.single.status, AgentStepStatus.skipped);
      expect(result.messages.last.role, MessageRole.tool);
      expect(add.runs, 0);

      final plain = await agent(_Scripted([
        _says(LLMResponse(finishReason: entry.key)),
      ])).run(AgentRequest(input: 'go'));
      expect(plain.stopReason, entry.value);
    }
  });

  test('invalid arguments and error results', () async {
    final add =
        tool((_) async => const ToolResult(output: 'no', isError: true));
    final result = await agent(_Scripted([
      _says(_calls([
        const ToolCall(
            id: '1', name: 'add', arguments: {}, invalidArguments: '{'),
        _add,
      ])),
      _says(_done),
    ])).run(AgentRequest(input: 'go', tools: [add]));
    expect(result.steps.map((s) => s.status),
        [AgentStepStatus.invalidArguments, AgentStepStatus.error]);
    expect(add.runs, 1);
  });

  test('approval allows, and a throwing approver denies', () async {
    for (final allowed in [true, false]) {
      final add = TestTool('add', (_) async => const ToolResult(output: 'sum'),
          requiresApproval: true);
      final result = await agent(
        _Scripted([
          _says(_calls([_add])),
          _says(_done)
        ]),
        approve: (_) async => allowed ? true : throw StateError('no UI'),
      ).run(AgentRequest(input: 'go', tools: [add]));
      expect(result.steps.single.status,
          allowed ? AgentStepStatus.ok : AgentStepStatus.denied);
    }
  });

  test('tool result texts are exact, and bad arguments go back as {}',
      () async {
    final slow =
        TestTool('slow', (_) => Completer<ToolResult>().future, timeoutMs: 10);
    final gated = TestTool('gated', (_) async => const ToolResult(output: 'x'),
        requiresApproval: true);
    final add = tool((_) => throw StateError('secret'));
    ToolCall named(String name, [String? invalid]) => ToolCall(
        id: name, name: name, arguments: {}, invalidArguments: invalid);
    final provider = _Scripted([
      _says(_calls([
        named('missing'),
        named('add', '{'),
        named('gated'),
        named('slow'),
        named('add'),
      ])),
      _says(_done),
    ]);
    final result = await agent(provider)
        .run(AgentRequest(input: 'go', tools: [add, slow, gated]));
    expect(result.steps.map((s) => s.result.output), [
      'Unknown tool: missing',
      'Invalid tool arguments',
      'Tool call was denied',
      'Tool execution timed out',
      'Tool execution failed',
    ]);
    final skipped = await agent(_Scripted([
      _says(_calls([_add])),
    ])).run(AgentRequest(input: 'go', tools: [add], maxSteps: 1));
    expect(skipped.steps.single.result.output, 'Tool was not run');
  });

  test('provider errors keep their code', () async {
    await expectLater(
        agent(_Scripted([
          () async => throw const AIError(AIErrorCode.rateLimited, 'later'),
        ])).run(AgentRequest(input: 'go')),
        failsWith(AIErrorCode.rateLimited));
    await expectLater(
        agent(_Scripted([() async => throw StateError('bug')]))
            .run(AgentRequest(input: 'go')),
        failsWith(AIErrorCode.provider));
  });

  test('the run timeout covers the model and the tools', () async {
    final never = _Scripted([() => Completer<LLMResponse>().future]);
    await expectLater(
        agent(never).run(AgentRequest(input: 'go', timeoutMs: 50)),
        failsWith(AIErrorCode.timeout));
    expect(never.requests.single.cancellationToken!.isCancelled, isTrue);

    final add = tool((_) => Completer<ToolResult>().future);
    await expectLater(
        agent(_Scripted([
          _says(_calls([_add]))
        ])).run(AgentRequest(input: 'go', tools: [add], timeoutMs: 50)),
        failsWith(AIErrorCode.timeout));
  });

  test('an already cancelled token makes no model call', () async {
    final provider = _Scripted([_says(_done)]);
    final token = AICancellationToken()..cancel();
    await expectLater(
        agent(provider)
            .run(AgentRequest(input: 'go', cancellationToken: token)),
        failsWith(AIErrorCode.cancelled));
    expect(provider.requests, isEmpty);
  });
}
