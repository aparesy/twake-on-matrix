// `hide Set`: lunr exports its own `Set` class (a query-time token set), which
// otherwise shadows `dart:core`'s Set throughout this file.
import 'package:lunr/lunr.dart' hide Set;

import 'corpus_adapter.dart';
import 'indexed_corpus.dart';

/// How a needle's tokens are turned into lunr query clauses.
///
/// `SearchEngine` matches by normalized substring, so no single lunr mode is
/// equivalent to it. All three are exposed and pinned by characterization
/// tests; [SearchIndexService.defaultQueryMode] picks the one the shadow
/// comparison actually runs with.
enum LunrQueryMode {
  /// Whole-term lookup through lunr's search pipeline (the stemmer).
  /// `Amelie` -> `ameli`. lunr's own default, and the closest analogue
  /// to what the `text_indexing` experiment measured.
  exactTerm,

  /// Trailing wildcard: `amel` -> `amel*`. The pipeline is bypassed, exactly
  /// as lunr's own query parser does for wildcard terms — the stemmer would
  /// otherwise mangle a partial word, and the trimmer would strip the `*`.
  prefix,

  /// Leading and trailing wildcard: `mel` -> `*mel*`. The nearest thing lunr
  /// offers to `SearchEngine`'s `contains`, at the cost of walking the whole
  /// token set per query.
  substring,

  /// [exactTerm] OR [prefix], as two optional clauses per token — the
  /// typeahead pattern lunr's own guide recommends.
  ///
  /// Neither half is usable alone here, because the index pipeline stems:
  /// `Amelie Laurent` enters the vocabulary as `ameli`. [prefix] then
  /// finds `amel` but *not* the full `amelie` (`amelie*` is longer than
  /// the stem it would have to match), while [exactTerm] finds `amelie`
  /// and not `amel`. Only the union behaves the way a user typing into a
  /// search box expects.
  termOrPrefix,
}

/// Owns one lunr [Index] per [IndexedCorpus].
///
/// Experimental. Nothing here feeds the UI — results are compared against
/// `SearchEngine` by `SearchShadowComparator` and logged.
///
/// The whole lunr API is **synchronous**, unlike `text_indexing`'s. That
/// removes every `Future` from this layer, but it also means [rebuild] blocks
/// the calling isolate for the full build — see `SearchIndexBootstrap`, which
/// debounces the one corpus that rebuilds often.
///
/// Indexes are rebuilt wholesale rather than updated incrementally: lunr
/// indexes are immutable once built, so a stale document would otherwise
/// linger forever.
class SearchIndexService {
  /// Reserved document key carrying the lunr `ref`.
  ///
  /// Adapters emit `docId -> fields`, while `Builder.add` wants one flat map
  /// containing the ref, so the id is injected under this key at build time.
  /// It is never declared as a field, so it is not itself searchable.
  static const String refField = '__ref';

  /// The mode `SearchShadowComparator` measures with.
  ///
  /// [LunrQueryMode.termOrPrefix] rather than [LunrQueryMode.exactTerm]: every
  /// call site in this app searches as the user types, so an exact-term index
  /// would report a divergence on every keystroke that is not yet a whole
  /// word, swamping the signal this experiment exists to collect. This is the
  /// most favourable mode lunr offers without a custom pipeline, so the
  /// divergences it still logs are a floor, not an artefact of a bad setting.
  static const LunrQueryMode defaultQueryMode = LunrQueryMode.termOrPrefix;

  final Map<IndexedCorpus, Index> _indexes = {};
  final Map<IndexedCorpus, DateTime> _builtAt = {};
  final Map<IndexedCorpus, String?> _builtByClient = {};

  /// [builtByClient] records which client's data this rebuild came from, so
  /// a later divergence log line can be matched back to the account that
  /// searched it — see [builtByClient] and the multi-account KNOWN
  /// LIMITATION on `SearchIndexBootstrap`. `null` for corpora that are not
  /// client-scoped (contacts, slash commands).
  void rebuild(
    IndexedCorpus corpus,
    IndexDocuments docs, {
    String? builtByClient,
  }) {
    final fieldNames = corpus.fields.keys.toList();

    _indexes[corpus] = lunr((Builder builder) {
      builder.ref = refField;
      for (final field in corpus.fields.entries) {
        builder.field(field.key, {'boost': field.value});
      }
      for (final doc in docs.entries) {
        // Every declared field is written explicitly: `Builder.add` reads
        // missing fields as `'${doc[name]}'`, which stringifies a null into
        // the literal token `null` and indexes it.
        builder.add({
          refField: doc.key,
          for (final name in fieldNames) name: doc.value[name] ?? '',
        });
      }
    });
    _builtAt[corpus] = DateTime.now();
    _builtByClient[corpus] = builtByClient;
  }

  /// Document ids matching [needle], or empty if [corpus] is not yet built.
  ///
  /// The needle goes through lunr's own tokenizer (whitespace/hyphen split and
  /// lowercase) so query tokens are produced the same way indexed ones were.
  /// Clauses are built programmatically rather than through `Index.search`:
  /// needles are raw user input, and lunr's query syntax would parse `:`, `+`,
  /// `-`, `~` and `^` as operators — or throw `QueryParseError`.
  Set<String> query(
    IndexedCorpus corpus,
    String needle, {
    LunrQueryMode? mode,
  }) {
    final index = _indexes[corpus];
    if (index == null || needle.trim().isEmpty) return const {};

    final terms = tokenizer(needle).map((token) => token.toString()).toList();
    if (terms.isEmpty) return const {};

    final effectiveMode = mode ?? defaultQueryMode;
    final matches = index.query((query) {
      for (final term in terms) {
        // Clauses default to OPTIONAL, so several per term union their hits.
        for (final clause in _clausesFor(effectiveMode)) {
          query.term(term, clause);
        }
      }
    });
    return matches.map((match) => match.ref).toSet();
  }

  List<Clause> _clausesFor(LunrQueryMode mode) {
    switch (mode) {
      case LunrQueryMode.exactTerm:
        return [Clause(usePipeline: true)];
      case LunrQueryMode.prefix:
        return [Clause(usePipeline: false, wildcard: Query_wildcard_TRAILING)];
      case LunrQueryMode.substring:
        return [
          Clause(
            usePipeline: false,
            wildcard: Query_wildcard_LEADING | Query_wildcard_TRAILING,
          ),
        ];
      case LunrQueryMode.termOrPrefix:
        return [
          ..._clausesFor(LunrQueryMode.exactTerm),
          ..._clausesFor(LunrQueryMode.prefix),
        ];
    }
  }

  bool isBuilt(IndexedCorpus corpus) => _indexes.containsKey(corpus);

  DateTime? builtAt(IndexedCorpus corpus) => _builtAt[corpus];

  /// The `client.clientName` that built [corpus]'s current index, or `null`
  /// if it was never built or is not client-scoped. See [rebuild].
  String? builtByClient(IndexedCorpus corpus) => _builtByClient[corpus];

  int vocabularyLength(IndexedCorpus corpus) =>
      _indexes[corpus]?.invertedIndex.length ?? 0;
}