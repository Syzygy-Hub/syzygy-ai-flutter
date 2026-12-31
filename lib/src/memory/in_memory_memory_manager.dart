import '../contracts/memory/memory_entry.dart';
import '../contracts/memory/namespaced_memory_manager.dart';
import '../internal_words.dart';

/// Memory kept in this object only; nothing is saved.
///
/// Each call changes or reads the entries in one synchronous step, so
/// concurrent callers never see a half-done change.
class InMemoryMemoryManager implements NamespacedMemoryManager {
  static const defaultNamespace = 'default';

  /// Each list is in the order the entries were added.
  final Map<String, List<MemoryEntry>> _namespaces = {};

  @override
  Future<void> add(MemoryEntry entry) =>
      addToNamespace(entry, defaultNamespace);

  @override
  Future<void> addToNamespace(MemoryEntry entry, String namespace) async {
    _namespaces.putIfAbsent(namespace, () => [])
      ..removeWhere((e) => e.id == entry.id)
      ..add(entry);
  }

  @override
  Future<List<MemoryEntry>> retrieve(String query, int limit) =>
      retrieveFromNamespace(query, defaultNamespace, limit: limit);

  /// Entries sharing a word with [query], most shared words first, then newest.
  /// A query with no words returns every entry, newest first.
  @override
  Future<List<MemoryEntry>> retrieveFromNamespace(
    String query,
    String namespace, {
    int? limit,
  }) async {
    if (limit != null && limit <= 0) return [];
    final entries = _namespaces[namespace] ?? const [];
    final asked = wordsIn(query);
    final empty = asked.isEmpty;
    final found = <(int, int, MemoryEntry)>[];
    for (var i = 0; i < entries.length; i++) {
      final score =
          empty ? 0 : asked.intersection(wordsIn(entries[i].content)).length;
      if (empty || score > 0) found.add((score, i, entries[i]));
    }
    found.sort((a, b) {
      if (a.$1 != b.$1) return b.$1 - a.$1;
      final time = b.$3.timestamp.millisecondsSinceEpoch
          .compareTo(a.$3.timestamp.millisecondsSinceEpoch);
      return time != 0 ? time : b.$2 - a.$2;
    });
    return [for (final f in found.take(limit ?? found.length)) f.$3];
  }

  @override
  Future<void> deleteEntry(String id, String namespace) async {
    _namespaces[namespace]?.removeWhere((e) => e.id == id);
  }

  @override
  Future<void> clearNamespace(String namespace) async {
    _namespaces.remove(namespace);
  }

  /// Clears the [defaultNamespace] only.
  @override
  Future<void> clear() => clearNamespace(defaultNamespace);
}
