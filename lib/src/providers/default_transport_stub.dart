import '../contracts/ai_error.dart';
import 'transport.dart';

/// Used where `dart:io` does not exist.
AITransport createDefaultTransport() => _UnsupportedTransport();

class _UnsupportedTransport implements AITransport {
  @override
  Future<AITransportResponse> send(AITransportRequest request) =>
      Future.error(const AIError(
        AIErrorCode.invalidRequest,
        'No built-in transport on this platform; pass `transport`',
      ));
}
