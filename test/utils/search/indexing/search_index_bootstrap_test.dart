import 'package:dartz/dartz.dart';
import 'package:fake_async/fake_async.dart';
import 'package:fluffychat/app_state/failure.dart';
import 'package:fluffychat/app_state/success.dart';
import 'package:fluffychat/domain/app_state/contact/get_contacts_state.dart';
import 'package:fluffychat/domain/app_state/contact/get_phonebook_contact_state.dart';
import 'package:fluffychat/domain/model/contact/contact.dart';
import 'package:fluffychat/presentation/extensions/value_notifier_custom.dart';
import 'package:fluffychat/utils/search/indexing/indexed_corpus.dart';
import 'package:fluffychat/utils/search/indexing/search_index_bootstrap.dart';
import 'package:fluffychat/utils/search/indexing/search_index_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' hide Contact;

import '../../../fake_client.dart';

void main() {
  late SearchIndexService service;
  late SearchIndexBootstrap bootstrap;

  setUp(() {
    service = SearchIndexService();
    bootstrap = SearchIndexBootstrap(service: service);
  });

  tearDown(() => bootstrap.dispose());

  group('indexContacts', () {
    test('builds the contacts corpus from domain contacts', () async {
      await bootstrap.indexContacts([
        const Contact(id: 'c1', displayName: 'Alexandre Paresy'),
      ]);

      expect(service.isBuilt(IndexedCorpus.contacts), isTrue);
      expect(await service.query(IndexedCorpus.contacts, 'Alexandre'), {'c1'});
    });
  });

  group('indexSlashCommandNames', () {
    test('builds the slash command corpus', () async {
      await bootstrap.indexSlashCommandNames(['invite', 'send']);

      expect(await service.query(IndexedCorpus.slashCommands, 'invite'), {
        'invite',
      });
    });
  });

  group('recent chat debounce', () {
    test('coalesces bursts into a single rebuild', () {
      fakeAsync((async) {
        var rebuilds = 0;
        bootstrap.debugOnRecentChatsRebuild = () => rebuilds++;

        for (var i = 0; i < 10; i++) {
          bootstrap.scheduleRecentChatsRebuild('client-a', () async {});
          async.elapse(const Duration(milliseconds: 100));
        }
        async.elapse(const Duration(seconds: 6));

        expect(rebuilds, 1);
      });
    });

    test('a later burst triggers a second rebuild', () {
      fakeAsync((async) {
        var rebuilds = 0;
        bootstrap.debugOnRecentChatsRebuild = () => rebuilds++;

        bootstrap.scheduleRecentChatsRebuild('client-a', () async {});
        async.elapse(const Duration(seconds: 6));
        bootstrap.scheduleRecentChatsRebuild('client-a', () async {});
        async.elapse(const Duration(seconds: 6));

        expect(rebuilds, 2);
      });
    });
  });

  // Regression coverage for Task 7 fix round 1: the bootstrap is one GetIt
  // singleton shared by every signed-in account, so its per-client state
  // must be keyed by client name rather than held in single-valued fields —
  // otherwise a second account's `start()` silently clobbers the first
  // account's subscription/timer, leaking it forever (Finding 2), and
  // nothing ever gave callers a way to tear a single client down cleanly
  // on logout (Finding 1).
  group('multi-client isolation', () {
    test(
      'stopping one client does not cancel another client\'s pending rebuild',
      () {
        fakeAsync((async) {
          var rebuildsA = 0;
          var rebuildsB = 0;
          bootstrap.scheduleRecentChatsRebuild(
            'client-a',
            () async => rebuildsA++,
          );
          bootstrap.scheduleRecentChatsRebuild(
            'client-b',
            () async => rebuildsB++,
          );

          bootstrap.stop('client-a');
          async.elapse(const Duration(seconds: 6));

          expect(rebuildsA, 0, reason: 'client-a was stopped');
          expect(rebuildsB, 1, reason: 'client-b was never stopped');
        });
      },
    );

    test('stop is a no-op for a client that was never started', () {
      expect(() => bootstrap.stop('never-started'), returnsNormally);
    });

    test('start()-ing two clients keeps their sync subscriptions independent; '
        'stop() cancels only the named one', () {
      fakeAsync((async) {
        final clientA = Client('client-a', database: MockDatabase());
        final clientB = Client('client-b', database: MockDatabase());
        addTearDown(() {
          clientA.dispose(closeDatabase: false);
          clientB.dispose(closeDatabase: false);
        });

        var rebuilds = 0;
        bootstrap.debugOnRecentChatsRebuild = () => rebuilds++;

        bootstrap.start(clientA);
        bootstrap.start(clientB);

        bootstrap.stop('client-a');

        // A sync on the stopped client must not schedule a rebuild: its
        // subscription should have been cancelled by stop().
        clientA.onSync.add(SyncUpdate(nextBatch: 'a1'));
        async.elapse(SearchIndexBootstrap.recentChatsDebounce);
        expect(rebuilds, 0);

        // client-b was never stopped and must still be live.
        clientB.onSync.add(SyncUpdate(nextBatch: 'b1'));
        async.elapse(SearchIndexBootstrap.recentChatsDebounce);
        expect(rebuilds, 1);
      });
    });
  });

  group('shared contacts listener', () {
    // ContactsManager is a global singleton — not one per account — so its
    // getContactsNotifier() always returns the very same notifier object
    // regardless of which client's start() reads it. debugAttachContactsListener
    // exercises the identical guarded code path start() uses, without
    // needing a full ContactsManager (whose constructor pulls five
    // interactors from getIt, none of which matter to this guard).
    test('a second attach call is a no-op: a change on the second notifier '
        'never reindexes', () async {
      final notifierA = ValueNotifierCustom<Either<Failure, Success>>(
        const Right(ContactsLoading()),
      );
      final notifierB = ValueNotifierCustom<Either<Failure, Success>>(
        const Right(ContactsLoading()),
      );
      addTearDown(() {
        notifierA.dispose();
        notifierB.dispose();
      });

      bootstrap.debugAttachContactsListener(notifierA);
      // Simulates a second account's start() reading the same singleton
      // notifier a second time. A distinct notifier instance is used here
      // so a wrongly-attached second listener is observable through the
      // public API (does a change on it reindex?) rather than through
      // ChangeNotifier's `@protected hasListeners`; in production both
      // calls would receive the very same object since ContactsManager
      // is a singleton.
      bootstrap.debugAttachContactsListener(notifierB);

      notifierB.value = const Right(
        GetContactsSuccess(contacts: [Contact(id: 'from-b')]),
      );
      await Future<void>.delayed(Duration.zero);

      expect(
        service.isBuilt(IndexedCorpus.contacts),
        isFalse,
        reason:
            'the guard must reject the second attach entirely, so a '
            'change on notifierB must never reach indexContacts',
      );
    });

    test(
      'the one attached listener still reindexes on a contacts change',
      () async {
        final notifier = ValueNotifierCustom<Either<Failure, Success>>(
          const Right(ContactsLoading()),
        );
        addTearDown(notifier.dispose);

        bootstrap.debugAttachContactsListener(notifier);
        bootstrap.debugAttachContactsListener(notifier);

        notifier.value = const Right(
          GetContactsSuccess(
            contacts: [Contact(id: 'c1', displayName: 'Alexandre')],
          ),
        );
        // indexContacts() is fire-and-forget (unawaited) inside the listener;
        // give the microtask queue a chance to run it.
        await Future<void>.delayed(Duration.zero);

        expect(service.isBuilt(IndexedCorpus.contacts), isTrue);
        expect(await service.query(IndexedCorpus.contacts, 'Alexandre'), {
          'c1',
        });
      },
    );
  });

  // Regression coverage for the final-review Finding 2: `searchContacts`
  // (contact_extension.dart) is called against BOTH the server contacts
  // (contactsManager.getContactsNotifier()) and the phonebook contacts
  // (contactsManager.getPhonebookContactsNotifier()) from three call sites in
  // contacts_view_controller_mixin.dart. Indexing only the server population
  // made every phonebook-only contact a guaranteed false `missedByIndex` —
  // the exact metric this experiment exists to produce. The corpus must
  // therefore be the union of both populations.
  group('union contacts indexing', () {
    test(
      'indexes the union of server and phonebook contacts, keyed by id',
      () async {
        final serverNotifier = ValueNotifierCustom<Either<Failure, Success>>(
          const Right(ContactsLoading()),
        );
        final phonebookNotifier = ValueNotifierCustom<Either<Failure, Success>>(
          const Right(GetPhonebookContactsInitial()),
        );
        addTearDown(() {
          serverNotifier.dispose();
          phonebookNotifier.dispose();
        });

        bootstrap.debugAttachContactsListener(serverNotifier);
        bootstrap.debugAttachPhonebookListener(phonebookNotifier);

        serverNotifier.value = const Right(
          GetContactsSuccess(
            contacts: [Contact(id: 'server-1', displayName: 'Alexandre')],
          ),
        );
        await Future<void>.delayed(Duration.zero);
        phonebookNotifier.value = const Right(
          GetPhonebookContactsSuccess(
            progress: 100,
            contacts: [Contact(id: 'phone-1', displayName: 'Marie')],
          ),
        );
        await Future<void>.delayed(Duration.zero);

        expect(await service.query(IndexedCorpus.contacts, 'Alexandre'), {
          'server-1',
        });
        expect(await service.query(IndexedCorpus.contacts, 'Marie'), {
          'phone-1',
        });
      },
    );

    test('updating one population preserves the other', () async {
      final serverNotifier = ValueNotifierCustom<Either<Failure, Success>>(
        const Right(ContactsLoading()),
      );
      final phonebookNotifier = ValueNotifierCustom<Either<Failure, Success>>(
        const Right(GetPhonebookContactsInitial()),
      );
      addTearDown(() {
        serverNotifier.dispose();
        phonebookNotifier.dispose();
      });

      bootstrap.debugAttachContactsListener(serverNotifier);
      bootstrap.debugAttachPhonebookListener(phonebookNotifier);

      serverNotifier.value = const Right(
        GetContactsSuccess(
          contacts: [Contact(id: 'server-1', displayName: 'Alexandre')],
        ),
      );
      await Future<void>.delayed(Duration.zero);
      phonebookNotifier.value = const Right(
        GetPhonebookContactsSuccess(
          progress: 100,
          contacts: [Contact(id: 'phone-1', displayName: 'Marie')],
        ),
      );
      await Future<void>.delayed(Duration.zero);

      // A second phonebook update must not wipe the server population.
      phonebookNotifier.value = const Right(
        GetPhonebookContactsSuccess(
          progress: 100,
          contacts: [Contact(id: 'phone-2', displayName: 'Bob')],
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(
        await service.query(IndexedCorpus.contacts, 'Alexandre'),
        {'server-1'},
        reason: 'a phonebook update must not wipe server contacts',
      );
      expect(await service.query(IndexedCorpus.contacts, 'Bob'), {'phone-2'});
      expect(
        await service.query(IndexedCorpus.contacts, 'Marie'),
        isEmpty,
        reason: 'the stale phonebook entry must be gone, not merged',
      );
    });

    test('a second phonebook attach call is a no-op: a change on the second '
        'notifier never reindexes', () async {
      final notifierA = ValueNotifierCustom<Either<Failure, Success>>(
        const Right(GetPhonebookContactsInitial()),
      );
      final notifierB = ValueNotifierCustom<Either<Failure, Success>>(
        const Right(GetPhonebookContactsInitial()),
      );
      addTearDown(() {
        notifierA.dispose();
        notifierB.dispose();
      });

      bootstrap.debugAttachPhonebookListener(notifierA);
      bootstrap.debugAttachPhonebookListener(notifierB);

      notifierB.value = const Right(
        GetPhonebookContactsSuccess(
          progress: 100,
          contacts: [Contact(id: 'from-b')],
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(
        service.isBuilt(IndexedCorpus.contacts),
        isFalse,
        reason:
            'the guard must reject the second attach entirely, so a '
            'change on notifierB must never reach the index',
      );
    });

    test(
      'the one attached phonebook listener still reindexes on a change',
      () async {
        final notifier = ValueNotifierCustom<Either<Failure, Success>>(
          const Right(GetPhonebookContactsInitial()),
        );
        addTearDown(notifier.dispose);

        bootstrap.debugAttachPhonebookListener(notifier);
        bootstrap.debugAttachPhonebookListener(notifier);

        notifier.value = const Right(
          GetPhonebookContactsSuccess(
            progress: 100,
            contacts: [Contact(id: 'p1', displayName: 'Theo')],
          ),
        );
        await Future<void>.delayed(Duration.zero);

        expect(service.isBuilt(IndexedCorpus.contacts), isTrue);
        expect(await service.query(IndexedCorpus.contacts, 'Theo'), {'p1'});
      },
    );
  });

  // Regression coverage for the final-review Finding 3: `indexRecentChats`
  // indexed `client.rooms` wholesale, while `searchRecentChat`
  // (room_list_extension.dart) only ever searches rooms that pass
  // `isNotSpaceAndStoryRoom()` and `isShowInChatList()`. The mismatch made
  // every space/story/hidden room a guaranteed false `inventedByIndex` if it
  // happened to match a query.
  group('indexRecentChats filtering', () {
    test('a space room is filtered out, matching searchRecentChat', () async {
      final client = Client('client-space', database: MockDatabase());
      addTearDown(() => client.dispose(closeDatabase: false));

      final spaceRoom = Room(id: '!space:example.com', client: client);
      spaceRoom.setState(
        StrippedStateEvent(
          type: EventTypes.RoomCreate,
          content: const {'type': RoomCreationTypes.mSpace},
          senderId: '@alice:example.com',
          stateKey: '',
        ),
      );
      // Same "team" term as the group room below, so a wrongly-included
      // space would be indistinguishable from a genuine positive match.
      spaceRoom.setState(
        StrippedStateEvent(
          type: EventTypes.RoomName,
          content: const {'name': 'Team Space'},
          senderId: '@alice:example.com',
          stateKey: '',
        ),
      );

      final groupRoom = Room(id: '!group:example.com', client: client);
      // A non-direct room with no `m.direct` account data entry is a group
      // chat, so isShowInChatList() -> _isGroupChat() -> true.
      groupRoom.setState(
        StrippedStateEvent(
          type: EventTypes.RoomName,
          content: const {'name': 'Team Room'},
          senderId: '@alice:example.com',
          stateKey: '',
        ),
      );

      await bootstrap.indexRecentChats([
        spaceRoom,
        groupRoom,
      ], const MatrixDefaultLocalizations());

      expect(service.isBuilt(IndexedCorpus.recentChats), isTrue);
      final docs = await service.query(IndexedCorpus.recentChats, 'team');
      expect(
        docs,
        {'!group:example.com'},
        reason:
            'both rooms share the "team" term, so this proves the space '
            'was excluded rather than just never matching',
      );
    });
  });
}
