import 'query_tokens.dart';
import 'text_folding.dart';

export 'text_folding.dart' show foldForSearch;

/// SimpleMatcher 4 — a stateless, index-free matcher over multiple words.
///
/// Folds text (accent- and case-insensitive), splits the query on whitespace,
/// and keeps a candidate as soon as **any** token lands in **any** field: a
/// multi-word query is an OR. Tokens match typo-tolerantly, so `dupnt` finds
/// *Dupont*.
///
/// No scoring, no ranking: results keep the haystack's own order.
class SimpleMatcher4 {
  const SimpleMatcher4();

  /// An empty or all-whitespace `query` matches everything.
  bool matchesText(String query, String candidate) {
    final tokens = QueryTokens.of(query);
    if (tokens.isEmpty) return true;

    return tokens.anyAppearIn(foldForSearch(candidate));
  }

  /// Keeps the items of `haystack` for which any token of `query` is found in
  /// some field extracted by `fieldExtractors`, in source order.
  List<T> matchAnyField<T>(
    String query,
    List<T> haystack, {
    required List<Iterable<String> Function(T)> fieldExtractors,
  }) {
    final tokens = QueryTokens.of(query);
    if (tokens.isEmpty) return List<T>.of(haystack);

    return haystack
        .where(
          (item) =>
              tokens.anyAppearInAnyOf(_foldedFields(item, fieldExtractors)),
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
    final tokens = QueryTokens.of(query);
    if (tokens.isEmpty) return haystack.isNotEmpty;

    return haystack.any(
      (item) => tokens.anyAppearInAnyOf(_foldedFields(item, extractors)),
    );
  }

  /// Folds each field once, so testing many tokens against one item does not
  /// re-run the fold per token.
  List<String> _foldedFields<T>(
    T item,
    List<Iterable<String> Function(T)> fieldExtractors,
  ) {
    return [
      for (final extract in fieldExtractors)
        for (final value in extract(item)) foldForSearch(value),
    ];
  }

  List<Iterable<String> Function(T)> _toStringExtractors<T>() => [
    (T item) => [item.toString()],
  ];
}