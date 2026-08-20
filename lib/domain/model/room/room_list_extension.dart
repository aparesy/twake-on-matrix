import 'package:fluffychat/domain/model/room/room_extension.dart';
import 'package:fluffychat/domain/model/search/recent_chat_model.dart';
import 'package:fluffychat/di/global/get_it_initializer.dart';
import 'package:fluffychat/utils/search/simple_matcher_4/simple_matcher_4.dart';
import 'package:matrix/matrix.dart';

extension RoomListExtension on List<Room> {
  List<RecentChatSearchModel> searchRecentChat({
    required MatrixLocalizations matrixLocalizations,
    required String keyword,
    int? limit,
  }) {
    final models = where(
      (room) => room.isNotSpaceAndStoryRoom() && room.isShowInChatList(),
    ).map((room) => room.toRecentChatSearchModel(matrixLocalizations)).toList();

    // Ranked rather than filtered: `limit` used to keep an arbitrary first N,
    // and now keeps the best N. Equal-scoring chats hold their recency order.
    return getIt.get<SimpleMatcher4>().rank(
      keyword,
      models,
      fieldExtractors: [
        (RecentChatSearchModel m) => [m.displayName ?? ''],
        (RecentChatSearchModel m) => [m.directChatMatrixID ?? ''],
      ],
      limit: limit,
    );
  }
}
