import 'query_tokens.dart';

/// A folded field value, carrying how much its field counts towards the score.
class WeightedField {
  final String text;
  final int weight;

  const WeightedField(this.text, this.weight);
}

/// The score of one item, or `null` when some token matches no field at all —
/// every token must land somewhere for the item to match.
///
/// Scoring is a pure function of (query, item): there are no corpus statistics
/// here, since those need an index. Each token scores by how cleanly it lands
/// in its best field, weighted by that field's significance, and the item's
/// score is the sum over tokens.
int? scoreFields(List<WeightedField> fields, QueryTokens query) {
  var total = 0;
  for (final token in query.tokens) {
    var best = 0;
    for (final field in fields) {
      final quality = matchQuality(field.text, token);
      if (quality == 0) continue;
      final weighted = quality * field.weight;
      if (weighted > best) best = weighted;
    }
    if (best == 0) return null;
    total += best;
  }

  return total;
}

/// How cleanly `token` lands in `field`, scored on its *best* occurrence.
/// Both are already folded.
///
/// Whole field beats field prefix beats word start beats mid-word, which is
/// what stops an incidental mid-word hit from outranking an exact one.
///
/// Taking the first occurrence would under-score `dupont` in `bdupont dupont`,
/// reading it as mid-word when it also starts a word.
int matchQuality(String field, String token) {
  var index = field.indexOf(token);
  if (index < 0) return 0;
  if (field.length == token.length) return 4;
  if (index == 0) return 3;

  // Nothing better than a word start is reachable past index 0, so the first
  // one found wins.
  while (index >= 0) {
    if (_startsWord(field, index)) return 2;
    index = field.indexOf(token, index + 1);
  }

  return 1;
}

final _letterOrDigit = RegExp(r'[\p{L}\p{N}]', unicode: true);

/// Whether the match at `index` begins a word: anything that is not a letter
/// or a digit precedes it. Keeps `dup` scoring as a word start in
/// `dupont, jean` and in `a.dupont`, but not in `bdupont`.
///
/// Folding lower-cases and strips marks but does not reduce to ASCII, so this
/// has to stay Unicode-aware — Cyrillic and CJK text must not read as one long
/// run of word boundaries.
bool _startsWord(String field, int index) {
  return !_letterOrDigit.hasMatch(field[index - 1]);
}
