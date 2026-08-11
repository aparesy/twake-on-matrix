// text_indexing.dart:14 re-exports all of text_analysis, so `English`,
// `TextAnalyzer` and `Token` resolve through this single import. Importing
// text_analysis as well trips the `unnecessary_import` lint.
import 'package:text_indexing/text_indexing.dart';

import 'corpus_adapter.dart';
import 'indexed_corpus.dart';

/// Owns one in-memory inverted index per [IndexedCorpus].
///
/// Experimental. Nothing here feeds the UI — results are compared against
/// `SearchEngine` by `SearchShadowComparator` and logged.
///
/// Indexes are rebuilt wholesale rather than updated incrementally: the package
/// offers no removal API, so a stale document would otherwise linger forever.
class SearchIndexService {
  final Map<IndexedCorpus, InMemoryIndex> _indexes = {};
  final Map<IndexedCorpus, DateTime> _builtAt = {};
  final Map<IndexedCorpus, String?> _builtByClient = {};

  /// The analyzer used both to build indexes and to analyze query needles.
  ///
  /// English-only: it applies Porter stemming, drops diacritics inconsistently
  /// and produces no tokens at all for CJK. That mismatch with `SearchEngine`
  /// is the finding this experiment exists to quantify; see the
  /// characterization tests.
  static const TextAnalyzer analyzer = English.analyzer;

  /// [builtByClient] records which client's data this rebuild came from, so
  /// a later divergence log line can be matched back to the account that
  /// searched it — see [builtByClient] and the multi-account KNOWN
  /// LIMITATION on `SearchIndexBootstrap`. `null` for corpora that are not
  /// client-scoped (contacts, slash commands).
  Future<void> rebuild(
    IndexedCorpus corpus,
    IndexDocuments docs, {
    String? builtByClient,
  }) async {
    final index = InMemoryIndex(
      analyzer: analyzer,
      collectionSize: docs.length,
      zones: corpus.zones,
      k: 2,
      // Required. Without it the index stores whole keyword phrases instead of
      // terms, vocabulary size collapses to ~1 entry per document, and every
      // single-word query returns zero hits.
      nGramRange: const NGramRange(1, 1),
    );
    await index.indexCollection(docs);

    _indexes[corpus] = index;
    _builtAt[corpus] = DateTime.now();
    _builtByClient[corpus] = builtByClient;
  }

  /// Document ids matching [needle], or empty if [corpus] is not yet built.
  ///
  /// [needle] is analyzed with the same [analyzer] that built the index —
  /// looking up raw text against a stemmed vocabulary always misses.
  Future<Set<String>> query(IndexedCorpus corpus, String needle) async {
    final index = _indexes[corpus];
    if (index == null || needle.trim().isEmpty) return const {};

    final tokens = await analyzer.tokenizer(needle);
    final terms = tokens.map((token) => token.term).toSet().toList();
    if (terms.isEmpty) return const {};

    final postings = await index.getPostings(terms);
    // PostingsMap: term -> docId -> zone -> positions.
    return postings.values.expand((docs) => docs.keys).toSet();
  }

  bool isBuilt(IndexedCorpus corpus) => _indexes.containsKey(corpus);

  DateTime? builtAt(IndexedCorpus corpus) => _builtAt[corpus];

  /// The `client.clientName` that built [corpus]'s current index, or `null`
  /// if it was never built or is not client-scoped. See [rebuild].
  String? builtByClient(IndexedCorpus corpus) => _builtByClient[corpus];

  int vocabularyLength(IndexedCorpus corpus) =>
      _indexes[corpus]?.dictionary.length ?? 0;
}
