import '../../types/cancellation_token.dart';
import '../llm/llm_request.dart';
import 'agent_tool.dart';

class AgentRequest {
  final String input;
  final List<AgentTool> tools;

  /// Earlier messages of the conversation, sent before [input].
  final List<LLMMessage> history;

  /// Maximum number of model calls.
  ///
  /// Defaults to 10. Values less than 1 are clamped to 1.
  final int maxSteps;

  /// Once this many tokens have been used, no further tools are run.
  /// It has no effect when the provider reports no usage.
  final int? maxTotalTokens;

  /// Time limit for the whole run.
  final int? timeoutMs;
  final Map<String, String> metadata;

  /// Cancels the run.
  final AICancellationToken? cancellationToken;

  AgentRequest({
    required this.input,
    this.tools = const [],
    this.history = const [],
    int maxSteps = 10,
    this.maxTotalTokens,
    this.timeoutMs,
    this.metadata = const {},
    this.cancellationToken,
  }) : maxSteps = maxSteps < 1 ? 1 : maxSteps;
}
