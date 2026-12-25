import '../llm/llm_request.dart';
import '../llm/llm_response.dart';
import 'agent_step.dart';

enum AgentStopReason { completed, maxSteps, tokenLimit, length, contentFilter }

class AgentResult {
  /// The text of the last response.
  final String finalAnswer;
  final List<AgentStep> steps;

  /// Usage summed over all model calls.
  final TokenUsage? tokenUsage;
  final AgentStopReason stopReason;

  /// The full transcript without the system prompt. Pass it as
  /// `AgentRequest.history` to continue the conversation.
  final List<LLMMessage> messages;

  const AgentResult({
    required this.finalAnswer,
    this.steps = const [],
    this.tokenUsage,
    this.stopReason = AgentStopReason.completed,
    this.messages = const [],
  });
}
