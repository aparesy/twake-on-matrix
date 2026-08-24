import 'package:fluffychat/di/global/get_it_initializer.dart';
import 'package:fluffychat/utils/search/search_engine.dart';
import 'package:fluffychat/utils/search/search_options.dart';
import 'package:fluffychat/presentation/model/search/presentation_search.dart';

/// Contact search is the one surface wired to [SearchMode.fuzzy], so a typo in
/// a name still finds the person. Fuzzy widens substring rather than replacing
/// it, so nothing that matched before stops matching.
const _searchOptions = SearchOptions(
  diacriticSensitive: false,
  mode: SearchMode.fuzzy,
);

Iterable<String> _nonEmpty(String? value) =>
    (value == null || value.isEmpty) ? const [] : [value];

final _mainFieldExtractors = <Iterable<String> Function(PresentationSearch)>[
  (s) => _nonEmpty(s.displayName),
  (s) => [s.id],
  (s) => _nonEmpty(s.directChatMatrixID),
  (s) => s.emails?.map((e) => e.email) ?? const [],
  (s) => s.phoneNumbers?.map((p) => p.phoneNumber) ?? const [],
];

extension PresentationSearchExtension on PresentationSearch {
  SearchEngine get _searchEngine => getIt.get<SearchEngine>();

  bool _matchesMainFields(String keyword) => _searchEngine.anyMatch(
    keyword,
    [this],
    fieldExtractors: _mainFieldExtractors,
    options: _searchOptions,
  );

  bool doesMatchKeyword(String keyword) {
    if (this is! ContactPresentationSearch) return false;
    if (keyword.isEmpty) return true;
    return _matchesMainFields(keyword);
  }
}
