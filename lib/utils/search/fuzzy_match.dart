/// Typo-tolerant matching for [SearchMode.fuzzy].
///
/// Deliberately small and dependency-free: enough to show that fuzzy matching
/// is workable in this engine, not a ranking system. There is no score here —
/// a value either clears the threshold or it does not.
library;

/// Splits on anything that is not a letter or a digit, so trailing
/// punctuation is not charged as an edit. `Dupont, Jean` yields
/// `[dupont, jean]` rather than `[dupont,, jean]`.
final _wordBoundary = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

/// How many edits are forgiven for a needle of [length] characters.
///
/// Short needles are not fuzzed at all: below four characters almost every
/// word in a corpus is one edit away from almost every other, so the matches
/// are noise. The 4/8 steps follow Elasticsearch's `AUTO` fuzziness.
int fuzzyThreshold(int length) {
  if (length < 4) return 0;
  if (length < 8) return 1;
  return 2;
}

/// Whether any word of [value] is within [fuzzyThreshold] edits of [needle].
///
/// Both are expected to be normalized already — the engine applies its
/// case and diacritic pipeline before calling this.
///
/// Compares per word rather than against the whole field: `dupnt` is one edit
/// from `Dupont` but eight from `Dupont, Jean`, and it is the former that
/// decides whether contact search feels typo-tolerant.
bool fuzzyMatches(String value, String needle) {
  final threshold = fuzzyThreshold(needle.length);
  if (threshold == 0) return false;

  for (final word in value.split(_wordBoundary)) {
    if (word.isEmpty) continue;
    if ((word.length - needle.length).abs() > threshold) continue;
    if (_editDistance(word, needle, threshold) <= threshold) return true;
  }
  return false;
}

/// Optimal string alignment distance — Levenshtein plus adjacent
/// transposition as a single edit.
///
/// Plain Levenshtein charges `Amelei` vs `Amelie` two edits, which puts the
/// single commonest class of typo outside a threshold of 1. Counting a swap
/// once costs about five lines and buys most of fuzzy matching's value.
///
/// Returns early once every cell of a row exceeds [cutoff], since the caller
/// only cares whether the distance clears the threshold.
int _editDistance(String a, String b, int cutoff) {
  final rows = a.length + 1;
  final cols = b.length + 1;

  var previous = List<int>.generate(cols, (i) => i);
  var current = List<int>.filled(cols, 0);
  var beforePrevious = List<int>.filled(cols, 0);

  for (var i = 1; i < rows; i++) {
    current[0] = i;
    var best = current[0];

    for (var j = 1; j < cols; j++) {
      final substitution = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? 0 : 1;
      var cost = _min3(
        current[j - 1] + 1,
        previous[j] + 1,
        previous[j - 1] + substitution,
      );

      if (i > 1 &&
          j > 1 &&
          a.codeUnitAt(i - 1) == b.codeUnitAt(j - 2) &&
          a.codeUnitAt(i - 2) == b.codeUnitAt(j - 1)) {
        final transposed = beforePrevious[j - 2] + 1;
        if (transposed < cost) cost = transposed;
      }

      current[j] = cost;
      if (cost < best) best = cost;
    }

    if (best > cutoff) return cutoff + 1;

    final recycled = beforePrevious;
    beforePrevious = previous;
    previous = current;
    current = recycled;
  }

  return previous[cols - 1];
}

int _min3(int a, int b, int c) {
  final ab = a < b ? a : b;
  return ab < c ? ab : c;
}