import 'dart:async';

import 'package:dartz/dartz.dart';
import 'package:flutter/foundation.dart';
import 'package:matrix/matrix.dart' hide Contact;

import 'package:fluffychat/app_state/failure.dart';
import 'package:fluffychat/app_state/success.dart';
import 'package:fluffychat/domain/app_state/contact/get_contacts_state.dart';
import 'package:fluffychat/domain/app_state/contact/get_phonebook_contact_state.dart';
import 'package:fluffychat/domain/contact_manager/contacts_manager.dart';
import 'package:fluffychat/domain/model/contact/contact.dart';
import 'package:fluffychat/domain/model/room/room_extension.dart';
import 'package:fluffychat/presentation/extensions/value_notifier_custom.dart';

import 'corpus_adapter.dart';
import 'indexed_corpus.dart';
import 'search_index_service.dart';

/// Wires app lifecycle events to [SearchIndexService] rebuilds.
///
/// All wiring lives here so `ContactsManager` and `Matrix` stay untouched apart
/// from a single [start] call per client and a single [stop] call on logout.
/// Debug-only: [start] returns immediately outside [kDebugMode].
///
/// This is a single GetIt singleton shared by every signed-in account, so
/// per-client state (the sync subscription and the recent-chats debounce
/// timer) is keyed by `client.clientName`/[stop]'s `clientName` argument —
/// never held in a single field — otherwise a second account's [start] would
/// silently overwrite the first account's subscription, leaking it forever.
///
/// KNOWN LIMITATION (intentionally not solved here): [IndexedCorpus.recentChats]
/// is one shared corpus, not one per account. With multiple accounts signed
/// in, it reflects whichever client synced most recently — a later sync from
/// account B overwrites the index built from account A's rooms. That is
/// acceptable for a shadow-only debug experiment that never drives the UI,
/// but it is a real, deliberate cross-account data race worth knowing about
/// rather than discovering by surprise. To make it *detectable* rather than
/// silent, every recent-chats rebuild records the building client's name on
/// [SearchIndexService], and [SearchDivergence.describe] includes it — so a
/// multi-account sample (where the logged `builtBy` client differs from the
/// account that ran the search) can be identified and discarded during
/// analysis rather than mistaken for a genuine analyzer miss.
class SearchIndexBootstrap {
  static const Duration recentChatsDebounce = Duration(seconds: 5);

  final SearchIndexService _service;

  final Map<String, StreamSubscription<SyncUpdate>> _syncSubscriptions = {};
  final Map<String, Timer> _recentChatsTimers = {};

  // The contacts notifiers are single global singletons (contacts are not
  // scoped per account in this app), so these listeners are attached at most
  // once total each, not once per client. See [_attachContactsListener] and
  // [_attachPhonebookListener].
  ValueNotifierCustom<Either<Failure, Success>>? _contactsNotifier;
  VoidCallback? _contactsListener;

  ValueNotifierCustom<Either<Failure, Success>>? _phonebookNotifier;
  VoidCallback? _phonebookListener;

  // `searchContacts` (contact_extension.dart) is invoked against BOTH the
  // server contacts (GetContactsSuccess) and the phonebook contacts
  // (GetPhonebookContactsSuccess) — see contacts_view_controller_mixin.dart.
  // The index corpus must therefore be the union of both populations, held
  // separately here so an update to one population never wipes the other.
  List<Contact> _serverContacts = const [];
  List<Contact> _phonebookContacts = const [];

  /// Test seam: invoked whenever a debounced recent-chats rebuild fires.
  @visibleForTesting
  VoidCallback? debugOnRecentChatsRebuild;

  SearchIndexBootstrap({required SearchIndexService service})
    : _service = service;

  void start(Client client, {ContactsManager? contactsManager}) {
    if (!kDebugMode) return;

    unawaited(indexSlashCommandNames(client.commands.keys.toList()));
    if (contactsManager != null) {
      _attachContactsListener(contactsManager.getContactsNotifier());
      _attachPhonebookListener(contactsManager.getPhonebookContactsNotifier());
    }
    _listenToSync(client);
  }

  /// Cancels [clientName]'s sync subscription and pending debounce timer.
  ///
  /// The shared contacts listener is left untouched — it is not per-client,
  /// see [_attachContactsListener]. Safe to call for a client that was never
  /// started.
  void stop(String clientName) {
    unawaited(_syncSubscriptions.remove(clientName)?.cancel());
    _recentChatsTimers.remove(clientName)?.cancel();
  }

  Future<void> indexSlashCommandNames(List<String> names) => _service.rebuild(
    IndexedCorpus.slashCommands,
    CorpusAdapter.slashCommands(names),
  );

  Future<void> indexContacts(List<Contact> contacts) => _service.rebuild(
    IndexedCorpus.contacts,
    CorpusAdapter.contacts(contacts),
  );

