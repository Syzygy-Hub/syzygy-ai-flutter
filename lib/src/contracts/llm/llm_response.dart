import 'content_part.dart';
import 'tool_call.dart';

class TokenUsage {
  final int promptTokens;
  final int completionTokens;
  final int totalTokens;
  final int? cachedPromptTokens;
  final int? reasoningTokens;
  const TokenUsage({
    required this.promptTokens,
    required this.completionTokens,
    required this.totalTokens,
    this.cachedPromptTokens,
    this.reasoningTokens,
  });

  /// The sum of both usages.
  TokenUsage operator +(TokenUsage other) => TokenUsage(
        promptTokens: promptTokens + other.promptTokens,
        completionTokens: completionTokens + other.completionTokens,
        totalTokens: totalTokens + other.totalTokens,
        cachedPromptTokens: _add(cachedPromptTokens, other.cachedPromptTokens),
        reasoningTokens: _add(reasoningTokens, other.reasoningTokens),
      );

  static int? _add(int? a, int? b) =>
      a == null && b == null ? null : (a ?? 0) + (b ?? 0);
}

enum FinishReason { stop, length, toolCall, contentFilter, error, unknown }

class LLMResponse {
  final List<ContentPart> parts;
  final List<ToolCall> toolCalls;
  final FinishReason? finishReason;

  /// The finish reason exactly as the provider sent it.
  final String? rawFinishReason;
  final TokenUsage? tokenUsage;
  final String? providerName;
  final String? modelName;
  final String? id;

  const LLMResponse({
    this.parts = const [],
    this.toolCalls = const [],
    this.finishReason,
    this.rawFinishReason,
    this.tokenUsage,
    this.providerName,
    this.modelName,
    this.id,
  });

  /// The text parts joined together.
  String get content => parts.whereType<TextPart>().map((p) => p.text).join();
}
