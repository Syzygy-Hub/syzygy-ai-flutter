import 'llm_request.dart';
import 'llm_response.dart';
import 'llm_stream_event.dart';

abstract interface class LLMProvider {
  /// Returns the whole response. Failures are thrown as `AIError`.
  Future<LLMResponse> complete(LLMRequest request);

  /// Streams the response. See [LLMStreamEvent] for the ordering rules.
  Stream<LLMStreamEvent> stream(LLMRequest request);
}
