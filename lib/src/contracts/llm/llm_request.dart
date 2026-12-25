import '../../types/cancellation_token.dart';
import '../../types/json_value.dart';
import 'content_part.dart';
import 'tool_call.dart';
import 'tool_call_result.dart';
import 'tool_definition.dart';

enum MessageRole { system, user, assistant, tool }

class LLMMessage {
  final MessageRole role;
  final List<ContentPart> parts;
  final List<ToolCall> toolCalls;
  final ToolCallResult? toolCallResult;

  const LLMMessage({
    required this.role,
    this.parts = const [],
    this.toolCalls = const [],
    this.toolCallResult,
  });

  /// A message with a single text part.
  LLMMessage.fromText(this.role, String text)
      : parts = [TextPart(text)],
        toolCalls = const [],
        toolCallResult = null;

  /// The `tool` message answering a tool call.
  const LLMMessage.toolResult(ToolCallResult result)
      : role = MessageRole.tool,
        parts = const [],
        toolCalls = const [],
        toolCallResult = result;

  /// The text parts joined together. Other parts are ignored.
  String get text => parts.whereType<TextPart>().map((p) => p.text).join();
}

/// Which tool the model may or must call.
sealed class ToolChoice {
  const ToolChoice();
  const factory ToolChoice.auto() = ToolChoiceAuto;
  const factory ToolChoice.none() = ToolChoiceNone;
  const factory ToolChoice.required() = ToolChoiceRequired;
  const factory ToolChoice.tool(String name) = ToolChoiceTool;
}

final class ToolChoiceAuto extends ToolChoice {
  const ToolChoiceAuto();
}

final class ToolChoiceNone extends ToolChoice {
  const ToolChoiceNone();
}

final class ToolChoiceRequired extends ToolChoice {
  const ToolChoiceRequired();
}

final class ToolChoiceTool extends ToolChoice {
  const ToolChoiceTool(this.name);
  final String name;
}

/// The format the model's answer must have.
sealed class ResponseFormat {
  const ResponseFormat();
  const factory ResponseFormat.text() = ResponseFormatText;
  const factory ResponseFormat.jsonObject() = ResponseFormatJsonObject;
  const factory ResponseFormat.jsonSchema({
    required String name,
    required JsonMap schema,
    bool strict,
  }) = ResponseFormatJsonSchema;
}

final class ResponseFormatText extends ResponseFormat {
  const ResponseFormatText();
}

final class ResponseFormatJsonObject extends ResponseFormat {
  const ResponseFormatJsonObject();
}

final class ResponseFormatJsonSchema extends ResponseFormat {
  const ResponseFormatJsonSchema({
    required this.name,
    required this.schema,
    this.strict = false,
  });
  final String name;
  final JsonMap schema;
  final bool strict;
}

class LLMRequest {
  final List<LLMMessage> messages;
  final String model;
  final double? temperature;
  final int? maxTokens;
  final double? topP;
  final List<String> stopSequences;

  /// Tools the model may call.
  final List<ToolDefinition> tools;
  final ToolChoice? toolChoice;
  final ResponseFormat? responseFormat;

  /// Overrides the provider's timeout for this request.
  final int? timeoutMs;
  final String? requestId;
  final String? correlationId;

  /// Cancels this request.
  final AICancellationToken? cancellationToken;

  const LLMRequest({
    required this.messages,
    required this.model,
    this.temperature,
    this.maxTokens,
    this.topP,
    this.stopSequences = const [],
    this.tools = const [],
    this.toolChoice,
    this.responseFormat,
    this.timeoutMs,
    this.requestId,
    this.correlationId,
    this.cancellationToken,
  });
}
