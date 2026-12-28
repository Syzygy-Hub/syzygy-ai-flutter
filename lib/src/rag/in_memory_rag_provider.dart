import '../contracts/rag/rag_chunk.dart';
import '../contracts/rag/rag_options.dart';
import '../contracts/rag/rag_provider.dart';
import '../internal_words.dart';

/// Word search over documents kept in this object only; nothing is saved.
///
/// A chunk's score is the share of the query's words found in the document,
/// from 0 to 1. Documents with no match are left out, and equal scores keep the
/// order the documents were added.
class InMemoryRAGProvider implements RAGProvider {
  final Map<String, ({String text, Map<String, String> metadata})> _documents =
      {};

  /// Adds a document, replacing one with the same [id].
  void add(String id, String text, {Map<String, String> metadata = const {}}) {
    _documents.remove(id);
    _documents[id] = (text: text, metadata: Map.unmodifiable(metadata));
  }

  void remove(String id) => _documents.remove(id);

  void clear() => _documents.clear();

  @override
  Future<List<RAGChunk>> retrieve(String query, {RAGOptions? options}) async {
    final limits = options ?? RAGOptions();
    final asked = wordsIn(query);
    if (asked.isEmpty) return [];
    final found = <(int, RAGChunk)>[];
    var order = 0;
    for (final entry in _documents.entries) {
      final document = entry.value;
      final score =
          asked.intersection(wordsIn(document.text)).length / asked.length;
      final threshold = limits.scoreThreshold;
      if (score == 0 || (threshold != null && score < threshold)) continue;
      if (limits.metadata.entries
          .any((e) => document.metadata[e.key] != e.value)) {
        continue;
      }
      found.add((
        order++,
        RAGChunk(
          id: entry.key,
          documentId: entry.key,
          content: document.text,
          score: score,
          metadata: document.metadata,
        ),
      ));
    }
    found.sort((a, b) {
      final score = b.$2.score.compareTo(a.$2.score);
      return score != 0 ? score : a.$1 - b.$1;
    });
    return [for (final f in found.take(limits.maxResults)) f.$2];
  }
}
