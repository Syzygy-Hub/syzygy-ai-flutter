import 'dart:async';

import '../contracts/agent/agent_protocol.dart';
import '../contracts/agent/agent_request.dart';
import '../contracts/agent/agent_result.dart';
import '../contracts/agent/agent_step.dart';
import '../contracts/agent/agent_tool.dart';
import '../contracts/ai_error.dart';
import '../contracts/llm/llm_provider.dart';
import '../contracts/llm/llm_request.dart';
import '../contracts/llm/llm_response.dart';
import '../contracts/llm/tool_call.dart';
import '../contracts/llm/tool_call_result.dart';
import '../types/cancellation_token.dart';

/// Decides whether a tool that requires approval may run.
typedef ToolApprover = Future<bool> Function(ToolCall call);

/// Runs a model and its tool calls until the model answers.
///
/// Tools run one at a time. A tool that times out or whose run is cancelled
/// cannot be stopped by Dart; its eventual result is ignored.
class Agent implements AgentProtocol {
  Agent({
    required this.provider,
    required this.model,
    this.systemPrompt,
    this.approve,
  });

  final LLMProvider provider;
  final String model;
  final String? systemPrompt;
  final ToolApprover? approve;

  @override
  Future<AgentResult> run(AgentRequest request) async {
    // Cancelled by the caller or by the run timeout.
    final token = AICancellationToken();
    var timedOut = false;
    final unlink = request.cancellationToken?.onCancel(token.cancel);
    final limit = request.timeoutMs;
    final timer = limit == null
        ? null
        : Timer(Duration(milliseconds: limit), () {
            timedOut = true;
            token.cancel();
          });
    AIError stopped() => timedOut
        ? const AIError(AIErrorCode.timeout, 'Agent run timed out')
        : const AIError(AIErrorCode.cancelled, 'Cancelled');
    try {
      return await _run(request, token, stopped);
    } finally {
      timer?.cancel();
      unlink?.call();
    }
  }

  Future<AgentResult> _run(
    AgentRequest request,
    AICancellationToken token,
    AIError Function() stopped,
  ) async {
    final messages = <LLMMessage>[
      ...request.history,
      LLMMessage.fromText(MessageRole.user, request.input),
    ];
    final system = systemPrompt;
    final tools = {
      for (final tool in request.tools) tool.definition.name: tool,
    };
    final steps = <AgentStep>[];
    TokenUsage? usage;

    for (var call = 1;; call++) {
      final llmRequest = LLMRequest(
        model: model,
        messages: [
          if (system != null && system.isNotEmpty)
            LLMMessage.fromText(MessageRole.system, system),
          ...messages,
        ],
        tools: [for (final tool in tools.values) tool.definition],
        cancellationToken: token,
      );

      final LLMResponse response;
      try {
        response =
            await _guard(token, stopped, () => provider.complete(llmRequest));
      } on AIError {
        // The provider sees the internal token, so report why it was cancelled.
        if (token.isCancelled) throw stopped();
        rethrow;
      } catch (e) {
        throw AIError(AIErrorCode.provider, 'Provider failed', cause: e);
      }

      final turnUsage = response.tokenUsage;
      if (turnUsage != null) {
        final total = usage;
        usage = total == null ? turnUsage : total + turnUsage;
      }
      messages.add(LLMMessage(
        role: MessageRole.assistant,
        parts: response.parts,
        toolCalls: response.toolCalls,
      ));

      AgentResult finish(AgentStopReason reason) => AgentResult(
            finalAnswer: response.content,
            steps: List.unmodifiable(steps),
            tokenUsage: usage,
            stopReason: reason,
            messages: List.unmodifiable(messages),
          );

      final cutShort = switch (response.finishReason) {
        FinishReason.length => AgentStopReason.length,
        FinishReason.contentFilter => AgentStopReason.contentFilter,
        _ => null,
      };
      if (response.toolCalls.isEmpty) {
        return finish(cutShort ?? AgentStopReason.completed);
      }

      final maxTokens = request.maxTotalTokens;
      final stop = cutShort ??
          (call >= request.maxSteps
              ? AgentStopReason.maxSteps
              : maxTokens != null && (usage?.totalTokens ?? 0) >= maxTokens
                  ? AgentStopReason.tokenLimit
                  : null);

      for (final toolCall in response.toolCalls) {
        final step = stop != null
            ? _step(toolCall, AgentStepStatus.skipped, 'Tool was not run')
            : await _runTool(toolCall, tools[toolCall.name], token, stopped);
        steps.add(step);
        messages.add(LLMMessage.toolResult(ToolCallResult(
          toolCallId: toolCall.id,
          content: step.result.output,
          isError: step.result.isError,
        )));
      }
      if (stop != null) return finish(stop);
    }
  }

  Future<AgentStep> _runTool(
    ToolCall call,
    AgentTool? tool,
    AICancellationToken token,
    AIError Function() stopped,
  ) async {
    if (token.isCancelled) throw stopped();
    if (tool == null) {
      return _step(
          call, AgentStepStatus.notFound, 'Unknown tool: ${call.name}');
    }
    if (call.invalidArguments != null) {
      return _step(
          call, AgentStepStatus.invalidArguments, 'Invalid tool arguments');
    }
    if (tool.requiresApproval) {
      final approver = approve;
      var approved = false;
      if (approver != null) {
        try {
          approved = await _guard(token, stopped, () => approver(call));
        } catch (_) {
          // A failing approver denies; cancellation still ends the run.
          if (token.isCancelled) throw stopped();
        }
      }
      if (!approved) {
        return _step(call, AgentStepStatus.denied, 'Tool call was denied');
      }
    }
    var expired = false;
    try {
      final result = await _guard(token, stopped, () {
        final running = tool.execute(call.arguments);
        if (tool.timeoutMs <= 0) return running;
        return running.timeout(
          Duration(milliseconds: tool.timeoutMs),
          onTimeout: () {
            expired = true;
            return const ToolResult(
                output: 'Tool execution timed out', isError: true);
          },
        );
      });
      final status = expired
          ? AgentStepStatus.timeout
          : result.isError
              ? AgentStepStatus.error
              : AgentStepStatus.ok;
      return AgentStep(toolCall: call, result: result, status: status);
    } catch (_) {
      if (token.isCancelled) throw stopped();
      // The exception text may hold secrets, so the model never sees it.
      return _step(call, AgentStepStatus.error, 'Tool execution failed');
    }
  }

  static AgentStep _step(
          ToolCall call, AgentStepStatus status, String message) =>
      AgentStep(
        toolCall: call,
        result: ToolResult(output: message, isError: true),
        status: status,
      );

  /// Runs [action], failing as soon as [token] is cancelled.
  static Future<T> _guard<T>(
    AICancellationToken token,
    AIError Function() stopped,
    Future<T> Function() action,
  ) {
    if (token.isCancelled) return Future.error(stopped());
    final completer = Completer<T>();
    final remove = token.onCancel(() {
      if (!completer.isCompleted) completer.completeError(stopped());
    });
    Future<T>.sync(action).then(
      (value) {
        if (!completer.isCompleted) completer.complete(value);
      },
      onError: (Object error, StackTrace stack) {
        if (!completer.isCompleted) completer.completeError(error, stack);
      },
    );
    return completer.future.whenComplete(remove);
  }
}
