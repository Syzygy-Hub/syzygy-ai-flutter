import '../../types/json_value.dart';

/// A tool invocation requested by an LLM in a response.
///
/// Carries a provider-assigned [id], the tool [name], and typed [arguments].
class ToolCall {
  /// Provider-assigned identifier used to correlate the tool result.
  final String id;

  /// Name of the tool to invoke.
  final String name;

  /// Arguments to pass to the tool.
  final JsonMap arguments;

  /// The raw argument text when it could not be parsed into a JSON object.
  /// [arguments] is then empty.
  final String? invalidArguments;

  const ToolCall({
    required this.id,
    required this.name,
    required this.arguments,
    this.invalidArguments,
  });

  /// Builds a call from the raw argument text. Empty text means `{}`.
  factory ToolCall.fromRawArguments({
    required String id,
    required String name,
    required String raw,
  }) {
    JsonMap? parsed;
    if (raw.trim().isEmpty) {
      parsed = {};
    } else {
      try {
        parsed = JsonValue.parse(raw).objectValue;
      } on FormatException {
        parsed = null;
      }
    }
    return ToolCall(
      id: id,
      name: name,
      arguments: parsed ?? {},
      invalidArguments: parsed == null ? raw : null,
    );
  }
}
