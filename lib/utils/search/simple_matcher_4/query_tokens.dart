import 'text_folding.dart';

final _whitespace = RegExp(r'\s+');

/// A search query, folded and split into whitespace-separated tokens.
///
/// Tokens are satisfied in any order and may land in different fields, and
/// **every** token must be found for the query to match — matches are not
/// admitted by how many tokens hit.
///
/// The last token needs no special treatment even though it is usually still
/// being typed: tokens are tested with `contains`, which already subsumes
/// prefix. That stops being true for a matcher that compares tokens exactly,
/// which is the indexed case.
class QueryTokens {
  final List<String> tokens;

  const QueryTokens._(this.tokens);

  factory QueryTokens.of(String query) {
    return QueryTokens._(
      foldForSearch(
        query,
      ).split(_whitespace).where((token) => token.isNotEmpty).toList(),
    );
  }

  /// An empty or all-whitespace query, which matches everything.
  bool get isEmpty => tokens.isEmpty;

  bool get isNotEmpty => tokens.isNotEmpty;

  int get length => tokens.length;

  /// Whether every token appears somewhere in `foldedText`.
  bool allAppearIn(String foldedText) => tokens.every(foldedText.contains);

  /// Whether every token appears in at least one of `foldedFields`.
  bool allAppearInAnyOf(List<String> foldedFields) {
    return tokens.every(
      (token) => foldedFields.any((field) => field.contains(token)),
    );
  }
}
