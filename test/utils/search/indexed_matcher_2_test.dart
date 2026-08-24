import 'package:fluffychat/utils/search/indexed_matcher_2/index_cache.dart';
import 'package:fluffychat/utils/search/indexed_matcher_2/indexed_matcher_2.dart';
import 'package:fluffychat/utils/search/search_engine.dart';
import 'package:flutter_test/flutter_test.dart';

Iterable<String> _identityField(String s) => [s];

Iterable<String> _intField(int n) => ['$n'];

void main() {
  late IndexedMatcher2 matcher;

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

  setUp(() => matcher = IndexedMatcher2(const SearchEngine()));

  // Whether an index is still cached is observable without reaching inside it:
  // `melie` vs `Amelie` is an infix, which lunr misses and SearchEngine hits.
  // So an empty result proves lunr answered, and a non-empty one proves the
  // entry was gone and the fallback took the query.
  group('retention', () {
    test('an index survives other populations being searched', () {
      final haystack = ['Amelie'];
      matcher.warm(haystack, fieldExtractors: extractors);
      expect(
        matcher.matchAnyField('melie', haystack, fieldExtractors: extractors),
        isEmpty,
      );

      matcher.warm(['Dupont'], fieldExtractors: extractors);
      matcher.matchAnyField('dup', ['Dupont'], fieldExtractors: extractors);

      expect(
        matcher.matchAnyField('melie', haystack, fieldExtractors: extractors),
        isEmpty,
      );
    });

    test('clearAll drops a retained index', () {
      final haystack = ['Amelie'];
      matcher.warm(haystack, fieldExtractors: extractors);
      expect(
        matcher.matchAnyField('melie', haystack, fieldExtractors: extractors),
        isEmpty,
      );

      matcher.clearAll();

      expect(
        matcher.matchAnyField('melie', haystack, fieldExtractors: extractors),
        isNotEmpty,
      );
    });
  });

  // Retention lasts for the process, so the LRU is the only thing bounding it.
  // Each `warm` below is a distinct population of a *different* type, and the
  // session cache is one map shared across types — so `capacity` of them
  // displace the entry made first.
  group('retention is bounded', () {
    const intExtractors = <Iterable<String> Function(int)>[_intField];

    void applyEvictionPressure() {
      for (var i = 0; i < IndexCache.capacity; i++) {
        matcher.warm([i], fieldExtractors: intExtractors);
      }
    }

    test('a session index is evicted once capacity is exceeded', () {
      final haystack = ['Amelie'];
      matcher.warm(haystack, fieldExtractors: extractors);

      applyEvictionPressure();

      expect(
        matcher.matchAnyField('melie', haystack, fieldExtractors: extractors),
        isNotEmpty,
      );
    });

    test('a static index survives the same pressure', () {
      matcher.markStatic(String);
      final haystack = ['Amelie'];
      matcher.warm(haystack, fieldExtractors: extractors);

      applyEvictionPressure();

      expect(
        matcher.matchAnyField('melie', haystack, fieldExtractors: extractors),
        isEmpty,
      );
    });
  });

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
