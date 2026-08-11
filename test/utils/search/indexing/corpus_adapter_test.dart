import 'package:fluffychat/domain/model/contact/contact.dart';
import 'package:fluffychat/domain/model/search/recent_chat_model.dart';
import 'package:fluffychat/utils/search/indexing/corpus_adapter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('CorpusAdapter.contacts', () {
    test('keys documents by contact id and flattens multi-value fields', () {
      final docs = CorpusAdapter.contacts([
        Contact(
          id: '@alex:twake.app',
          displayName: 'Alexandre Paresy',
          emails: {Email(address: 'alex@twake.app')},
          phoneNumbers: {PhoneNumber(number: '+33600000000')},
        ),
      ]);

      expect(docs.keys, ['@alex:twake.app']);
      final doc = docs['@alex:twake.app']!;
      expect(doc['displayName'], 'Alexandre Paresy');
      expect(doc['id'], '@alex:twake.app');
      expect(doc['emails'], 'alex@twake.app');
      expect(doc['phoneNumbers'], '+33600000000');
    });

    test('joins multiple emails and phone numbers into one zone string', () {
      final docs = CorpusAdapter.contacts([
        Contact(
          id: 'c1',
          displayName: 'Multi',
          emails: {
            Email(address: 'a@twake.app'),
            Email(address: 'b@twake.app'),
          },
        ),
      ]);

      expect(docs['c1']!['emails'], contains('a@twake.app'));
      expect(docs['c1']!['emails'], contains('b@twake.app'));
    });

    test('substitutes empty strings for null fields', () {
      final docs = CorpusAdapter.contacts([const Contact(id: 'c1')]);

      expect(docs['c1'], {
        'displayName': '',
        'id': 'c1',
        'emails': '',
        'phoneNumbers': '',
      });
    });

    test('skips contacts with a blank id, which cannot be resolved back', () {
      final docs = CorpusAdapter.contacts([
        const Contact(id: '', displayName: 'Nameless'),
        const Contact(id: 'c1', displayName: 'Real'),
      ]);

      expect(docs.keys, ['c1']);
    });
  });

  group('CorpusAdapter.recentChats', () {
    test('keys documents by room id', () {
      final docs = CorpusAdapter.recentChats([
        const RecentChatSearchModel(
          '!room:twake.app',
          displayName: 'Équipe Produit',
          directChatMatrixID: '@bob:twake.app',
        ),
      ]);

      expect(docs.keys, ['!room:twake.app']);
      expect(docs['!room:twake.app']!['displayName'], 'Équipe Produit');
      expect(docs['!room:twake.app']!['directChatMatrixID'], '@bob:twake.app');
    });

    test('skips chats with a null room id', () {
      final docs = CorpusAdapter.recentChats([
        const RecentChatSearchModel(null, displayName: 'Orphan'),
      ]);

      expect(docs, isEmpty);
    });
  });

  group('CorpusAdapter.slashCommands', () {
    test('keys documents by command name', () {
      final docs = CorpusAdapter.slashCommands(['send', 'invite']);

      expect(docs, {
        'send': {'name': 'send'},
        'invite': {'name': 'invite'},
      });
    });
  });
}
