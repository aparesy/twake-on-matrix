/// The collections indexed by [SearchIndexService].
///
/// Zone names must match the keys produced by the corresponding adapter in
/// `corpus_adapter.dart`, and mirror the `fieldExtractors` already used at each
/// `SearchEngine` call site so both engines see the same data.
enum IndexedCorpus {
  contacts,
  recentChats,
  slashCommands;

  /// Zone name to relative weight, passed to `InMemoryIndex(zones: ...)`.
  Map<String, double> get zones {
    switch (this) {
      case IndexedCorpus.contacts:
        return const {
          'displayName': 1.0,
          'id': 0.5,
          'emails': 0.5,
          'phoneNumbers': 0.5,
        };
      case IndexedCorpus.recentChats:
        return const {'displayName': 1.0, 'directChatMatrixID': 0.5};
      case IndexedCorpus.slashCommands:
        return const {'name': 1.0};
    }
  }
}
