import 'package:syzygy_ai_flutter/syzygy_ai_flutter.dart';
import 'package:syzygy_foundation_flutter/syzygy_foundation_flutter.dart';
import 'package:test/test.dart';

void main() {
  test('every AI code has its Foundation code and severity', () {
    const expected = {
      AIErrorCode.authentication: 'unauthenticated',
      AIErrorCode.permissionDenied: 'forbidden',
      AIErrorCode.rateLimited: 'server_error',
      AIErrorCode.provider: 'server_error',
      AIErrorCode.network: 'network_unavailable',
      AIErrorCode.streamInterrupted: 'network_unavailable',
      AIErrorCode.timeout: 'timeout',
      AIErrorCode.notFound: 'not_found',
      AIErrorCode.invalidResponse: 'decoding_failed',
      AIErrorCode.cancelled: 'cancelled',
      AIErrorCode.invalidRequest: 'invalid_request',
      AIErrorCode.contextLengthExceeded: 'context_length_exceeded',
    };
    for (final MapEntry(key: code, value: mapped) in expected.entries) {
      final error = AIError(code, 'text');
      final SyzygyError seen = error.toSyzygyError();
      expect(seen.code, SyzygyErrorCode(mapped), reason: code);
      expect(
          seen.severity,
          code == AIErrorCode.cancelled
              ? SyzygyErrorSeverity.info
              : SyzygyErrorSeverity.error);
      expect(seen.message, 'text');
      expect(seen.underlyingError, same(error));
      expect(error.code, code);
    }
  });
}
