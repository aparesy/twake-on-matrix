import 'steps/diacritic_strip_step.dart';

export 'steps/diacritic_strip_step.dart' show UnicodeDecomposition;

enum SearchMode {
  exact,
  substring,

  /// [substring], widened to forgive typos: a value also matches when any of
  /// its words is within a bounded edit distance of the needle. Widening
  /// rather than replacing means switching a call site to [fuzzy] can only
  /// add results, never drop one that matches under [substring].
  fuzzy,
}

class SearchOptions {
  final bool caseSensitive;
  final bool diacriticSensitive;
  final UnicodeDecomposition diacriticDecomposition;
  final SearchMode mode;

  const SearchOptions({
    this.caseSensitive = false,
    this.diacriticSensitive = true,
    this.diacriticDecomposition = UnicodeDecomposition.nfd,
    this.mode = SearchMode.substring,
  });
}
