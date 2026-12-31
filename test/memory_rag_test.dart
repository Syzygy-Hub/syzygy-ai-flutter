import 'package:syzygy_ai_flutter/syzygy_ai_flutter.dart';
import 'package:syzygy_foundation_flutter/syzygy_foundation_flutter.dart';
import 'package:test/test.dart';

MemoryEntry entry(String id, String content, [int time = 0]) => MemoryEntry(
    id: id, content: content, timestamp: SyzygyTimestamp(time), type: 'note');

Iterable<String> ids(List<MemoryEntry> entries) => entries.map((e) => e.id);

void main() {
  group('memory', () {
    late InMemoryMemoryManager memory;
    setUp(() async {
      memory = InMemoryMemoryManager();
      await memory.add(entry('one', 'red apple', 1));
      await memory.add(entry('two', 'Green APPLE, red skin', 0));
      await memory.add(entry('three', 'red car', 1));
      await memory.add(entry('four', 'blue sky', 9));
    });

    test('orders by score, then time, then latest added', () async {
      expect(ids(await memory.retrieve('red apple apple', 10)),
          ['one', 'two', 'three']);
      expect(ids(await memory.retrieve('red', 10)), ['three', 'one', 'two']);
    });

    test('empty query, limits and unknown words', () async {
      expect(
          ids(await memory.retrieve('', 10)), ['four', 'three', 'one', 'two']);
      expect(ids(await memory.retrieve('', 1)), ['four']);
      expect(ids(await memory.retrieve(' ?! ', 10)),
          ['four', 'three', 'one', 'two']);
      expect(await memory.retrieve('red', 0), isEmpty);
      expect(await memory.retrieve('red', -1), isEmpty);
      expect(await memory.retrieve('zebra', 10), isEmpty);
      expect(await memory.retrieve('app', 10), isEmpty);
    });

    test('clear keeps other namespaces', () async {
      await memory.addToNamespace(entry('kept', 'x'), 'n');
      await memory.clear();
      expect(await memory.retrieve('', 10), isEmpty);
      expect(ids(await memory.retrieveFromNamespace('', 'n')), ['kept']);
    });

    test('replaces by id and keeps namespaces apart', () async {
      await memory.add(entry('one', 'yellow', 1));
      expect(ids(await memory.retrieve('yellow', 10)), ['one']);
      expect(ids(await memory.retrieve('', 10)), hasLength(4));
      await memory.addToNamespace(entry('one', 'other'), 'n');
      expect(ids(await memory.retrieveFromNamespace('', 'n')), ['one']);
      expect(
          ids(await memory.retrieveFromNamespace('', 'default')), hasLength(4));
      await memory.deleteEntry('one', 'n');
      expect(await memory.retrieveFromNamespace('', 'n'), isEmpty);
      await memory.clearNamespace('default');
      expect(await memory.retrieve('', 10), isEmpty);
    });
  });

  group('search', () {
    final rag = InMemoryRAGProvider()
      ..add('a', 'the cat sat', metadata: {'kind': 'pet'})
      ..add('b', 'the dog sat on the cat', metadata: {'kind': 'pet'})
      ..add('c', 'a cat car', metadata: {'kind': 'toy'})
      ..add('d', 'nothing here');

    Future<List<String?>> search(String query, [RAGOptions? options]) async => [
          for (final c in await rag.retrieve(query, options: options)) c.id,
        ];

    test('scores by the share of query words, in order added', () async {
      final chunks = await rag.retrieve('dog cat');
      expect(chunks.map((c) => c.id), ['b', 'a', 'c']);
      expect(chunks.map((c) => c.score), [1.0, 0.5, 0.5]);
      expect(chunks.first.metadata, {'kind': 'pet'});
      expect(chunks.first.documentId, 'b');
    });

    test('threshold, metadata, maximum and empty query', () async {
      expect(await search('dog cat', RAGOptions(scoreThreshold: 0.6)), ['b']);
      expect(await search('cat', RAGOptions(metadata: {'kind': 'toy'})), ['c']);
      expect(await search('cat', RAGOptions(maxResults: 2)), ['a', 'b']);
      expect(await search(''), isEmpty);
      expect(await search(' ?! '), isEmpty);
      expect(await search('zebra'), isEmpty);
    });
  });
}
