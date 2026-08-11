// Pins what `text_indexing`'s English analyzer actually does, versus what
// SearchEngine does today, for the same corpus. These tests deliberately
// assert MISSES: the index loses diacritic, Vietnamese, CJK and substring
// matches that SearchEngine finds. That gap is the experiment's finding.
//
// Fixtures mirror test/utils/search/match_text_vietnamese_test.dart.
import 'package:fluffychat/utils/search/indexing/indexed_corpus.dart';
import 'package:fluffychat/utils/search/indexing/search_index_service.dart';
import 'package:fluffychat/utils/search/search_engine.dart';
import 'package:fluffychat/utils/search/search_options.dart';
import 'package:flutter_test/flutter_test.dart';

const _engine = SearchEngine();
const _insensitive = SearchOptions(diacriticSensitive: false);

const _names = <String, String>{
  'c1': 'Équipe Produit',
  'c2': 'Nguyễn Văn Tèo',
  'c3': 'Alexandre Paresy',
  'c4': '张伟',
};

Set<String> _engineHits(String needle) => _names.entries
    .where((e) => _engine.matchesText(needle, e.value, options: _insensitive))
    .map((e) => e.key)
    .toSet();

void main() {
  late SearchIndexService service;

  setUp(() async {
    service = SearchIndexService();
    await service.rebuild(IndexedCorpus.contacts, {
      for (final entry in _names.entries)
        entry.key: {
          'displayName': entry.value,
          'id': entry.key,
          'emails': '',
          'phoneNumbers': '',
        },
    });
  });

  group('accented Latin', () {
    test('SearchEngine folds diacritics, the index does not', () async {
      expect(_engineHits('equipe'), {'c1'});
      expect(await service.query(IndexedCorpus.contacts, 'equipe'), isEmpty);
    });
  });

  group('Vietnamese', () {
    test(
      'SearchEngine matches "teo" against "Tèo", the index does not',
      () async {
        expect(_engineHits('teo'), {'c2'});
        expect(await service.query(IndexedCorpus.contacts, 'teo'), isEmpty);
      },
    );
  });

  group('CJK', () {
    test('CJK produces no tokens, so it is never indexed', () async {
      expect(_engineHits('张'), {'c4'});
      expect(await service.query(IndexedCorpus.contacts, '张'), isEmpty);

      final tokens = await SearchIndexService.analyzer.tokenizer('张伟');
      expect(tokens, isEmpty);
    });
  });

  group('substring versus term matching', () {
    test(
      'SearchEngine matches prefixes, the index needs whole terms',
      () async {
        expect(_engineHits('alex'), {'c3'});
        expect(await service.query(IndexedCorpus.contacts, 'alex'), isEmpty);
      },
    );

    test('a full term does match, confirming the index works at all', () async {
      expect(await service.query(IndexedCorpus.contacts, 'Alexandre'), {'c3'});
    });
  });

  // Discovered during Task 4, not predicted by the spec. Both are real losses
  // for this app, not test artifacts.
  group('English stopwords swallow real slash commands', () {
    setUp(() async {
      await service.rebuild(IndexedCorpus.slashCommands, {
        for (final c in ['send', 'me', 'invite', 'kick']) c: {'name': c},
      });
    });

    test('"send" and "me" are stopwords, so they are never indexed', () async {
      // /send and /me are among the most-used Matrix slash commands. The
      // analyzer drops them at index time, so no query can ever find them.
      expect(await SearchIndexService.analyzer.tokenizer('send'), isEmpty);
      expect(await SearchIndexService.analyzer.tokenizer('me'), isEmpty);
      expect(await service.query(IndexedCorpus.slashCommands, 'send'), isEmpty);
      expect(await service.query(IndexedCorpus.slashCommands, 'me'), isEmpty);
    });

    test('non-stopword commands index normally', () async {
      expect(await service.query(IndexedCorpus.slashCommands, 'invite'), {
        'invite',
      });
      expect(await service.query(IndexedCorpus.slashCommands, 'kick'), {
        'kick',
      });
    });
  });

  group('all-caps input is not case-folded', () {
    setUp(() async {
      await service.rebuild(IndexedCorpus.slashCommands, {
        'invite': {'name': 'invite'},
      });
    });

    test('an all-caps query misses, while mixed case matches', () async {
      // The analyzer treats an all-caps token as an identifier/ticker and
      // passes it through unstemmed: 'INVITE' stays 'INVITE', while 'Invite'
      // becomes 'invit'. SearchEngine is fully case-insensitive today.
      expect(
        (await SearchIndexService.analyzer.tokenizer(
          'INVITE',
        )).map((t) => t.term),
        ['INVITE'],
      );
      expect(
        (await SearchIndexService.analyzer.tokenizer(
          'Invite',
        )).map((t) => t.term),
        ['invit'],
      );

      expect(
        await service.query(IndexedCorpus.slashCommands, 'INVITE'),
        isEmpty,
      );
      expect(await service.query(IndexedCorpus.slashCommands, 'Invite'), {
        'invite',
      });
    });
  });
}
