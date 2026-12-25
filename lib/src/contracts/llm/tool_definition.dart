import '../../types/json_value.dart';

/// Describes a tool to the model.
class ToolDefinition {
  const ToolDefinition({
    required this.name,
    required this.description,
    required this.inputSchema,
  });

  final String name;
  final String description;

  /// JSON Schema of the tool's arguments.
  final JsonMap inputSchema;
}
