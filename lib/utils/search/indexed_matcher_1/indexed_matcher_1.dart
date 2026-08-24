import 'dart:async';

import 'package:flutter/foundation.dart';

import '../search_engine.dart';
import '../search_options.dart';
import 'corpus_fingerprint.dart';
import 'index_cache.dart';
import 'lunr_index.dart';

/// The lunr-backed search facade.
///
/// Mirrors [SearchEngine]'s API so call sites change one type name. Holds a
/// [SearchEngine] as the fallback engine and as the `matchesText`
/// implementation.
///
/// [SearchOptions] is **accepted and ignored**: lunr always lowercases, never
/// folds diacritics, and matches by term rather than substring. Falling back
/// whenever options were non-default would mean the index never ran at all,
/// since every corpus call site passes `diacriticSensitive: false`.
class IndexedMatcher1 {
  final SearchEngine _fallback;
  final IndexCache _cache = IndexCache();
  final Set<Type> _staticTypes = {};

  int _openSurfaces = 0;

  IndexedMatcher1(this._fallback);

  /// Marks `T` as derived from constants, so its index survives
  /// [releaseSurface] and is dropped only by [clearAll].
  void markStatic(Type type) => _staticTypes.add(type);

  /// Builds `T`'s index ahead of the first search. Pass exactly the haystack
  /// and extractors the call site will pass, or the fingerprint will not match
  /// and the warm-up is wasted.
  void warm<T>(
    List<T> haystack, {
    required List<Iterable<String> Function(T)> fieldExtractors,
  }) {
    if (haystack.isEmpty || fieldExtractors.isEmpty) return;
    final fingerprint = corpusFingerprint(haystack, fieldExtractors);
    if (_cache.get(T, fingerprint) != null) return;
    if (_cache.isPoisoned(T, fingerprint)) return;
    _build<T>(haystack, fieldExtractors, fingerprint);
  }

  void acquireSurface() => _openSurfaces++;

  /// Drops session indexes once the last search surface closes.
  void releaseSurface() {
    if (_openSurfaces > 0) _openSurfaces--;
    if (_openSurfaces == 0) _cache.clearSession();
  }

  /// Drops every index. Call on logout and `clearCache()`.
  void clearAll() {
    _openSurfaces = 0;
    _cache.clearAll();
  }

  /// One candidate is not a corpus, so there is nothing to index. Structural,
  /// not an optimisation.
  bool matchesText(
    String needle,
    String haystack, {
    SearchOptions options = const SearchOptions(),
  }) => _fallback.matchesText(needle, haystack, options: options);

  List<T> matchAnyField<T>(
    String needle,
    List<T> haystack, {
    required List<Iterable<String> Function(T)> fieldExtractors,
    SearchOptions options = const SearchOptions(),
  }) {
    // lunr with zero terms returns zero hits. Without this short-circuit every
    // list in the app blanks when the search box is cleared.
    if (needle.trim().isEmpty) return List<T>.of(haystack);

    final index = _indexFor<T>(haystack, fieldExtractors);
    if (index == null) {
      return _fallback.matchAnyField(
        needle,
        haystack,
        fieldExtractors: fieldExtractors,
        options: options,
      );
    }

    return [
      for (final scored in index.query(needle))
        if (scored.position < haystack.length) haystack[scored.position],
    ];
  }

  List<T> match<T>(
    String needle,
    List<T> haystack, {
    List<Iterable<String> Function(T)>? fieldExtractors,
    SearchOptions options = const SearchOptions(),
  }) => matchAnyField(
    needle,
    haystack,
    fieldExtractors: fieldExtractors ?? _toStringExtractors<T>(),
    options: options,
  );

  bool anyMatch<T>(
    String needle,
    List<T> haystack, {
    List<Iterable<String> Function(T)>? fieldExtractors,
    SearchOptions options = const SearchOptions(),
  }) => matchAnyField(
    needle,
    haystack,
    fieldExtractors: fieldExtractors ?? _toStringExtractors<T>(),
    options: options,
  ).isNotEmpty;

  /// The index for this exact population, or `null` if it is not built yet.
  ///
  /// On a miss the build is scheduled in a microtask rather than run inline.
  /// lunr's API is synchronous, so building here would block the isolate for
  /// the full build on the keystroke that missed. Deferring relocates that
  /// stall to a later frame and lets [SearchEngine] answer meanwhile — it does
  /// not remove it; a microtask still runs on the main isolate.
  LunrIndex? _indexFor<T>(
    List<T> haystack,
    List<Iterable<String> Function(T)> fieldExtractors,
  ) {
    if (haystack.isEmpty || fieldExtractors.isEmpty) return null;

    final fingerprint = corpusFingerprint(haystack, fieldExtractors);
    final cached = _cache.get(T, fingerprint);
    if (cached != null) return cached;
    if (_cache.isPoisoned(T, fingerprint)) return null;

    // Snapshot now: several call sites (e.g. `blockedUsers`,
    // `filteredRoomsForAll`) pass a caller-owned list that may be mutated in
    // place before this microtask runs. Building from the live reference
    // then would index content that no longer matches the fingerprint taken
    // above, and a later query against the *old* content would wrongly hit
    // that cache entry with positions from the *new* one.
    final snapshot = List<T>.of(haystack);
    scheduleMicrotask(
      () => _build<T>(snapshot, fieldExtractors, fingerprint),
    );
    return null;
  }

  void _build<T>(
    List<T> haystack,
    List<Iterable<String> Function(T)> fieldExtractors,
    int fingerprint,
  ) {
    if (_cache.get(T, fingerprint) != null) return;
    try {
      final documents = [
        for (final item in haystack)
          [for (final extract in fieldExtractors) extract(item).join(' ')],
      ];
      _cache.put(
        T,
        fingerprint,
        LunrIndex.build(documents),
        isStatic: _staticTypes.contains(T),
      );
    } catch (error, stackTrace) {
      // Never surface a search failure. Stop retrying this population and let
      // SearchEngine keep answering it.
      debugPrint('IndexedMatcher1: build failed for $T: $error\n$stackTrace');
      _cache.poison(T, fingerprint);
    }
  }

  List<Iterable<String> Function(T)> _toStringExtractors<T>() => [
    (T item) => [item.toString()],
  ];
}