  /// Indexes the same rooms `searchRecentChat` (room_list_extension.dart)
  /// searches: spaces, story rooms and rooms hidden from the chat list are
  /// filtered out here too, so the index and `SearchEngine` see identical
  /// haystacks and neither produces a false divergence purely from a
  /// population mismatch.
  Future<void> indexRecentChats(
    List<Room> rooms,
    MatrixLocalizations matrixLocalizations, {
    String? builtByClient,
  }) => _service.rebuild(
    IndexedCorpus.recentChats,
    CorpusAdapter.recentChats(
      rooms
          .where(
            (room) => room.isNotSpaceAndStoryRoom() && room.isShowInChatList(),
          )
          .map((room) => room.toRecentChatSearchModel(matrixLocalizations))
          .toList(),
    ),
    builtByClient: builtByClient,
  );

  /// Coalesces rebuild requests for [clientName]: every inbound message
  /// fires a sync, and a rebuild costs ~95ms at this corpus size. Keyed per
  /// client so one account's sync activity cannot cancel another account's
  /// pending rebuild.
  void scheduleRecentChatsRebuild(
    String clientName,
    Future<void> Function() rebuild,
  ) {
    _recentChatsTimers[clientName]?.cancel();
    _recentChatsTimers[clientName] = Timer(recentChatsDebounce, () {
      debugOnRecentChatsRebuild?.call();
      unawaited(rebuild());
    });
  }

  /// Attaches the server-contacts-change listener exactly once, regardless
  /// of how many clients call [start]. `ContactsManager` is a global
  /// singleton and its notifier is the same object across every account, so
  /// attaching a second listener would double-fire (and double-rebuild)
  /// every contacts change without ever being cleaned up.
  void _attachContactsListener(
    ValueNotifierCustom<Either<Failure, Success>> notifier,
  ) {
    if (_contactsListener != null) return;
    _contactsNotifier = notifier;
    _contactsListener = () {
      notifier.value.fold((_) {}, (success) {
        if (success is GetContactsSuccess) {
          _serverContacts = success.contacts;
          unawaited(_rebuildContactsIndex());
        }
      });
    };
    notifier.addListener(_contactsListener!);
  }

  /// Attaches the phonebook-contacts-change listener exactly once, mirroring
  /// [_attachContactsListener]. `searchContacts` (contact_extension.dart) is
  /// also invoked against phonebook contacts from
  /// `contactsManager.getPhonebookContactsNotifier()`
  /// (contacts_view_controller_mixin.dart) — a separate population from the
  /// server contacts above — so without this the index corpus would only
  /// ever cover half of what the engine actually searches.
  void _attachPhonebookListener(
    ValueNotifierCustom<Either<Failure, Success>> notifier,
  ) {
    if (_phonebookListener != null) return;
    _phonebookNotifier = notifier;
    _phonebookListener = () {
      notifier.value.fold((_) {}, (success) {
        if (success is GetPhonebookContactsSuccess) {
          _phonebookContacts = success.contacts;
          unawaited(_rebuildContactsIndex());
        }
      });
    };
    notifier.addListener(_phonebookListener!);
  }

  /// Rebuilds [IndexedCorpus.contacts] from the union of the server and
  /// phonebook populations, keyed by `contact.id` (both sides use it, and
  /// `CorpusAdapter.contacts` already keys documents by it, so this is a
  /// plain concatenation — no separate dedup pass needed).
  Future<void> _rebuildContactsIndex() =>
      indexContacts([..._serverContacts, ..._phonebookContacts]);

  /// Test seam: exercises the same once-only guard as [start] without
  /// requiring a live `ContactsManager` — its constructor pulls several
  /// interactors from `getIt`, none of which matter to this guard, which
  /// only cares about the notifier `ContactsManager.getContactsNotifier()`
  /// would have returned.
  @visibleForTesting
  void debugAttachContactsListener(
    ValueNotifierCustom<Either<Failure, Success>> notifier,
  ) => _attachContactsListener(notifier);

  /// Test seam: same as [debugAttachContactsListener], for the phonebook
  /// notifier `ContactsManager.getPhonebookContactsNotifier()` would have
  /// returned.
  @visibleForTesting
  void debugAttachPhonebookListener(
    ValueNotifierCustom<Either<Failure, Success>> notifier,
  ) => _attachPhonebookListener(notifier);

  void _listenToSync(Client client) {
    final name = client.clientName;
    unawaited(_syncSubscriptions[name]?.cancel());
    _syncSubscriptions[name] = client.onSync.stream.listen((_) {
      scheduleRecentChatsRebuild(
        name,
        () => indexRecentChats(
          client.rooms,
          const MatrixDefaultLocalizations(),
          builtByClient: name,
        ),
      );
    });
  }

  /// Stops every client and detaches both shared contacts listeners.
  void dispose() {
    for (final name in {
      ..._syncSubscriptions.keys,
      ..._recentChatsTimers.keys,
    }) {
      stop(name);
    }
    final contactsListener = _contactsListener;
    if (contactsListener != null) {
      _contactsNotifier?.removeListener(contactsListener);
    }
    _contactsListener = null;
    _contactsNotifier = null;

    final phonebookListener = _phonebookListener;
    if (phonebookListener != null) {
      _phonebookNotifier?.removeListener(phonebookListener);
    }
    _phonebookListener = null;
    _phonebookNotifier = null;
  }
}
