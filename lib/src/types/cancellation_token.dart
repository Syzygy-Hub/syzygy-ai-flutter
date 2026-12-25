/// Cancels a running request or agent run.
///
/// Pass one token in [LLMRequest] or [AgentRequest] and call [cancel]; the
/// operation then fails with an `AIError` whose code is `cancelled`.
/// A token cannot be reset.
class AICancellationToken {
  final Set<void Function()> _listeners = {};
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final listeners = List.of(_listeners);
    _listeners.clear();
    for (final listener in listeners) {
      listener();
    }
  }

  /// Calls [listener] once when the token is cancelled, immediately if it
  /// already is. Returns a function that removes the listener.
  void Function() onCancel(void Function() listener) {
    if (_cancelled) {
      listener();
      return () {};
    }
    void entry() => listener();
    _listeners.add(entry);
    return () => _listeners.remove(entry);
  }
}
