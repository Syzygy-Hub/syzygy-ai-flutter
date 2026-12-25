import '../contracts/ai_error.dart';
import '../contracts/llm/content_part.dart';
import '../contracts/llm/llm_request.dart';
import '../contracts/llm/llm_response.dart';
import '../contracts/llm/tool_call.dart';
import '../types/json_value.dart';

/// Request and response mapping for the Chat Completions wire format.

Map<String, Object?> requestBody(
  LLMRequest request, {
  required String maxTokensField,
  required bool stream,
  required bool includeUsageInStream,
}) {
  final choice = request.toolChoice;
  final format = request.responseFormat;
  return {
    'model': request.model,
    'messages': [for (final m in request.messages) _message(m)],
    if (request.temperature != null) 'temperature': request.temperature,
    if (request.topP != null) 'top_p': request.topP,
    if (request.stopSequences.isNotEmpty) 'stop': request.stopSequences,
    if (request.maxTokens != null) maxTokensField: request.maxTokens,
    if (request.tools.isNotEmpty)
      'tools': [
        for (final tool in request.tools)
          {
            'type': 'function',
            'function': {
              'name': tool.name,
              'description': tool.description,
              'parameters': JsonObject(tool.inputSchema).toDart(),
            },
          },
      ],
    if (choice != null)
      'tool_choice': switch (choice) {
        ToolChoiceAuto() => 'auto',
        ToolChoiceNone() => 'none',
        ToolChoiceRequired() => 'required',
        ToolChoiceTool(name: final name) => {
            'type': 'function',
            'function': {'name': name},
          },
      },
    if (format != null && format is! ResponseFormatText)
      'response_format': switch (format) {
        ResponseFormatJsonSchema(
          name: final name,
          schema: final schema,
          strict: final strict
        ) =>
          {
            'type': 'json_schema',
            'json_schema': {
              'name': name,
              'schema': JsonObject(schema).toDart(),
              'strict': strict,
            },
          },
        _ => {'type': 'json_object'},
      },
    if (stream) 'stream': true,
    if (stream && includeUsageInStream)
      'stream_options': {'include_usage': true},
  };
}

Map<String, Object?> _message(LLMMessage message) {
  if (message.role == MessageRole.tool) {
    final result = message.toolCallResult;
    if (result == null) {
      throw const AIError(
          AIErrorCode.invalidRequest, 'A tool message needs a toolCallResult');
    }
    return {
      'role': 'tool',
      'tool_call_id': result.toolCallId,
      'content': result.content,
    };
  }
  final parts = message.parts.where((p) => p is! ThinkingPart).toList();
  final calls =
      message.role == MessageRole.assistant ? message.toolCalls : const [];
  final Object? content;
  if (parts.isEmpty) {
    content = calls.isEmpty ? '' : null;
  } else if (parts case [TextPart(text: final text)]) {
    content = text.isEmpty && calls.isNotEmpty ? null : text;
  } else {
    content = [for (final part in parts) _part(part)];
  }
  return {
    'role': message.role.name,
    'content': content,
    if (calls.isNotEmpty)
      'tool_calls': [
        for (final ToolCall call in calls)
          {
            'id': call.id,
            'type': 'function',
            'function': {
              'name': call.name,
              'arguments': JsonObject(call.arguments).stringify(),
            },
          },
      ],
  };
}

Map<String, Object?> _part(ContentPart part) => switch (part) {
      TextPart(text: final text) => {'type': 'text', 'text': text},
      ImagePart(url: final url, data: final data, mimeType: final mime) => {
          'type': 'image_url',
          'image_url': {'url': url ?? 'data:$mime;base64,$data'},
        },
      FilePart(data: final data, mimeType: final mime, filename: final name) =>
        {
          'type': 'file',
          'file': {
            if (name != null) 'filename': name,
            'file_data': 'data:$mime;base64,$data',
          },
        },
      // Filtered out before this point.
      ThinkingPart() => throw StateError('Thinking parts are not sent'),
    };

FinishReason finishReasonFrom(String raw) => switch (raw) {
      'stop' => FinishReason.stop,
      'length' => FinishReason.length,
      'tool_calls' || 'function_call' => FinishReason.toolCall,
      'content_filter' => FinishReason.contentFilter,
      _ => FinishReason.unknown,
    };

TokenUsage? usageFrom(Object? json) {
  if (json is! Map) return null;
  int? read(Object? v) => v is num ? v.toInt() : null;
  final prompt = read(json['prompt_tokens']) ?? 0;
  final completion = read(json['completion_tokens']) ?? 0;
  final promptDetails = json['prompt_tokens_details'];
  final completionDetails = json['completion_tokens_details'];
  return TokenUsage(
    promptTokens: prompt,
    completionTokens: completion,
    totalTokens: read(json['total_tokens']) ?? prompt + completion,
    cachedPromptTokens:
        promptDetails is Map ? read(promptDetails['cached_tokens']) : null,
    reasoningTokens: completionDetails is Map
        ? read(completionDetails['reasoning_tokens'])
        : null,
  );
}

/// Reasoning text of a message or delta, under either field name.
String? reasoningFrom(Map<Object?, Object?> json) {
  for (final key in const ['reasoning_content', 'reasoning']) {
    final value = json[key];
    if (value is String && value.isNotEmpty) return value;
  }
  return null;
}

LLMResponse responseFrom(Object? json, {required String providerName}) {
  Never invalid() => throw const AIError(
      AIErrorCode.invalidResponse, 'The response is not a chat completion');
  if (json is! Map) invalid();
  final choices = json['choices'];
  if (choices is! List || choices.isEmpty) invalid();
  final choice = choices.first;
  if (choice is! Map) invalid();
  final message = choice['message'];
  if (message is! Map) invalid();

  final reasoning = reasoningFrom(message);
  final content = message['content'];
  final rawCalls = message['tool_calls'];
  final calls = <ToolCall>[];
  if (rawCalls is List) {
    for (var i = 0; i < rawCalls.length; i++) {
      final call = rawCalls[i];
      if (call is! Map) invalid();
      final function = call['function'];
      if (function is! Map) invalid();
      final name = function['name'];
      if (name is! String) invalid();
      final id = call['id'];
      calls.add(ToolCall.fromRawArguments(
        id: id is String && id.isNotEmpty ? id : 'call_$i',
        name: name,
        raw: argumentText(function['arguments']),
      ));
    }
  }
  final finish = choice['finish_reason'];
  final model = json['model'];
  final id = json['id'];
  return LLMResponse(
    parts: [
      if (reasoning != null) ThinkingPart(reasoning),
      if (content is String && content.isNotEmpty) TextPart(content),
    ],
    toolCalls: calls,
    finishReason: finish is String ? finishReasonFrom(finish) : null,
    rawFinishReason: finish is String ? finish : null,
    tokenUsage: usageFrom(json['usage']),
    providerName: providerName,
    modelName: model is String ? model : null,
    id: id is String ? id : null,
  );
}

/// Arguments are a JSON string, but some servers send an object.
String argumentText(Object? arguments) {
  if (arguments == null) return '';
  if (arguments is String) return arguments;
  return JsonValue.from(arguments).stringify();
}
