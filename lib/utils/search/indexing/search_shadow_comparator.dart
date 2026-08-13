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
  final LunrQueryMode mode;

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
    required this.mode,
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
      'mode=${mode.name} '
      'engine=${engineIds.length} index=${indexIds.length} '
      'missed=${missedByIndex.toList()} '
      'invented=${inventedByIndex.toList()} '
      'indexUs=${indexDuration.inMicroseconds} '
      'builtBy=${builtByClient ?? "unknown"}';
}

/// Runs the experimental index alongside `SearchEngine` and logs the difference.
///
/// lunr queries synchronously, so unlike the `text_indexing` version this could
/// run inline. It deliberately does not: [compare] still defers into an
/// unawaited microtask so the experiment can never add latency to the
/// keystroke that triggered it, however cheap the lookup turns out to be.
///
/// It can never change a search result, and it no-ops outside [kDebugMode].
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
      Future(() {
        final divergence = _compare(corpus, needle, snapshot);
        if (divergence.isDivergent) {
          Logs().d(divergence.describe());
        }
      }).catchError((Object error, StackTrace stackTrace) {
        // Never let the experiment surface as an app-level failure.
        Logs().w('[SearchIndexShadow] comparison failed', error, stackTrace);
      }),
    );
  }

  /// Directly invocable form of [compare], for tests.
  @visibleForTesting
  SearchDivergence compareForTest(
    IndexedCorpus corpus,
    String needle,
    Iterable<String> engineIds,
  ) => _compare(corpus, needle, engineIds.toSet());

  SearchDivergence _compare(
    IndexedCorpus corpus,
    String needle,
    Set<String> engineIds,
  ) {
    final stopwatch = Stopwatch()..start();
    final indexIds = _service.query(corpus, needle);
    stopwatch.stop();

    return SearchDivergence(
      corpus: corpus,
      needle: needle,
      engineIds: engineIds,
      indexIds: indexIds,
      indexDuration: stopwatch.elapsed,
      mode: SearchIndexService.defaultQueryMode,
      builtByClient: _service.builtByClient(corpus),
    );
  }
}