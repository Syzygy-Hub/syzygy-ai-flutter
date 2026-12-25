import 'package:syzygy_ai_flutter/syzygy_ai_flutter.dart';
import 'package:test/test.dart';

void main() {
  test('JsonValue parse, stringify and accessors', () {
    final value =
        JsonValue.parse('{"s":"a","n":1.0,"f":1.5,"b":true,"a":[null],"o":{}}');
    final map = value.objectValue!;
    expect(map['s']!.stringValue, 'a');
    expect(map['n']!.intValue, 1);
    expect(map['f']!.intValue, isNull);
    expect(map['f']!.numberValue, 1.5);
    expect(map['b']!.boolValue, isTrue);
    expect(map['a']!.arrayValue, hasLength(1));
    expect(map['o']!.objectValue, isEmpty);
    expect(map['s']!.intValue, isNull);
    expect(value.stringify(),
        '{"s":"a","n":1,"f":1.5,"b":true,"a":[null],"o":{}}');
    expect(const JsonNumber(double.nan).stringify(), 'null');
    expect(() => JsonValue.parse('{oops'), throwsFormatException);
    expect(() => JsonValue.from(Object()), throwsArgumentError);
  });

  test('raw tool arguments that are not an object are invalid', () {
    for (final raw in ['[1]', '3', 'null']) {
      final call = ToolCall.fromRawArguments(id: 'i', name: 'n', raw: raw);
      expect(call.arguments, isEmpty);
      expect(call.invalidArguments, raw);
    }
  });

  test('LLMMessage.text joins only text parts', () {
    const message = LLMMessage(
      role: MessageRole.assistant,
      parts: [TextPart('a'), ThinkingPart('t'), TextPart('b')],
    );
    expect(message.text, 'ab');
  });

  test('AIError.toString leaves out the cause', () {
    const error = AIError(AIErrorCode.provider, 'm', status: 500, cause: 'c');
    expect('$error', 'AIError(provider, 500): m');
  });
}
