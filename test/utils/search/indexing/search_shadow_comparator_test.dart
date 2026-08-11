import 'dart:async';

import 'package:fluffychat/utils/search/indexing/indexed_corpus.dart';
import 'package:fluffychat/utils/search/indexing/search_index_service.dart';
import 'package:fluffychat/utils/search/indexing/search_shadow_comparator.dart';
import 'package:flutter_test/flutter_test.dart';

/// A service whose `query` always throws, used to force `compare()`'s
/// deferred body down its error path so the `.catchError` wiring is
/// actually exercised rather than merely present.
class _ThrowingSearchIndexService extends SearchIndexService {
  @override
  Future<Set<String>> query(IndexedCorpus corpus, String needle) async {
    throw StateError('index exploded');
  }
}

void main() {
  late SearchIndexService service;
  late SearchShadowComparator comparator;

  setUp(() async {
    service = SearchIndexService();
    comparator = SearchShadowComparator(service: service);
    await service.rebuild(IndexedCorpus.contacts, {
      'c1': {
        'displayName': 'Alexandre Paresy',
        'id': 'c1',
        'emails': '',
        'phoneNumbers': '',
      },
      'c2': {
        'displayName': 'Équipe Produit',
        'id': 'c2',
        'emails': '',
        'phoneNumbers': '',
      },
    });
  });

  group('SearchDivergence', () {
    test('identical result sets are not divergent', () async {
      final result = await comparator.compareForTest(
        IndexedCorpus.contacts,
        'Alexandre',
        {'c1'},
      );

      expect(result.isDivergent, isFalse);
      expect(result.missedByIndex, isEmpty);
      expect(result.inventedByIndex, isEmpty);
    });

    test('records what the index missed', () async {
      final result = await comparator.compareForTest(
        IndexedCorpus.contacts,
        'equipe',
        {'c2'},
      );

      expect(result.isDivergent, isTrue);
      expect(result.missedByIndex, {'c2'});
      expect(result.inventedByIndex, isEmpty);
    });

    test('records what the index invented', () async {
      final result = await comparator.compareForTest(
        IndexedCorpus.contacts,
        'Alexandre',
        <String>{},
      );

      expect(result.isDivergent, isTrue);
      expect(result.missedByIndex, isEmpty);
      expect(result.inventedByIndex, {'c1'});
    });

    test('describe names the corpus, needle and both counts', () async {
      final result = await comparator.compareForTest(
        IndexedCorpus.contacts,
        'equipe',
        {'c2'},
      );
      final description = result.describe();

      expect(description, contains('contacts'));
      expect(description, contains('equipe'));
      expect(description, contains('engine=1'));
      expect(description, contains('index=0'));
      expect(description, contains('c2'));
    });

    // Regression coverage for the final-review Finding 4: with one shared
    // recentChats corpus across all signed-in accounts, `describe()` must
    // carry which client built the corpus that was queried — otherwise a
    // multi-account sample (engine ran against account A, index still holds
    // account B's rooms) is indistinguishable from a genuine analyzer miss.
    test('describe includes the building client name', () async {
      await service.rebuild(IndexedCorpus.recentChats, {
        'r1': {'displayName': 'Team Room', 'directChatMatrixID': ''},
      }, builtByClient: 'alice');

      final result = await comparator.compareForTest(
        IndexedCorpus.recentChats,
        'team',
        {'r1'},
      );

      expect(result.builtByClient, 'alice');
      expect(result.describe(), contains('builtBy=alice'));
    });

    test('describe falls back to "unknown" when the corpus is not '
        'client-scoped', () async {
      final result = await comparator.compareForTest(
        IndexedCorpus.contacts,
        'Alexandre',
        {'c1'},
      );

      expect(result.builtByClient, isNull);
      expect(result.describe(), contains('builtBy=unknown'));
    });
  });

  group('compare (fire-and-forget)', () {
    test('returns synchronously without throwing', () {
      expect(
        () => comparator.compare(IndexedCorpus.contacts, 'equipe', {'c2'}),
        returnsNormally,
      );
    });

    test('does not throw for an unbuilt corpus', () {
      expect(
        () => comparator.compare(IndexedCorpus.recentChats, 'anything', {'x'}),
        returnsNormally,
      );
    });

    test('never lets an error from the deferred lookup escape', () async {
      final throwingComparator = SearchShadowComparator(
        service: _ThrowingSearchIndexService(),
      );
      var uncaughtErrorCount = 0;

      await runZonedGuarded(
        () async {
          throwingComparator.compare(IndexedCorpus.contacts, 'equipe', {'c2'});
          // Flush the event queue so the deferred microtask — where the
          // throwing `query()` call actually runs — gets a chance to run.
          await pumpEventQueue();
        },
        (error, stackTrace) {
          uncaughtErrorCount++;
        },
      );

      expect(uncaughtErrorCount, 0);
    });
  });
}
