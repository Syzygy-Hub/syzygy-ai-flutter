import 'dart:async';

import '../contracts/ai_error.dart';
import '../contracts/llm/content_part.dart';
import '../contracts/llm/llm_provider.dart';
import '../contracts/llm/llm_request.dart';
import '../contracts/llm/llm_response.dart';
import '../contracts/llm/llm_stream_event.dart';
import '../contracts/llm/tool_call.dart';
import '../types/json_value.dart';

/// A provider for demos and tests. It needs no key or network and answers the
/// same way for the same input.
///
/// It reads only the last message: a user message containing "dark mode" or
/// "light mode" gets a `set_theme` tool call, a tool result gets "Done." and
/// anything else gets a reply saying that this is a demo.
class FakeLLMProvider implements LLMProvider {
  const FakeLLMProvider({this.delayMs = 30, this.failWith});

  /// Waited before each piece.
  final int delayMs;

  /// An [AIErrorCode] value. When set, [complete] and [stream] fail with it.
  final String? failWith;

  static const _name = 'fake';

  @override
  Future<LLMResponse> complete(LLMRequest request) {
    final result = Completer<LLMResponse>();
    void Function()? unlink;
    final timer = Timer(Duration(milliseconds: delayMs), () {
      final code = failWith;
      if (code != null) {
        result.completeError(_failure(code));
      } else {
        result.complete(_respond(request));
      }
    });
    unlink = request.cancellationToken?.onCancel(() {
      timer.cancel();
      if (!result.isCompleted) result.completeError(_cancelled);
    });
    return result.future.whenComplete(() => unlink?.call());
  }

  @override
  Stream<LLMStreamEvent> stream(LLMRequest request) {
    late final StreamController<LLMStreamEvent> controller;
    final pending = <LLMStreamEvent>[];
    var next = 0;
    Timer? timer;
    void Function()? unlink;
    var finished = false;

    void release() {
      finished = true;
      timer?.cancel();
      unlink?.call();
    }

    void fail(AIError error) {
      if (finished) return;
      release();
      controller.addError(error);
      controller.close();
    }

    void schedule() {
      timer?.cancel();
      if (finished || controller.isPaused) return;
      timer = Timer(Duration(milliseconds: delayMs), () {
        final code = failWith;
        if (code != null) return fail(_failure(code));
        controller.add(pending[next++]);
        if (finished) return;
        if (next < pending.length) return schedule();
        release();
        controller.close();
      });
    }

    controller = StreamController<LLMStreamEvent>(
      onListen: () {
        pending.addAll(_events(_respond(request)));
        unlink = request.cancellationToken?.onCancel(() => fail(_cancelled));
        schedule();
      },
      onPause: () => timer?.cancel(),
      onResume: schedule,
      onCancel: () {
        if (!finished) release();
      },
    );
    return controller.stream;
  }

  static const _cancelled = AIError(AIErrorCode.cancelled, 'Cancelled');

  static AIError _failure(String code) =>
      AIError(code, 'The fake provider was told to fail');

  static List<LLMStreamEvent> _events(LLMResponse response) => [
        for (final match in RegExp(r'\S+\s*').allMatches(response.content))
          TextDelta(match[0]!),
        for (final call in response.toolCalls) ...[
          ToolCallStart(index: 0, id: call.id, name: call.name),
          ToolCallDelta(
              index: 0, argumentsDelta: JsonObject(call.arguments).stringify()),
          ToolCallEnd(index: 0, toolCall: call),
        ],
        UsageEvent(response.tokenUsage!),
        StreamDone(response),
      ];

  static LLMResponse _respond(LLMRequest request) {
    final last = request.messages.isEmpty ? null : request.messages.last;
    var text = 'This is a demo reply. No AI service is connected.';
    String? theme;
    if (last?.role == MessageRole.tool) {
      text = 'Done.';
    } else if (last?.role == MessageRole.user) {
      final asked = last!.text.toLowerCase();
      for (final name in const ['dark', 'light']) {
        if (asked.contains('$name mode')) {
          theme = name;
          text = 'Switching to $name mode.';
          break;
        }
      }
    }
    var prompt = 0;
    for (final message in request.messages) {
      // A tool message is its result: counted once, whatever else it holds.
      prompt += _words(message.toolCallResult?.content ?? message.text);
    }
    final completion = _words(text);
    return LLMResponse(
      parts: [TextPart(text)],
      toolCalls: [
        if (theme != null)
          ToolCall(
            id: 'fake-call-1',
            name: 'set_theme',
            arguments: {'theme': JsonString(theme)},
          ),
      ],
      finishReason: theme == null ? FinishReason.stop : FinishReason.toolCall,
      tokenUsage: TokenUsage(
        promptTokens: prompt,
        completionTokens: completion,
        totalTokens: prompt + completion,
      ),
      providerName: _name,
      modelName: _name,
      id: 'fake-1',
    );
  }

  static int _words(String text) => RegExp(r'\S+').allMatches(text).length;
}
