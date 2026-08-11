// Proves the vendored packages resolve, build an index, and return hits under
// Dart 3. Guards the vendoring patches, not our own indexing code.
import 'package:flutter_test/flutter_test.dart';
import 'package:text_indexing/text_indexing.dart';

void main() {
  test('vendored InMemoryIndex builds and returns hits', () async {
    const docs = <String, Map<String, dynamic>>{
      'd1': {'name': 'Alexandre Paresy'},
      'd2': {'name': 'Alex Martin'},
    };

    final index = InMemoryIndex(
      analyzer: English.analyzer,
      collectionSize: docs.length,
      zones: const {'name': 1.0},
      k: 2,
      nGramRange: const NGramRange(1, 1),
    );
    await index.indexCollection(docs);

    final tokens = await English.analyzer.tokenizer('Alexandre');
    final postings = await index.getPostings(
      tokens.map((t) => t.term).toList(),
    );
    final docIds = postings.values.expand((e) => e.keys).toSet();

    expect(docIds, contains('d1'));
  });

  test('omitting nGramRange indexes phrases, so single words miss', () async {
    const docs = <String, Map<String, dynamic>>{
      'd1': {'name': 'Alexandre Paresy'},
    };

    final index = InMemoryIndex(
      analyzer: English.analyzer,
      collectionSize: docs.length,
      zones: const {'name': 1.0},
      k: 2,
      // nGramRange deliberately omitted.
    );
    await index.indexCollection(docs);

    final tokens = await English.analyzer.tokenizer('Alexandre');
    final postings = await index.getPostings(
      tokens.map((t) => t.term).toList(),
    );

    expect(postings.values.expand((e) => e.keys), isEmpty);
  });
}
