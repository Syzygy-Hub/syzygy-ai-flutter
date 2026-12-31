/// Request and response mapping for the Claude Messages API. Not exported.
library;

import 'dart:convert';

import '../contracts/ai_error.dart';
import '../contracts/llm/content_part.dart';
import '../contracts/llm/llm_request.dart';
import '../contracts/llm/llm_response.dart';
import '../contracts/llm/llm_stream_event.dart';
import '../contracts/llm/tool_call.dart';
import '../types/json_value.dart';
import 'http_errors.dart';
import 'http_llm_engine.dart';

const _defaultMaxTokens = 16000;

/// `temperature` and `top_p` are not sent: this API version rejects them.
Map<String, Object?> claudeRequestBody(LLMRequest request,
    {required bool stream}) {
  final system = <String>[];
  final messages = <Map<String, Object?>>[];
  // The blocks of the last message, while it holds tool results.
  List<Object?>? results;
  for (final message in request.messages) {
    if (message.role == MessageRole.system) {
      if (message.text.isNotEmpty) system.add(message.text);
      continue;
    }
    if (message.role == MessageRole.tool) {
      final result = message.toolCallResult;
      if (result == null) {
        throw const AIError(AIErrorCode.invalidRequest,
            'A tool message needs a toolCallResult');
      }
      var blocks = results;
      if (blocks == null) {
        blocks = results = <Object?>[];
        messages.add({'role': 'user', 'content': blocks});
      }
      blocks.add({
        'type': 'tool_result',
        'tool_use_id': result.toolCallId,
        'content': result.content,
        if (result.isError) 'is_error': true,
      });
      continue;
    }
    results = null;
    final blocks = <Object?>[
      for (final part in message.parts) ..._blocks(part),
      if (message.role == MessageRole.assistant)
        for (final call in message.toolCalls)
          {
            'type': 'tool_use',
            'id': call.id,
            'name': call.name,
            'input': JsonObject(call.arguments).toDart(),
          },
    ];
    // The API rejects a message with no content.
    if (blocks.isEmpty) continue;
    messages.add({'role': message.role.name, 'content': blocks});
  }

  final choice = request.toolChoice;
  final format = request.responseFormat;
  if (format is ResponseFormatJsonObject) {
    throw const AIError(AIErrorCode.invalidRequest,
        'Claude has no plain JSON-object format; use a JSON schema');
  }
  return {
    'model': request.model,
    'max_tokens': request.maxTokens ?? _defaultMaxTokens,
    if (system.isNotEmpty) 'system': system.join('\n\n'),
    'messages': messages,
    if (request.tools.isNotEmpty)
      'tools': [
        for (final tool in request.tools)
          {
            'name': tool.name,
            'description': tool.description,
            'input_schema': JsonObject(tool.inputSchema).toDart(),
          },
      ],
    if (choice != null)
      'tool_choice': switch (choice) {
        ToolChoiceAuto() => {'type': 'auto'},
        ToolChoiceNone() => {'type': 'none'},
        ToolChoiceRequired() => {'type': 'any'},
        ToolChoiceTool(name: final name) => {'type': 'tool', 'name': name},
      },
    if (request.stopSequences.isNotEmpty)
      'stop_sequences': request.stopSequences,
    if (format is ResponseFormatJsonSchema)
      'output_config': {
        'format': {
          'type': 'json_schema',
          'schema': JsonObject(format.schema).toDart(),
        },
      },
    if (stream) 'stream': true,
  };
}

List<Map<String, Object?>> _blocks(ContentPart part) => switch (part) {
      // The API rejects an empty text block.
      TextPart(text: final text) => [
          if (text.isNotEmpty) {'type': 'text', 'text': text},
        ],
      ImagePart(url: final url, data: final data, mimeType: final mime) => [
          {
            'type': 'image',
            'source': url != null
                ? {'type': 'url', 'url': url}
                : {'type': 'base64', 'media_type': mime, 'data': data},
          },
        ],
      FilePart() => throw const AIError(AIErrorCode.invalidRequest,
          'The Claude connector does not send files'),
      ThinkingPart() => const [],
    };

FinishReason claudeFinishReason(String raw) => switch (raw) {
      'end_turn' || 'stop_sequence' => FinishReason.stop,
      'max_tokens' || 'model_context_window_exceeded' => FinishReason.length,
      'tool_use' => FinishReason.toolCall,
      'refusal' => FinishReason.contentFilter,
      _ => FinishReason.unknown,
    };

/// Token counts, merged across stream events.
class _Usage {
  final Map<String, int> _counts = {};

  void add(Object? json) {
    if (json is! Map) return;
    for (final entry in json.entries) {
      final value = entry.value;
      if (value is num) _counts['${entry.key}'] = value.toInt();
    }
  }

