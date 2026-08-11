import 'package:fluffychat/utils/search/indexing/indexed_corpus.dart';
import 'package:fluffychat/utils/search/indexing/search_index_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late SearchIndexService service;

  setUp(() => service = SearchIndexService());

  group('rebuild + query', () {
    test('returns doc ids whose analyzed terms match the needle', () async {
      await service.rebuild(IndexedCorpus.contacts, {
        'c1': {
          'displayName': 'Alexandre Paresy',
          'id': 'c1',
          'emails': '',
          'phoneNumbers': '',
        },
        'c2': {
          'displayName': 'Marie Dupont',
          'id': 'c2',
          'emails': '',
          'phoneNumbers': '',
        },
      });

      expect(await service.query(IndexedCorpus.contacts, 'Alexandre'), {'c1'});
      expect(await service.query(IndexedCorpus.contacts, 'Marie'), {'c2'});
    });

    // Mixed case only. All-caps input is NOT lowercased by this analyzer — it
    // treats an all-caps token as an identifier/ticker and passes it through
    // unstemmed, so 'INVITE' would NOT match indexed 'invite'. That divergence
    // is pinned as a characterization test in Task 5, not swept under here.
    test('is case-insensitive for mixed-case input', () async {
      await service.rebuild(IndexedCorpus.slashCommands, {
        'invite': {'name': 'invite'},
      });

      expect(await service.query(IndexedCorpus.slashCommands, 'Invite'), {
        'invite',
      });
    });

    // 'kick', not 'send': 'send' is an English stopword in this analyzer and is
    // dropped at index time, so it can never be found. Also pinned in Task 5.
    test(
      'rebuilding replaces the previous corpus rather than merging',
      () async {
        await service.rebuild(IndexedCorpus.slashCommands, {
          'invite': {'name': 'invite'},
        });
        await service.rebuild(IndexedCorpus.slashCommands, {
          'kick': {'name': 'kick'},
        });

        expect(
          await service.query(IndexedCorpus.slashCommands, 'invite'),
          isEmpty,
        );
        expect(await service.query(IndexedCorpus.slashCommands, 'kick'), {
          'kick',
        });
      },
    );

    test('keeps corpora isolated from one another', () async {
      await service.rebuild(IndexedCorpus.slashCommands, {
        'invite': {'name': 'invite'},
      });

      expect(await service.query(IndexedCorpus.recentChats, 'invite'), isEmpty);
    });
  });

  group('unbuilt and degenerate input', () {
    test('querying an unbuilt corpus returns empty, not an error', () async {
      expect(await service.query(IndexedCorpus.contacts, 'anything'), isEmpty);
      expect(service.isBuilt(IndexedCorpus.contacts), isFalse);
    });

    test('an empty needle returns empty', () async {
      await service.rebuild(IndexedCorpus.slashCommands, {
        'kick': {'name': 'kick'},
      });

      expect(await service.query(IndexedCorpus.slashCommands, ''), isEmpty);
      expect(await service.query(IndexedCorpus.slashCommands, '   '), isEmpty);
    });

    test('rebuilding with no documents leaves the corpus queryable', () async {
      await service.rebuild(IndexedCorpus.contacts, {});

      expect(service.isBuilt(IndexedCorpus.contacts), isTrue);
      expect(await service.query(IndexedCorpus.contacts, 'alex'), isEmpty);
    });
  });

  group('metadata', () {
    test('builtAt is null before build and set after', () async {
      expect(service.builtAt(IndexedCorpus.contacts), isNull);

      await service.rebuild(IndexedCorpus.contacts, {
        'c1': {
          'displayName': 'A',
          'id': 'c1',
          'emails': '',
          'phoneNumbers': '',
        },
      });

      expect(service.builtAt(IndexedCorpus.contacts), isNotNull);
    });

    test('vocabularyLength reflects indexed terms', () async {
      await service.rebuild(IndexedCorpus.slashCommands, {
        'kick': {'name': 'kick'},
        'invite': {'name': 'invite'},
      });

      expect(
        service.vocabularyLength(IndexedCorpus.slashCommands),
        greaterThan(0),
      );
      expect(service.vocabularyLength(IndexedCorpus.contacts), 0);
    });

    // Finding 4: recentChats is one shared corpus across every signed-in
    // account, so the divergence log needs to record which client last
    // built it in order to flag multi-account samples as unreliable.
    test(
      'builtByClient is null before build and defaults to null after',
      () async {
        expect(service.builtByClient(IndexedCorpus.recentChats), isNull);

        await service.rebuild(IndexedCorpus.recentChats, {
          'r1': {'displayName': 'Team', 'directChatMatrixID': ''},
        });

        expect(service.builtByClient(IndexedCorpus.recentChats), isNull);
      },
    );

    test('builtByClient records the client name passed to rebuild', () async {
      await service.rebuild(IndexedCorpus.recentChats, {
        'r1': {'displayName': 'Team', 'directChatMatrixID': ''},
      }, builtByClient: 'alice');

      expect(service.builtByClient(IndexedCorpus.recentChats), 'alice');

      await service.rebuild(IndexedCorpus.recentChats, {
        'r2': {'displayName': 'Other', 'directChatMatrixID': ''},
      }, builtByClient: 'bob');

      expect(service.builtByClient(IndexedCorpus.recentChats), 'bob');
    });
  });
}
