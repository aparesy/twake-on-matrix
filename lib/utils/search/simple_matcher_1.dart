/// SimpleMatcher 1 — the stateless, index-free matcher.
///
/// A pure function of (query, candidate): case-insensitive substring matching
/// on the raw string, with **no diacritic folding**. Nothing is derived from
/// the corpus, so there is no lifecycle to wire in and no data left behind.
///
/// Folding is off unconditionally rather than opt-out per call site. That is
/// the whole point of this matcher: highlighting re-derives the match with a
/// case-insensitive regex over the raw string (see
/// `String.buildHighlightTextSpans`), so as long as matching stays on the raw
/// string too, a row that matches is a row that highlights.
///
/// The accepted cost is that accented and Vietnamese queries keep failing:
/// `cafe` does not find `Café Central`. Turning folding on is SimpleMatcher 2,
/// and it has to answer for highlighting.
///
/// Nothing here is Matrix-specific — this file is portable as-is.
class SimpleMatcher1 {
  const SimpleMatcher1();

  /// Matches `candidate` against `query`, case-insensitively.
  ///
  /// An empty `query` matches everything.
  bool matchesText(String query, String candidate) {
    return _matches(candidate, query.toLowerCase());
  }

  /// Keeps the items of `haystack` for which at least one field extracted by
  /// `fieldExtractors` matches `query`.
  List<T> matchAnyField<T>(
    String query,
    List<T> haystack, {
    required List<Iterable<String> Function(T)> fieldExtractors,
  }) {
    final normalizedQuery = query.toLowerCase();

    return haystack
        .where(
          (item) => _anyFieldMatches(item, fieldExtractors, normalizedQuery),
        )
        .toList();
  }

  /// Same as [matchAnyField], but `fieldExtractors` is optional: when omitted,
  /// each item is matched via its `toString()`.
  List<T> match<T>(
    String query,
    List<T> haystack, {
    List<Iterable<String> Function(T)>? fieldExtractors,
  }) {
    return matchAnyField(
      query,
      haystack,
      fieldExtractors: fieldExtractors ?? _toStringExtractors<T>(),
    );
  }

  /// Returns `true` if `query` matches at least one item in `haystack`.
  bool anyMatch<T>(
    String query,
    List<T> haystack, {
    List<Iterable<String> Function(T)>? fieldExtractors,
  }) {
    final extractors = fieldExtractors ?? _toStringExtractors<T>();
    final normalizedQuery = query.toLowerCase();

    return haystack.any(
      (item) => _anyFieldMatches(item, extractors, normalizedQuery),
    );
  }

  /// `normalizedQuery` is expected to be lower-cased already, so a scan over a
  /// haystack lower-cases the query once rather than once per candidate.
  bool _matches(String candidate, String normalizedQuery) {
    return candidate.toLowerCase().contains(normalizedQuery);
  }

  bool _anyFieldMatches<T>(
    T item,
    List<Iterable<String> Function(T)> fieldExtractors,
    String normalizedQuery,
  ) {
    return fieldExtractors.any(
      (extract) =>
          extract(item).any((value) => _matches(value, normalizedQuery)),
    );
  }

  List<Iterable<String> Function(T)> _toStringExtractors<T>() => [
    (T item) => [item.toString()],
  ];
}
