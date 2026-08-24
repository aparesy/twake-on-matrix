import 'package:fluffychat/utils/search/indexed_matcher_1/indexed_matcher_1.dart';
import 'package:fluffychat/utils/search/search_engine.dart';
import 'package:flutter_test/flutter_test.dart';

Iterable<String> _identityField(String s) => [s];

void main() {
  late IndexedMatcher1 matcher;

  const extractors = <Iterable<String> Function(String)>[
    _identityField,
  ];

  // `warm` builds synchronously; the normal miss path defers with
  // `scheduleMicrotask`, which does NOT run between two synchronous calls.
  // Querying twice in a row would therefore miss twice and be answered by
  // SearchEngine both times — these tests would silently measure the wrong
  // engine, and `infix does not match` would fail outright because
  // SearchEngine defaults to SearchMode.substring.
  List<String> search(String needle, List<String> haystack) {
    matcher.warm(haystack, fieldExtractors: extractors);
    return matcher.matchAnyField(
      needle,
      haystack,
      fieldExtractors: extractors,
    );
  }

  setUp(() => matcher = IndexedMatcher1(const SearchEngine()));

  group('empty query', () {
    test('returns everything', () {
      final haystack = ['Amelie', 'Dupont', 'Équipe'];
      expect(search('', haystack), equals(haystack));
      expect(search('   ', haystack), equals(haystack));
    });
  });

  group('gains over SearchEngine', () {
    test('multi-word tokens match in any order', () {
      expect(search('jean dup', ['Dupont, Jean']), isNotEmpty);
    });

    test('prefix matches', () {
      expect(search('amel', ['Amelie']), isNotEmpty);
    });

    test('all-caps folds', () {
      expect(search('INVITE', ['invite']), isNotEmpty);
    });
  });

  // The accepted regressions. Each of these PASSES on `main` and is given up
  // deliberately here; see the losses table in the spec. If one of these
  // starts finding its needle, stock lunr was quietly replaced.
  group('accepted regressions', () {
    test('infix does not match', () {
      expect(search('melie', ['Amelie']), isEmpty);
    });

    test('diacritics are not folded', () {
      expect(search('equipe', ['Équipe']), isEmpty);
      expect(search('teo', ['Tèo']), isEmpty);
    });

    test('an accent-initial word cannot find itself', () {
      // The index-time trimmer strips the leading `É` (Dart's `\w` is
      // ASCII-only), so `Équipe` enters the vocabulary as `quip`.
      expect(search('Équipe', ['Équipe']), isEmpty);
    });

    test('CJK produces no terms', () {
      expect(search('张', ['张伟']), isEmpty);
    });

    test('English stopwords are never indexed', () {
      expect(search('me', ['me']), isEmpty);
    });
  });
}
