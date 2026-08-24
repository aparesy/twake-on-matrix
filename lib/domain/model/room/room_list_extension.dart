import 'package:fluffychat/domain/model/room/room_extension.dart';
import 'package:fluffychat/domain/model/search/recent_chat_model.dart';
import 'package:fluffychat/di/global/get_it_initializer.dart';
import 'package:fluffychat/utils/search/indexed_matcher_2/indexed_matcher_2.dart';
import 'package:fluffychat/utils/search/search_options.dart';
import 'package:matrix/matrix.dart';

const _searchOptions = SearchOptions(diacriticSensitive: false);

extension RoomListExtension on List<Room> {
  List<RecentChatSearchModel> searchRecentChat({
    required MatrixLocalizations matrixLocalizations,
    required String keyword,
    int? limit,
  }) {
    final models = where(
      (room) => room.isNotSpaceAndStoryRoom() && room.isShowInChatList(),
    ).map((room) => room.toRecentChatSearchModel(matrixLocalizations)).toList();

    final matched = getIt.get<IndexedMatcher2>().match(
      keyword,
      models,
      fieldExtractors: [
        (RecentChatSearchModel m) => [m.displayName ?? ''],
        (RecentChatSearchModel m) => [m.directChatMatrixID ?? ''],
      ],
      options: _searchOptions,
    );

    // Results arrive scored, so `limit` now keeps the best N rather than an
    // arbitrary first N.
    return matched.take(limit ?? matched.length).toList();
  }
}
