import 'match_scoring.dart';
import 'query_tokens.dart';
import 'ranked_results.dart';
import 'text_folding.dart';

export 'text_folding.dart' show foldForSearch;

/// SimpleMatcher 4 — the stateless, index-free matcher, over multiple words.
///
/// A pure function of (query, candidate). Nothing is derived from the corpus,
/// so there is no lifecycle to wire in and no data left behind.
///
/// Matching folds text (accent- and case-insensitive) and splits the query on
/// whitespace, so tokens match **in any order, across fields**: `jean dup`
/// finds *Dupont, Jean*, and `jean gmail` finds a contact whose display name
/// carries `Jean` and whose address carries `gmail`.
///
/// Highlighting is deliberately absent. Marking the match would mean returning
/// match positions and mapping those offsets back through the folding, which
/// this matcher does not do; a highlighter that re-derives the match on the
/// raw string would mark nothing on exactly the matches folding buys. Results
/// are correct but unmarked.
///
/// Nothing here is Matrix-specific — this folder is portable as-is; it needs
/// only `unorm_dart` and `collection`.
///
/// See also:
///  * [foldForSearch], the folding rule.
///  * [QueryTokens], how a query is split.
///  * [scoreFields] and [matchQuality], how [rank] orders results.
///  * [RankedResults], the bounded best-N accumulator.
class SimpleMatcher4 {
  const SimpleMatcher4();

  /// Matches `candidate` against every token of `query`.
  ///
  /// An empty or all-whitespace `query` matches everything.
  bool matchesText(String query, String candidate) {
    final tokens = QueryTokens.of(query);
    if (tokens.isEmpty) return true;

    return tokens.allAppearIn(foldForSearch(candidate));
  }

  /// Keeps the items of `haystack` for which **every** token of `query` is
  /// found in **some** field extracted by `fieldExtractors`.
  ///
  /// Results come back in source order. Use [rank] to order them by how well
  /// they match.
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
              tokens.allAppearInAnyOf(_foldedFields(item, fieldExtractors)),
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
      (item) => tokens.allAppearInAnyOf(_foldedFields(item, extractors)),
    );
  }

  /// The matching items of `haystack`, best first, keeping at most `limit`.
  ///
  /// Fields are weighted by their position in `fieldExtractors` — call sites
  /// already list their fields most-significant first, so the ordering that is
  /// already there is the ordering used.
  List<T> rank<T>(
    String query,
    List<T> haystack, {
    required List<Iterable<String> Function(T)> fieldExtractors,
    int? limit,
  }) {
    final tokens = QueryTokens.of(query);
    if (tokens.isEmpty) {
      return limit == null
          ? List<T>.of(haystack)
          : haystack.take(limit).toList();
    }

    final results = RankedResults<T>(limit: limit);
    for (var index = 0; index < haystack.length; index++) {
      final item = haystack[index];
      final score = scoreFields(_weightedFields(item, fieldExtractors), tokens);
      if (score == null) continue;
      results.add(item, score, index);
    }

    return results.toList();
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

  /// As [_foldedFields], but carrying each field's weight: earlier extractors
  /// weigh more.
  List<WeightedField> _weightedFields<T>(
    T item,
    List<Iterable<String> Function(T)> fieldExtractors,
  ) {
    final fields = <WeightedField>[];
    var weight = fieldExtractors.length;
    for (final extract in fieldExtractors) {
      for (final value in extract(item)) {
        fields.add(WeightedField(foldForSearch(value), weight));
      }
      weight--;
    }

    return fields;
  }

  List<Iterable<String> Function(T)> _toStringExtractors<T>() => [
    (T item) => [item.toString()],
  ];
}
