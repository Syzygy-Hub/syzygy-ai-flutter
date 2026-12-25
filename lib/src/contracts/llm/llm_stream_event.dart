import 'llm_response.dart';
import 'tool_call.dart';

/// An event of [LLMProvider.stream].
///
/// A successful stream has exactly one [StreamDone], which is last. Every
/// [ToolCallEnd] comes before it, in index order. A failed stream ends with an
/// `AIError` and has no [StreamDone]. Cancelling the subscription aborts the
/// request.
sealed class LLMStreamEvent {
  const LLMStreamEvent();
}

final class TextDelta extends LLMStreamEvent {
  const TextDelta(this.text);
  final String text;
}

final class ThinkingDelta extends LLMStreamEvent {
  const ThinkingDelta(this.text);
  final String text;
}

final class ToolCallStart extends LLMStreamEvent {
  const ToolCallStart(
      {required this.index, required this.id, required this.name});
  final int index;
  final String id;
  final String name;
}

final class ToolCallDelta extends LLMStreamEvent {
  const ToolCallDelta({required this.index, required this.argumentsDelta});
  final int index;
  final String argumentsDelta;
}

final class ToolCallEnd extends LLMStreamEvent {
  const ToolCallEnd({required this.index, required this.toolCall});
  final int index;
  final ToolCall toolCall;
}

final class UsageEvent extends LLMStreamEvent {
  const UsageEvent(this.tokenUsage);
  final TokenUsage tokenUsage;
}

/// The last event, carrying the complete response.
final class StreamDone extends LLMStreamEvent {
  const StreamDone(this.response);
  final LLMResponse response;
}
