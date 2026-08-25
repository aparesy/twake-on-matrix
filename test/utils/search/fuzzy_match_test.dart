import 'package:fluffychat/utils/search/fuzzy_match.dart';
import 'package:fluffychat/utils/search/simple_matcher_4/simple_matcher_4.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const matcher = SimpleMatcher4();

  bool matches(String needle, String value) =>
      matcher.matchesText(needle, value);

  group('typos within the threshold match', () {
    test('a substitution is forgiven', () {
      expect(matches('wondrland', 'wonderland'), isTrue);
    });

    test('a deletion is forgiven', () {
      expect(matches('dupnt', 'Dupont'), isTrue);
    });

    test('a transposition is forgiven', () {
      expect(matches('Amelei', 'Amelie'), isTrue);
    });
  });

  // Fuzzy compares the needle against each *word* of the value. Comparing it
  // against the whole field would make `dupnt` vs `Dupont, Jean` a distance of
  // 8 and never match, which is the case that matters for contact search.
  group('matching is per word, not per field', () {
    test('a typo matches one word of a multi-word field', () {
      expect(matches('dupnt', 'Dupont, Jean'), isTrue);
    });

    test('a typo matches a later word of a multi-word field', () {
      expect(matches('Jaen', 'Dupont, Jean'), isTrue);
    });

    test('punctuation does not count against the distance', () {
      // Splitting on whitespace alone would leave the word as `dupont,`,
      // putting `dupnt` two edits away instead of one.
      expect(matches('dupnt', 'Dupont, Jean'), isTrue);
    });
  });

  // False positives dominate below four characters, so short needles are not
  // fuzzed at all.
  group('short needles do not fuzz', () {
    test('a typo in a three-character needle is not forgiven', () {
      expect(matches('jen', 'Jean'), isFalse);
    });

    test('a three-character needle still matches as a substring', () {
      expect(matches('jea', 'Jean'), isTrue);
    });

    // Zero edits forgiven is still a match at distance zero, independently of
    // the `contains` that the matcher ORs in front of this.
    test('an exact word matches at a threshold of zero', () {
      expect(fuzzyMatches('bob dupont', 'bob'), isTrue);
      expect(fuzzyMatches('bob dupont', 'bab'), isFalse);
    });
  });

  group('the threshold is bounded by needle length', () {
    test('distance 1 is allowed at length 5', () {
      expect(matches('Dupnt', 'Dupont'), isTrue);
    });

    test('distance 2 is rejected at length 5', () {
      expect(matches('Dpnt', 'Dupont'), isFalse);
    });

    test('distance 2 is allowed at length 8 or more', () {
      expect(matches('wondrlnd', 'wonderland'), isTrue);
    });

    test('an unrelated word never matches', () {
      expect(matches('wonderland', 'Dupont'), isFalse);
    });
  });

  // Fuzzy widens substring rather than replacing it, so nothing that matched
  // on a plain `contains` stops matching.
  group('fuzzy widens substring rather than replacing it', () {
    test('an infix still matches', () {
      expect(matches('melie', 'Amelie'), isTrue);
    });

    test('a prefix of a longer word still matches', () {
      expect(matches('wonder', 'wonderland'), isTrue);
    });
  });
}