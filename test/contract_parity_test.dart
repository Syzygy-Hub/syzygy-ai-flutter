import 'package:syzygy_ai_flutter/syzygy_ai_flutter.dart';
import 'package:test/test.dart';

void main() {
  group('JsonValue contract parity', () {
    test('JsonNull instantiates', () {
      const v = JsonNull();
      expect(v, isA<JsonValue>());
    });

    test('JsonBool instantiates', () {
      const v = JsonBool(true);
      expect(v.value, isTrue);
    });

    test('JsonNumber instantiates', () {
      const v = JsonNumber(3.14);
      expect(v.value, 3.14);
    });

    test('JsonString instantiates', () {
      const v = JsonString('hello');
      expect(v.value, 'hello');
    });

    test('JsonArray instantiates', () {
      const v = JsonArray([JsonNull()]);
      expect(v.value, hasLength(1));
    });

    test('JsonObject instantiates', () {
      const v = JsonObject({'key': JsonNull()});
      expect(v.value.containsKey('key'), isTrue);
    });
  });

  group('ToolCall contract parity', () {
    test('has id, name, arguments fields', () {
      const req = ToolCall(
        id: 'call-1',
        name: 'search',
        arguments: {'q': JsonString('dart')},
      );
      expect(req.id, 'call-1');
      expect(req.name, 'search');
      expect(req.arguments, isNotEmpty);
    });
  });

  group('ToolCallResult contract parity', () {
    test('has toolCallId, content, isError fields', () {
      const res = ToolCallResult(toolCallId: 'call-1', content: 'result');
      expect(res.toolCallId, 'call-1');
      expect(res.content, 'result');
      expect(res.isError, isFalse);
    });

    test('isError can be set to true', () {
      const res = ToolCallResult(
        toolCallId: 'call-2',
        content: 'oops',
        isError: true,
      );
      expect(res.isError, isTrue);
    });
  });

  group('LLMMessage contract parity', () {
    test('toolResult builds a tool message', () {
      const result = ToolCallResult(toolCallId: 'x', content: 'ok');
      const msg = LLMMessage.toolResult(result);
      expect(msg.role, MessageRole.tool);
      expect(msg.toolCalls, isEmpty);
      expect(msg.toolCallResult?.toolCallId, 'x');
    });
  });

  group('LLMRequest contract parity', () {
    test('has requestId and correlationId fields', () {
      const req = LLMRequest(
        messages: [],
        model: 'gpt-4',
        requestId: 'req-123',
        correlationId: 'corr-456',
      );
      expect(req.requestId, 'req-123');
      expect(req.correlationId, 'corr-456');
      expect(req.tools, isEmpty);
    });
  });

  group('LLMResponse contract parity', () {
    test('has providerName and modelName; toolCalls is never null', () {
      const resp = LLMResponse(
        parts: [TextPart('hello')],
        providerName: 'openai',
        modelName: 'gpt-4',
      );
      expect(resp.content, 'hello');
      expect(resp.providerName, 'openai');
      expect(resp.modelName, 'gpt-4');
      expect(resp.toolCalls, isEmpty);
    });
  });

  group('RAGChunk contract parity', () {
    test('has id, source, documentId fields', () {
      const chunk = RAGChunk(
        id: 'chunk-1',
        content: 'text',
        score: 0.9,
        source: 'doc.pdf',
        documentId: 'doc-42',
      );
      expect(chunk.id, 'chunk-1');
      expect(chunk.source, 'doc.pdf');
      expect(chunk.documentId, 'doc-42');
    });
  });

  group('AgentRequest maxSteps', () {
    test('defaults to 10', () {
      expect(AgentRequest(input: 'hi').maxSteps, 10);
    });

    test('values below 1 are clamped to 1', () {
      expect(AgentRequest(input: 'hi', maxSteps: 0).maxSteps, 1);
      expect(AgentRequest(input: 'hi', maxSteps: -3).maxSteps, 1);
    });

    test('valid values are preserved', () {
      expect(AgentRequest(input: 'hi', maxSteps: 25).maxSteps, 25);
    });
  });

  group('RAGOptions contract parity', () {
    test('has scoreThreshold and metadata', () {
      final opts = RAGOptions(scoreThreshold: 0.7, metadata: {'source': 'doc'});
      expect(opts.scoreThreshold, 0.7);
      expect(opts.metadata, {'source': 'doc'});
    });

    test('metadata defaults to empty map', () {
      final opts = RAGOptions(scoreThreshold: 0.5);
      expect(opts.metadata, isEmpty);
    });

    test('maxResults defaults to 10', () {
      expect(RAGOptions().maxResults, 10);
    });

    test('maxResults below 1 is clamped to 1', () {
      expect(RAGOptions(maxResults: 0).maxResults, 1);
      expect(RAGOptions(maxResults: -3).maxResults, 1);
    });

    test('valid maxResults is preserved', () {
      expect(RAGOptions(maxResults: 25).maxResults, 25);
    });

    test('provider receives maxResults via options', () async {
      final provider = _FakeRag();
      await provider.retrieve('q', options: RAGOptions(maxResults: 3));
      expect(provider.last?.maxResults, 3);
      await provider.retrieve('q');
      expect(provider.last, isNull);
    });
  });
}

class _FakeRag implements RAGProvider {
  RAGOptions? last;
  @override
  Future<List<RAGChunk>> retrieve(String query, {RAGOptions? options}) async {
    last = options;
    return const [];
  }
}
