import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:matrix/matrix.dart';

import 'indexed_corpus.dart';
import 'search_index_service.dart';

/// The difference between what `SearchEngine` returned and what the index found.
class SearchDivergence {
  final IndexedCorpus corpus;
  final String needle;
  final Set<String> engineIds;
  final Set<String> indexIds;
  final Duration indexDuration;

  /// The `client.clientName` that built the index corpus this was compared
  /// against, or `null` if the corpus is not client-scoped or was never
  /// built. `SearchEngine`'s side always runs against the *active* client's
  /// data — in a multi-account session this can be a different client than
  /// the one that built the index (see the KNOWN LIMITATION on
  /// `SearchIndexBootstrap`), which makes any resulting divergence spurious
  /// rather than a genuine analyzer miss. Carrying the name through
  /// [describe] lets that be spotted and discarded during analysis.
  final String? builtByClient;

  const SearchDivergence({
    required this.corpus,
    required this.needle,
    required this.engineIds,
    required this.indexIds,
    required this.indexDuration,
    this.builtByClient,
  });

  /// Results `SearchEngine` found that the index did not — the regression case.
  Set<String> get missedByIndex => engineIds.difference(indexIds);

  /// Results the index found that `SearchEngine` did not.
  Set<String> get inventedByIndex => indexIds.difference(engineIds);

  bool get isDivergent =>
      missedByIndex.isNotEmpty || inventedByIndex.isNotEmpty;

  String describe() =>
      '[SearchIndexShadow] ${corpus.name} '
      'needle="$needle" '
      'engine=${engineIds.length} index=${indexIds.length} '
      'missed=${missedByIndex.toList()} '
      'invented=${inventedByIndex.toList()} '
      'indexUs=${indexDuration.inMicroseconds} '
      'builtBy=${builtByClient ?? "unknown"}';
}

/// Runs the experimental index alongside `SearchEngine` and logs the difference.
///
/// [compare] is fire-and-forget by design. Every search call site in the app is
/// synchronous while the whole `text_indexing` API returns `Future`, so rather
/// than propagate `async` into widget code, this takes results the engine has
/// already computed, returns immediately, and does the index lookup in an
/// unawaited microtask.
///
/// It can never change or delay a search result, and it no-ops outside
/// [kDebugMode].
class SearchShadowComparator {
  final SearchIndexService _service;

  SearchShadowComparator({required SearchIndexService service})
    : _service = service;

  void compare(
    IndexedCorpus corpus,
    String needle,
    Iterable<String> engineIds,
  ) {
    if (!kDebugMode || needle.trim().isEmpty) return;

    // Snapshot now: the caller's collection may be mutated before the
    // microtask runs.
    final snapshot = engineIds.toSet();

    unawaited(
      Future(() async {
        final divergence = await _compare(corpus, needle, snapshot);
        if (divergence.isDivergent) {
          Logs().d(divergence.describe());
        }
      }).catchError((Object error, StackTrace stackTrace) {
        // Never let the experiment surface as an app-level failure.
        Logs().w('[SearchIndexShadow] comparison failed', error, stackTrace);
      }),
    );
  }

  /// Awaitable form of [compare], for tests.
  Future<SearchDivergence> compareForTest(
    IndexedCorpus corpus,
    String needle,
    Iterable<String> engineIds,
  ) => _compare(corpus, needle, engineIds.toSet());

  Future<SearchDivergence> _compare(
    IndexedCorpus corpus,
    String needle,
    Set<String> engineIds,
  ) async {
    final stopwatch = Stopwatch()..start();
    final indexIds = await _service.query(corpus, needle);
    stopwatch.stop();

    return SearchDivergence(
      corpus: corpus,
      needle: needle,
      engineIds: engineIds,
      indexIds: indexIds,
      indexDuration: stopwatch.elapsed,
      builtByClient: _service.builtByClient(corpus),
    );
  }
}
