import '../../types/json_value.dart';
import '../llm/tool_definition.dart';

class ToolResult {
  final String output;
  final bool isError;
  final Map<String, String> metadata;
  const ToolResult({
    required this.output,
    this.isError = false,
    this.metadata = const {},
  });
}

/// A tool an agent can run. Extend this class.
abstract class AgentTool {
  const AgentTool();

  /// What the model is told about the tool.
  ToolDefinition get definition;

  Future<ToolResult> execute(JsonMap arguments);

  /// Whether the agent must ask its approver before running the tool.
  bool get requiresApproval => false;

  /// How long one execution may take. Zero or less means no limit.
  int get timeoutMs => 30000;
}
