/// The collections indexed by [SearchIndexService].
///
/// Field names must match the keys produced by the corresponding adapter in
/// `corpus_adapter.dart`, and mirror the `fieldExtractors` already used at each
/// `SearchEngine` call site so both engines see the same data.
enum IndexedCorpus {
  contacts,
  recentChats,
  slashCommands;

  /// Field name to build-time boost, passed to `Builder.field(name, {'boost': b})`.
  ///
  /// Only relative magnitude matters — lunr multiplies the field's term
  /// vectors by it — so the weights are carried over unchanged from the
  /// `text_indexing` experiment's zone weights to keep the two comparable.
  Map<String, double> get fields {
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