  TokenUsage? get value {
    if (_counts.isEmpty) return null;
    final cached = _counts['cache_read_input_tokens'];
    final prompt = (_counts['input_tokens'] ?? 0) +
        (cached ?? 0) +
        (_counts['cache_creation_input_tokens'] ?? 0);
    final completion = _counts['output_tokens'] ?? 0;
    return TokenUsage(
      promptTokens: prompt,
      completionTokens: completion,
      totalTokens: prompt + completion,
      cachedPromptTokens: cached,
    );
  }
}

/// The error for an `error` object in a stream or a 2xx body.
AIError _claudeError(Object? error, ErrorMessage errorMessage) {
  final raw = error is Map ? error['message'] : null;
  final code = switch (error is Map ? error['type'] : null) {
    'authentication_error' => AIErrorCode.authentication,
    'billing_error' || 'permission_error' => AIErrorCode.permissionDenied,
    'not_found_error' => AIErrorCode.notFound,
    'rate_limit_error' => AIErrorCode.rateLimited,
    'invalid_request_error' when _isTooLong(raw) =>
      AIErrorCode.contextLengthExceeded,
    'invalid_request_error' ||
    'request_too_large' =>
      AIErrorCode.invalidRequest,
    'timeout_error' => AIErrorCode.timeout,
    _ => AIErrorCode.provider,
  };
  return AIError(code, errorMessage(error));
}

bool _isTooLong(Object? message) =>
    message is String && message.toLowerCase().contains('prompt is too long');

AIError claudeHttpError(int status, Map<String, String> headers, Object? body,
    ErrorMessage errorMessage) {
  final error = body is Map ? body['error'] : null;
  final raw = error is Map ? error['message'] : null;
  final code = switch (status) {
    401 => AIErrorCode.authentication,
    402 || 403 => AIErrorCode.permissionDenied,
    404 => AIErrorCode.notFound,
    408 || 504 => AIErrorCode.timeout,
    429 => AIErrorCode.rateLimited,
    400 when _isTooLong(raw) => AIErrorCode.contextLengthExceeded,
    >= 400 && < 500 => AIErrorCode.invalidRequest,
    _ => AIErrorCode.provider,
  };
  final detail = status >= 300 && status < 400
      ? 'redirects are not followed'
      : error == null
          ? null
          : errorMessage(error);
  return AIError(
    code,
    'HTTP $status${detail == null ? '' : ': $detail'}',
    status: status,
    retryAfterMs: retryAfterMs(headers['retry-after']),
  );
}

LLMResponse claudeResponse(String text, ErrorMessage errorMessage,
    {required String providerName, required String requestedModel}) {
  Never invalid() => throw const AIError(
      AIErrorCode.invalidResponse, 'The response is not a Claude message');
  final Object? json;
  try {
    json = jsonDecode(text);
  } on FormatException {
    invalid();
  }
  if (json is! Map) invalid();
  if (json['type'] == 'error') throw _claudeError(json['error'], errorMessage);
  final content = json['content'];
  if (content is! List) invalid();
  final parts = <ContentPart>[];
  final calls = <ToolCall>[];
  for (final block in content) {
    if (block is! Map) invalid();
    switch (block['type']) {
      case 'text':
        final value = block['text'];
        if (value is String && value.isNotEmpty) parts.add(TextPart(value));
      case 'thinking':
        final value = block['thinking'];
        final signature = block['signature'];
        if (value is String) {
          parts.add(ThinkingPart(value,
              signature: signature is String ? signature : null));
        }
      case 'tool_use':
        final id = block['id'];
        final name = block['name'];
        if (id is! String || name is! String || name.isEmpty) invalid();
        calls.add(ToolCall.fromRawArguments(
          id: id,
          name: name,
          raw: jsonEncode(block['input'] ?? const <String, Object?>{}),
        ));
    }
  }
  final stop = json['stop_reason'];
  final model = json['model'];
  final id = json['id'];
  return LLMResponse(
    parts: parts,
    toolCalls: calls,
    finishReason: stop is String ? claudeFinishReason(stop) : null,
    rawFinishReason: stop is String ? stop : null,
    tokenUsage: (_Usage()..add(json['usage'])).value,
    providerName: providerName,
    modelName: model is String ? model : requestedModel,
    id: id is String ? id : null,
  );
}

class _Block {
  _Block(this.type, {this.toolIndex = 0, this.id = '', this.name = ''});
  final String type;
  final int toolIndex;
  final String id;
  final String name;
  final StringBuffer text = StringBuffer();
  String? signature;

  /// The input given when the block started, used if no delta follows.
  String startInput = '';
  ToolCall? call;
}

/// Turns the SSE lines of one stream into events. The event's type is read
/// from its data, so `event:` lines are not needed.
class ClaudeStreamReader {
  ClaudeStreamReader(
      {required this.providerName, required this.requestedModel});

  final String providerName;

  /// Reported when the stream names no model.
  final String requestedModel;
  final Map<int, _Block> _blocks = {};
  final _Usage _usage = _Usage();
  int _tools = 0;
  String? _stop;
  String? _model;
  String? _id;

