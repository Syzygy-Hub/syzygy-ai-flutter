import '../llm/tool_call.dart';
import 'agent_tool.dart';

enum AgentStepStatus {
  ok,
  error,
  denied,
  timeout,
  notFound,
  invalidArguments,
  skipped
}

/// One tool call of an agent run and what came of it.
class AgentStep {
  final ToolCall toolCall;
  final ToolResult result;
  final AgentStepStatus status;
  const AgentStep({
    required this.toolCall,
    required this.result,
    required this.status,
  });
}
