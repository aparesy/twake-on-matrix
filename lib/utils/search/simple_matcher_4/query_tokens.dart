import '../fuzzy_match.dart';
import 'text_folding.dart';

final _whitespace = RegExp(r'\s+');

/// A search query, folded and split into whitespace-separated tokens.
///
/// Tokens are satisfied in any order, may land in different fields, and **any**
/// one of them is enough to match — a multi-word query reads as an OR, so
/// typing a second word widens the results rather than narrowing them.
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

  /// Whether any token hits `foldedText`.
  bool anyAppearIn(String foldedText) =>
      tokens.any((token) => _hits(foldedText, token));

  /// Whether any token hits at least one of `foldedFields`.
  bool anyAppearInAnyOf(List<String> foldedFields) {
    return tokens.any(
      (token) => foldedFields.any((field) => _hits(field, token)),
    );
  }

  /// Substring first, then typo tolerance — [fuzzyMatches] only widens.
  /// Both arguments are already folded, which is what it expects. Tokens under
  /// four characters are not fuzzed (see [fuzzyThreshold]), so typing a prefix
  /// behaves exactly as substring matching does.
  static bool _hits(String foldedField, String token) =>
      foldedField.contains(token) || fuzzyMatches(foldedField, token);
}