import 'package:fluffychat/domain/model/contact/contact.dart';
import 'package:fluffychat/domain/model/search/recent_chat_model.dart';

/// Document id to field map, as consumed by [SearchIndexService.rebuild].
///
/// The document id becomes lunr's `ref`; [SearchIndexService] injects it under
/// its own reserved key at build time, so adapters never carry it as a field.
typedef IndexDocuments = Map<String, Map<String, dynamic>>;

/// Maps domain objects to indexable documents.
///
/// Pure functions with no I/O and no `getIt` access, so they are directly
/// unit-testable. Document ids are stable and map back to the domain object, so
/// index hits can be compared against `SearchEngine` results.
///
/// Field keys must match [IndexedCorpus.fields]. Multi-value fields are joined
/// with a space because lunr indexes one string per field per document.
abstract final class CorpusAdapter {
  const CorpusAdapter._();

  static IndexDocuments contacts(Iterable<Contact> contacts) {
    final docs = <String, Map<String, dynamic>>{};
    for (final contact in contacts) {
      if (contact.id.isEmpty) continue;
      docs[contact.id] = {
        'displayName': contact.displayName ?? '',
        'id': contact.id,
        'emails': contact.emails?.map((e) => e.address).join(' ') ?? '',
        'phoneNumbers':
            contact.phoneNumbers?.map((p) => p.number).join(' ') ?? '',
      };
    }
    return docs;
  }

  static IndexDocuments recentChats(Iterable<RecentChatSearchModel> chats) {
    final docs = <String, Map<String, dynamic>>{};
    for (final chat in chats) {
      final roomId = chat.roomId;
      if (roomId == null || roomId.isEmpty) continue;
      docs[roomId] = {
        'displayName': chat.displayName ?? '',
        'directChatMatrixID': chat.directChatMatrixID ?? '',
      };
    }
    return docs;
  }

  static IndexDocuments slashCommands(Iterable<String> commandNames) {
    final docs = <String, Map<String, dynamic>>{};
    for (final name in commandNames) {
      if (name.isEmpty) continue;
      docs[name] = {'name': name};
    }
    return docs;
  }
}
