import 'package:fluffychat/utils/search/indexing/indexed_corpus.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('IndexedCorpus zones', () {
    test('contacts weights displayName highest', () {
      final zones = IndexedCorpus.contacts.zones;
      expect(zones['displayName'], 1.0);
      expect(zones['id'], 0.5);
      expect(zones['emails'], 0.5);
      expect(zones['phoneNumbers'], 0.5);
    });

    test('recentChats indexes name and direct chat id', () {
      final zones = IndexedCorpus.recentChats.zones;
      expect(zones['displayName'], 1.0);
      expect(zones['directChatMatrixID'], 0.5);
    });

    test('slashCommands indexes name only', () {
      expect(IndexedCorpus.slashCommands.zones, {'name': 1.0});
    });

    test('every corpus defines at least one zone', () {
      for (final corpus in IndexedCorpus.values) {
        expect(corpus.zones, isNotEmpty, reason: '$corpus has no zones');
      }
    });
  });
}
