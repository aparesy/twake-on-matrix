import 'dart:async';

import 'package:fluffychat/config/app_config.dart';
import 'package:fluffychat/pages/chat_search/chat_search_view.dart';
import 'package:fluffychat/pages/search/server_search_controller.dart';
import 'package:fluffychat/presentation/same_type_events_builder/same_type_events_controller.dart';
import 'package:fluffychat/utils/matrix_sdk_extensions/event_extension.dart';
import 'package:fluffychat/utils/responsive/responsive_utils.dart';
import 'package:fluffychat/utils/search/search_options.dart';
import 'package:fluffychat/utils/scroll_controller_extension.dart';
import 'package:fluffychat/widgets/matrix.dart';
import 'package:flutter/material.dart';
import 'package:matrix/matrix.dart';

class ChatSearch extends StatefulWidget {
  final VoidCallback? onBack;
  final String roomId;
  final bool isInStack;
  final StreamController<String>? jumpToEventStreamController;

  const ChatSearch({
    super.key,
    this.onBack,
    required this.roomId,
    required this.isInStack,
    this.jumpToEventStreamController,
  });

  @override
  State<ChatSearch> createState() => ChatSearchController();
}

class ChatSearchController extends State<ChatSearch> {
  static const _pageLimit = 20;
  Timeline? _timeline;

  Room? get room => Matrix.of(context).client.getRoomById(widget.roomId);

  Future<Timeline> getTimeline() async {
    _timeline ??= await room?.getTimeline();
    return _timeline!;
  }

  final textEditingController = TextEditingController();

  final inputFocus = FocusNode();

  SameTypeEventsBuilderController? sameTypeEventsBuilderController;

  late ServerSearchController serverSearchController;

  final scrollController = ScrollController();

  @override
  void initState() {
    serverSearchController = ServerSearchController(inRoomId: widget.roomId);
    _initSearchInsideChat();
    scrollController.addLoadMoreListener(loadMore);
    textEditingController.addListener(
      () =>
          serverSearchController.setDebouncerValue(textEditingController.text),
    );
    serverSearchController.initSearch(
      context: context,
      onSearchEncryptedMessage: sameTypeEventsBuilderController != null
          ? _listenSearchEncryptedMessage
          : null,
    );
    super.initState();
  }

  void loadMore() {
    if (sameTypeEventsBuilderController != null) {
      sameTypeEventsBuilderController!.loadMore();
    } else {
      serverSearchController.loadMore();
    }
  }

  /// The substring pass found nothing for the current keyword, so the search
  /// has been retried forgiving typos. Reset whenever the keyword changes, and
  /// held for the rest of that keyword's pagination so [loadMore] keeps using
  /// the predicate that produced the page before it.
  bool _fuzzyFallback = false;

  void _initSearchInsideChat() {
    if (room?.encrypted == true) {
      sameTypeEventsBuilderController = SameTypeEventsBuilderController(
        getTimeline: getTimeline,
        searchFunc: (event) =>
            event.isContains(
              serverSearchController.debouncerValue,
              mode: _fuzzyFallback ? SearchMode.fuzzy : SearchMode.substring,
            ) &&
            event.isSearchable,
        limit: _pageLimit,
      );
      sameTypeEventsBuilderController!.emptyNotifier.addListener(
        _retryEncryptedSearchFuzzily,
      );
    }
  }

  void _retryEncryptedSearchFuzzily() {
    final controller = sameTypeEventsBuilderController;
    if (controller == null ||
        _fuzzyFallback ||
        !controller.emptyNotifier.value) {
      return;
    }
    if (serverSearchController.debouncerValue.length <
        AppConfig.chatRoomSearchKeywordMin) {
      return;
    }
    _fuzzyFallback = true;
    controller.refresh(force: true);
  }

  void _listenSearchEncryptedMessage(String keyword) {
    _fuzzyFallback = false;
    if (keyword.length >= AppConfig.chatRoomSearchKeywordMin) {
      sameTypeEventsBuilderController?.refresh(force: true);
    } else {
      sameTypeEventsBuilderController?.clear();
    }
  }

  void onEventTap(BuildContext context, Event event) async {
    if (widget.isInStack) {
      if (ResponsiveUtils().isRightColumnStacked(context)) {
        widget.onBack?.call();
      } else {
        Navigator.of(context).popUntil(
          (route) => route.settings.name == '/rooms/room_${widget.roomId}',
        );
      }
    }

    widget.jumpToEventStreamController?.add(event.eventId);
  }

  Future onBack() async {
    inputFocus.unfocus();
    return widget.onBack?.call();
  }

  @override
  void dispose() {
    textEditingController.dispose();
    scrollController.dispose();
    sameTypeEventsBuilderController?.emptyNotifier.removeListener(
      _retryEncryptedSearchFuzzily,
    );
    sameTypeEventsBuilderController?.dispose();
    serverSearchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ChatSearchView(this);
  }
}
