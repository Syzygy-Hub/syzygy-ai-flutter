import 'dart:convert';

import '../contracts/ai_error.dart';
import '../contracts/llm/content_part.dart';
import '../contracts/llm/llm_response.dart';
import '../contracts/llm/llm_stream_event.dart';
import '../contracts/llm/tool_call.dart';
import 'openai_wire.dart';

/// Turns decoded SSE text into [LLMStreamEvent]s.
class StreamAssembler {
  StreamAssembler({
    required this.providerName,
    required this.emit,
    required this.errorMessage,
  });

  final String providerName;
  final void Function(LLMStreamEvent) emit;

  /// Removes secrets from a server's error message.
  final String Function(Object? error) errorMessage;

  final StringBuffer _line = StringBuffer();
  final StringBuffer _text = StringBuffer();
  final StringBuffer _thinking = StringBuffer();
  final Map<int, _Call> _calls = {};
  String? _finish;
  TokenUsage? _usage;
  String? _model;
  String? _id;
  int _lastIndex = 0;
  bool _sawSse = false;

  /// True after `[DONE]`.
  bool sawDone = false;

  /// Whether a finish reason has arrived, so the response is complete.
  bool get isComplete => _finish != null;

  /// Feeds text that may end in the middle of a line.
  void add(String chunk) {
    var start = 0;
    for (var i = 0; i < chunk.length && !sawDone; i++) {
      final unit = chunk.codeUnitAt(i);
      if (unit != 0x0A && unit != 0x0D) continue;
      _line.write(chunk.substring(start, i));
      start = i + 1;
      final line = _line.toString();
      _line.clear();
      _handle(line);
    }
    if (!sawDone) _line.write(chunk.substring(start));
  }

  /// Ends the stream: emits the tool call ends and [StreamDone]. Without a
  /// finish reason it throws `stream_interrupted`, or `invalid_response` when
  /// the body closed cleanly and held nothing of SSE.
  void close({Object? cause}) {
    // The last line may lack its newline; a truncated one is dropped.
    final rest = _line.toString();
    _line.clear();
    if (!sawDone && rest.isNotEmpty) {
      try {
        _handle(rest);
      } on AIError catch (e) {
        if (e.code != AIErrorCode.invalidResponse) rethrow;
      }
    }
    final finish = _finish;
    if (finish == null) {
      if (!_sawSse && cause == null) {
        throw const AIError(
            AIErrorCode.invalidResponse, 'The response is not an event stream');
      }
      throw AIError(AIErrorCode.streamInterrupted,
          'The stream ended before the response was complete',
          cause: cause);
    }
    final calls = <ToolCall>[];
    for (final index in _calls.keys.toList()..sort()) {
      final call = _calls[index]!;
      if (!call.started) _start(index, call);
      final toolCall = ToolCall.fromRawArguments(
        id: call.id,
        name: call.name,
        raw: call.arguments.toString(),
      );
      calls.add(toolCall);
      emit(ToolCallEnd(index: index, toolCall: toolCall));
    }
    emit(StreamDone(LLMResponse(
      parts: [
        if (_thinking.isNotEmpty) ThinkingPart(_thinking.toString()),
        if (_text.isNotEmpty) TextPart(_text.toString()),
      ],
      toolCalls: calls,
      finishReason: finishReasonFrom(finish),
      rawFinishReason: finish,
      tokenUsage: _usage,
      providerName: providerName,
      modelName: _model,
      id: _id,
    )));
  }

  void _handle(String line) {
    // A comment or any SSE field shows that this is an event stream.
    const fields = [':', 'data:', 'event:', 'id:', 'retry:'];
    if (fields.any(line.startsWith)) _sawSse = true;
    if (!line.startsWith('data:')) return;
    final data = line.substring(5).trim();
    if (data.isEmpty) return;
    if (data == '[DONE]') {
      sawDone = true;
      return;
    }
    final Object? json;
    try {
      json = jsonDecode(data);
    } on FormatException catch (e) {
      throw AIError(AIErrorCode.invalidResponse, 'Unreadable stream data',
          cause: e);
    }
    if (json is! Map) return;
    if (json['error'] != null) {
      throw AIError(AIErrorCode.provider, errorMessage(json['error']));
    }
    final model = json['model'];
    if (model is String) _model = model;
    final id = json['id'];
    if (id is String) _id = id;

    final choices = json['choices'];
    if (choices is List && choices.isNotEmpty) {
      final choice = choices.first;
      if (choice is Map) {
        final delta = choice['delta'];
        if (delta is Map) _delta(delta);
        final finish = choice['finish_reason'];
        if (finish is String) _finish = finish;
      }
    }
    final usage = usageFrom(json['usage']);
    if (usage != null) {
      _usage = usage;
      emit(UsageEvent(usage));
    }
  }

  void _delta(Map<Object?, Object?> delta) {
    final reasoning = reasoningFrom(delta);
    if (reasoning != null) {
      _thinking.write(reasoning);
      emit(ThinkingDelta(reasoning));
    }
    final content = delta['content'];
    if (content is String && content.isNotEmpty) {
      _text.write(content);
      emit(TextDelta(content));
    }
    final calls = delta['tool_calls'];
    if (calls is! List) return;
    for (final raw in calls) {
      if (raw is Map) _toolDelta(raw);
    }
  }

  void _toolDelta(Map<Object?, Object?> raw) {
    final id = raw['id'];
    var index = raw['index'];
    if (index is! int) {
      // Without an index, a new id means a new call.
      final known = _calls[_lastIndex];
      final isNew = id is String &&
          id.isNotEmpty &&
          known != null &&
          known.id.isNotEmpty &&
          known.id != id;
      index = isNew ? _lastIndex + 1 : _lastIndex;
    }
    _lastIndex = index;
    final call = _calls.putIfAbsent(index, _Call.new);
    if (id is String && id.isNotEmpty && !call.started) call.id = id;

    final function = raw['function'];
    if (function is! Map) return;
    final name = function['name'];
    if (name is String && name.isNotEmpty && !call.started) call.name = name;
    final arguments = argumentText(function['arguments']);
    call.arguments.write(arguments);

    if (call.started) {
      if (arguments.isNotEmpty) {
        emit(ToolCallDelta(index: index, argumentsDelta: arguments));
      }
    } else if (call.name.isNotEmpty) {
      _start(index, call);
    }
  }

  /// Announces the call, including any arguments that arrived before its name.
  void _start(int index, _Call call) {
    call.started = true;
    if (call.id.isEmpty) call.id = 'call_$index';
    emit(ToolCallStart(index: index, id: call.id, name: call.name));
    if (call.arguments.isNotEmpty) {
      emit(ToolCallDelta(
          index: index, argumentsDelta: call.arguments.toString()));
    }
  }
}

class _Call {
  String id = '';
  String name = '';
  bool started = false;
  final StringBuffer arguments = StringBuffer();
}