  List<LLMStreamEvent> read(String line, ErrorMessage errorMessage) {
    if (!line.startsWith('data:')) return const [];
    final data = line.substring(5).trim();
    if (data.isEmpty) return const [];
    final Object? json;
    try {
      json = jsonDecode(data);
    } on FormatException {
      throw const AIError(
          AIErrorCode.invalidResponse, 'Unreadable stream data');
    }
    if (json is! Map) return const [];
    switch (json['type']) {
      case 'message_start':
        final message = json['message'];
        if (message is Map) {
          final model = message['model'];
          final id = message['id'];
          if (model is String) _model = model;
          if (id is String) _id = id;
          _usage.add(message['usage']);
        }
      case 'content_block_start':
        final index = json['index'];
        final block = json['content_block'];
        if (index is int && block is Map) return _start(index, block);
      case 'content_block_delta':
        final block = _blocks[json['index']];
        final delta = json['delta'];
        if (block != null && delta is Map) return _delta(block, delta);
      case 'content_block_stop':
        final block = _blocks[json['index']];
        if (block != null && block.type == 'tool_use' && block.call == null) {
          return [_end(block)];
        }
      case 'message_delta':
        final delta = json['delta'];
        if (delta is Map && delta['stop_reason'] is String) {
          _stop = delta['stop_reason'] as String;
        }
        _usage.add(json['usage']);
      case 'message_stop':
        return _done();
      case 'error':
        throw _claudeError(json['error'], errorMessage);
    }
    return const [];
  }

  List<LLMStreamEvent> _start(int index, Map<Object?, Object?> json) {
    switch (json['type']) {
      case 'text':
        final block = _blocks[index] = _Block('text');
        final text = json['text'];
        if (text is String && text.isNotEmpty) {
          block.text.write(text);
          return [TextDelta(text)];
        }
      case 'thinking':
        final block = _blocks[index] = _Block('thinking');
        final text = json['thinking'];
        if (text is String && text.isNotEmpty) {
          block.text.write(text);
          return [ThinkingDelta(text)];
        }
      case 'tool_use':
        final id = json['id'];
        final name = json['name'];
        if (id is! String || name is! String || name.isEmpty) {
          throw const AIError(
              AIErrorCode.invalidResponse, 'Unreadable tool call');
        }
        final block = _blocks[index] =
            _Block('tool_use', toolIndex: _tools++, id: id, name: name);
        final input = json['input'];
        if (input is Map && input.isNotEmpty) {
          block.startInput = jsonEncode(input);
        }
        return [ToolCallStart(index: block.toolIndex, id: id, name: name)];
    }
    return const [];
  }

  List<LLMStreamEvent> _delta(_Block block, Map<Object?, Object?> delta) {
    switch ((block.type, delta['type'])) {
      case ('text', 'text_delta'):
        final text = delta['text'];
        if (text is String && text.isNotEmpty) {
          block.text.write(text);
          return [TextDelta(text)];
        }
      case ('thinking', 'thinking_delta'):
        final text = delta['thinking'];
        if (text is String && text.isNotEmpty) {
          block.text.write(text);
          return [ThinkingDelta(text)];
        }
      case ('thinking', 'signature_delta'):
        final signature = delta['signature'];
        if (signature is String) block.signature = signature;
      case ('tool_use', 'input_json_delta'):
        final json = delta['partial_json'];
        if (json is String && json.isNotEmpty) {
          block.text.write(json);
          return [
            ToolCallDelta(index: block.toolIndex, argumentsDelta: json),
          ];
        }
    }
    return const [];
  }

  LLMStreamEvent _end(_Block block) {
    final call = block.call = ToolCall.fromRawArguments(
      id: block.id,
      name: block.name,
      raw: block.text.isEmpty ? block.startInput : block.text.toString(),
    );
    return ToolCallEnd(index: block.toolIndex, toolCall: call);
  }

  List<LLMStreamEvent> _done() {
    final blocks = [
      for (final index in _blocks.keys.toList()..sort()) _blocks[index]!,
    ];
    final ends = [
      for (final block in blocks)
        if (block.type == 'tool_use' && block.call == null) _end(block),
    ];
    final usage = _usage.value;
    final stop = _stop;
    return [
      ...ends,
      if (usage != null) UsageEvent(usage),
      StreamDone(LLMResponse(
        parts: [
          for (final block in blocks)
            if (block.type == 'text' && block.text.isNotEmpty)
              TextPart(block.text.toString())
            else if (block.type == 'thinking')
              ThinkingPart(block.text.toString(), signature: block.signature),
        ],
        toolCalls: [
          for (final block in blocks)
            if (block.call case final call?) call,
        ],
        finishReason: stop == null ? null : claudeFinishReason(stop),
        rawFinishReason: stop,
        tokenUsage: usage,
        providerName: providerName,
        modelName: _model ?? requestedModel,
        id: _id,
      )),
    ];
  }
}
