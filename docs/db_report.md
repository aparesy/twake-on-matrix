# Client-side storage in `linagora/twake-on-matrix`

**Audit basis:** commit `3975cfe` (2026-09-07), `matrix: 7.2.2`, `hive: 2.2.3`,
`sqflite_common_ffi: 2.3.6`, `dio_cache_interceptor: 3.5.0`.
All claims below were checked against the code, not inferred from naming — which matters
here, because a lot of the naming no longer matches reality (see §5).

---

## 1. TL;DR

There are **four persistent stores plus two HTTP caches**:

| # | Store | Backing tech | Scope | Owner |
|---|-------|-------------|-------|-------|
| 1 | `MatrixSdkDatabase` | SQLite (mobile) / IndexedDB (web) | per client (account) | matrix SDK |
| 2 | `HiveCollectionToMDatabase` | Hive box collection (IndexedDB on web), AES-encrypted | global, keyed by userId | Twake |
| 3 | `SharedPreferences` (wrapped as `Store`) | platform prefs / localStorage | global | Twake |
| 4 | `FlutterSecureStorage` | Keychain / Keystore / libsecret | global | Twake |
| 5 | Dio `HiveCacheStore` | Hive box `twake_dio_cache_hive_store` | global | Twake |
| 6 | Dio `MemCacheStore` + `flutter_cache_manager` | RAM / disk | process | Twake |

---

## 2. Store-by-store inventory

### 2.1 `MatrixSdkDatabase` — the Matrix protocol store

Created per client in `lib/utils/client_manager.dart:144`:

```dart
database: await MatrixSdkDatabase.init(
  clientName,
  database: await openSqfliteDb(name: clientName),
),
legacyDatabaseBuilder: FlutterHiveCollectionsDatabase.databaseBuilder,
```

`openSqfliteDb` (`lib/utils/open_sqflite_db.dart`) opens
`<appDocuments>/databases/<clientName>.db` through `databaseFactoryFfi` — **and returns
`null` on any non-mobile platform**.

**Use cases (23 boxes):** rooms, timeline fragments, events, preload/non-preload room state,
room members, account data & room account data, to-device queue, inbound/outbound megolm
sessions and their upload queue, olm sessions, device keys + outdated flags, cross-signing
keys, SSSS cache, presences, seen device ids/keys, user profiles, read receipts. Plus a
`custom_cache_<key>` namespace inside `box_client` exposed as
`cacheCustomObject` / `getCustomCacheObject`, which Twake does not currently use at all.

**Critical implementation detail.** The SDK's `BoxCollection` is a KV abstraction over
*both* backends, picked by conditional import in `matrix_sdk_database.dart`:
`sqflite_box.dart` on native, `indexeddb_box.dart` when `dart.library.js_interop` is
available. The same box names and the same `Box<V>` API sit on top of two different
engines.

On native, every box is a table created as:

```sql
CREATE TABLE IF NOT EXISTS <box_name> (k TEXT PRIMARY KEY NOT NULL, v TEXT);
CREATE INDEX IF NOT EXISTS k_index ON <box_name> (k);
```

with `v` holding a JSON string. On web, every box is an IndexedDB object store in a
database named after the client, and values are written with `jsify()` — structured-clone
JS objects, not JSON text.

Either way the shape is the same: opaque values retrievable only by key. No relational
schema, no secondary index, no FTS. Composite keys are `TupleKey` — parts joined with
`|`, e.g. `box_events` is keyed `roomId|eventId`, `box_room_members` is `roomId|userId`.

Each `Box` also keeps an in-process `_quickAccessCache` and, once `getAllKeys()` has been
called, a full `_quickAccessCachedKeys` set. So `getAllKeys()` is cheap the second time
but pulls every key of the box into memory the first time. This applies to both backends.

### 2.2 `HiveCollectionToMDatabase` — the Tom/Twake-specific store

`lib/data/hive/hive_collection_tom_database.dart`. Registered as
`registerLazySingletonAsync` in `lib/di/global/hive_di.dart`. Encrypted with a
`HiveAesCipher` whose key lives in secure storage under
`FlutterHiveCollectionsDatabase.cipherStorageKey` (`'hive_encryption_key'`) — note it
borrows the key constant from the *legacy* Matrix DB class. Encryption is skipped on web,
iOS, and Linux-without-an-existing-key.

Four boxes:

| Box | Key | Value | Purpose |
|---|---|---|---|
| `tom_configurations_box` | `userId` | `ToMConfigurationsHiveObj` | ToM server URL, identity server URL, auth URL, login type. `preload: true`. |
| `federation_configurations_box` | `userId` | `FederationConfigurationsHiveObj` | Federation server info. |
| `third_party_contacts_box` | `userId\|contactId` | `ContactHiveObj` | Phonebook contacts resolved to Matrix IDs, i.e. the offline contact cache. |
| `invitation_status_box` | `userId\|contactId` | `InvitationStatusHiveObj` | Whether an external invitation was sent/accepted. |

Read paths: `HiveToMConfigurationDatasource`, `FederationConfigurationsDatasourceImpl`,
`HiveThirdPartyContactDatasourceImpl`, `HiveInvitationStatusDatasourceImpl`.

### 2.3 `SharedPreferences` (via `Store`)

`lib/utils/famedlysdk_store.dart` is a thin typed wrapper. Two access styles coexist:
through `getIt.get<Store>()` (the cache managers) and directly via
`SharedPreferences.getInstance()` (`RoomDraftStorage`, `theme_builder`, `lock_screen`,
`legacy_settings_migration_manager`, `web_push_web`).

**Use cases:** the logged-in client-name list (`im.twake.store.clients`); every
`SettingKeys` entry (theme, AMOLED, wallpaper, font/bubble size factor, renderHtml, hidden
event types, UnifiedPush registration + endpoint, notification ids, status message,
autoplay/GIF flags, Sentry opt-in); **unsent message drafts** (`draft_<roomId>`,
`RoomDraftStorage`); recent reactions (`ReactionsCacheManager`); UI locale
(`LanguageCacheManager`); last active account (`MultipleAccountCacheManager`); contact-sync
bookkeeping — last vault sync timestamp and three error flags
(`SharedPreferencesContactCacheManager`).

### 2.4 `FlutterSecureStorage`

Hive AES key; app-lock PIN (`SettingKeys.appLockKey`, read early in `main.dart` before the
GUI starts; on Linux it lives in SharedPreferences instead); and on iOS the shared-app-group
keychain used by `KeychainSharingManager` for the access-token session and the SSSS recovery
key (so the notification service extension can decrypt).

### 2.5 Dio caches

`lib/data/network/dio_cache_option.dart` + `lib/di/global/network_di.dart`.

- **Hive-backed disk cache** (`twake_dio_cache_hive_store`, `maxStale: 3 days`,
  `CachePolicy.forceCache`): attached to the homeserver Dio, but the allowlist
  (`addUriSupportsCache`) contains **exactly one endpoint** — the URL-preview endpoint.
- **`MemCacheStore`**: identity-server hash details, homeserver capabilities, and (per
  logged-in user, keyed by `uri + sha256(access token)`) the homeserver config endpoint.
- `DefaultCacheManager()` from `flutter_cache_manager` is used in exactly one place:
  downloading the avatar for a local notification (`lib/utils/push_helper.dart:171`).

`MatrixDioCacheInterceptor` is a custom subclass that only caches URIs on an explicit
allowlist, which is why the disk cache is nearly empty in practice.

---

## 3. Which store is live on which platform

| | Android / iOS | Web | Linux / macOS / Windows |
|---|---|---|---|
| Matrix DB | SQLite via FFI | IndexedDB (`window.indexedDB` fallback) | **throws — no database is opened** |
| ToM DB | Hive files (encrypted, except iOS) | Hive-on-IndexedDB (unencrypted) | Hive files, path from `getApplicationSupportDirectory` on Linux |
| Secure storage | Keychain / Keystore | not used (`MissingPluginException` path) | Linux deliberately skipped for new users |

CI (`.github/workflows/`) builds Android, iOS, and web only. Desktop is effectively
unmaintained, which is consistent with the desktop path above.

---

## 4. Findings and improvement opportunities

### 4.1 Nothing can be queried by content — the search story

Current state:

- **In-room search** (`ChatRoomSearchInteractor`, `TimelineSearchEventInteractor`) is a
  linear `plaintextBody.contains(keyword)` over `timeline.events` in memory, and when it
  runs out it calls `timeline.requestHistory(...)` in a loop up to `maxRequest` times —
  i.e. it pages history off the homeserver to search it.
- **Chat-list search** (`SearchRecentChatInteractor` → `rooms.searchRecentChat`) filters
  `client.rooms` in memory.
- **Server search** (`ServerSearchInteractor` → `/search`) is the only content search.

The local event store *has* the data — `box_events` holds every event the client has ever
synced — but as opaque JSON under `roomId|eventId`, so it can only be fetched by key.

**Recommended direction: an FTS5 table on the SDK's own SQLite handle.** You already have
the handle:

```dart
final db = (client.database as MatrixSdkDatabase).database; // sqflite Database
```

Sketch:

- Create `twake_search_index` as an FTS5 virtual table (`event_id UNINDEXED,
  room_id UNINDEXED, sender UNINDEXED, origin_server_ts UNINDEXED, body`) plus a small
  `twake_search_state(room_id, indexed_up_to_ts)` table. These live alongside the SDK's
  `box_*` tables in the same file; the SDK never enumerates tables, only its own box names,
  so it will ignore them.
- Populate from `client.onEvent` for new events and a background backfill walking
  `box_events` by room. Use `event.plaintextBody` after decryption, and skip redacted/edited
  originals.
- **Wrap writes in `client.database.transaction(...)`.** The SDK serialises DB access with
  `ZoneTransactionMixin`; issuing raw batches concurrently with a sync will interleave badly.
- Migration/versioning is yours to own — the SDK bumps its own `version` (currently 11) and
  its `open()` only runs `CREATE TABLE IF NOT EXISTS`, so it won't drop your table, but
  `database.delete()` on logout removes the whole file (which is what you want).

Caveats to decide up front:

- **Web has no SQLite here** — it's IndexedDB. Either accept "local search on mobile only",
  ship a Dart in-memory index for web, or move the whole client to `sqlite3` WASM (large).
- **Encryption.** The event store is already plaintext JSON on disk, so an FTS index is not
  a new class of exposure, but it makes messages *greppable* on a rooted device. If that's
  a concern, it's an argument for sqlcipher for the whole DB, not for skipping the index.
- **Cheap intermediate step:** even without FTS, because keys are `roomId|eventId` you can
  do `SELECT v FROM box_events WHERE k LIKE 'roomId|%'` and filter in Dart. That replaces
  "page history from the server" with "one local query" for rooms already synced, and is a
  few hours of work rather than a few weeks.

### 4.2 Under-used SDK capability: `cacheCustomObject`

`DatabaseApi.cacheCustomObject(String key, Map<String, Object?>)` /
`getCustomCacheObject` store an arbitrary JSON blob with a `savedAt` timestamp, scoped to
the client, cleared by `clearCache()` and deleted with the account.

Three of the four ToM Hive boxes are per-user JSON blobs keyed by `userId` — exactly what
this API is for. Moving `tom_configurations`, `federation_configurations` and
`invitation_status` there would let you **delete `HiveCollectionToMDatabase` entirely**,
along with the Hive dependency, the second encryption key, the second database path
resolver, and the sync/async `getIt` mismatch on its delete paths. Watch the one
semantic difference:
`clearCache()` wipes custom cache objects, so anything that must survive a cache clear
(arguably the ToM server URL) needs either a re-fetch path or to stay where it is.


<!-- ---

## 5. Migration leftovers

The repo has been through (at least) three migrations: FluffyChat→Twake rename, Hive→sqflite
for the Matrix store, and a partial move of contact caching from Hive to SharedPreferences.
Residue from each:

### 5.1 The vendored legacy Matrix database — 1861 lines

`lib/utils/matrix_sdk_extensions/hive_collections_database.dart` is a copy of Famedly's old
Hive `DatabaseApi`, header comment included:

> This database does not support file caching! Use `MatrixSdkDatabase` instead. Don't forget
> to properly migrate!

It is still *reachable*: `FlutterHiveCollectionsDatabase` extends it and is passed as
`legacyDatabaseBuilder` (`client_manager.dart:148`), so the SDK opens it, copies data into
the new DB, and deletes it — but only for installs that haven't launched since the sqflite
migration. It also carries live iOS keychain logic in its `insertClient`/`updateClient`
overrides, which is worth checking is duplicated on the new path before deleting.

This is the single largest chunk of quasi-dead code in the storage layer. Recommendation:
pick a version floor, announce it, delete `hive_collections_database.dart`,
`flutter_hive_collections_database.dart`, and the `legacyDatabaseBuilder` argument.

### 5.2 `MigrateV6ToV7` is unreachable for practically everyone

`lib/migrate_steps/migrate_v6_to_v7/`. Fired only from
`FlutterHiveCollectionsDatabase._onStartMigrating` when `currentVersion == 6 &&
newVersion == 7` — while that class declares `version => 8`. So it can only run for a user
whose legacy Hive DB is still at v6. The whole `migrate_steps/` package (an abstract base
class with one implementation and one call site) dies with §5.1.

### 5.3 Dead DTOs and constants

- `ThirdPartyContactHiveObj` and its subclasses `PhoneNumberHiveObject` / `EmailHiveObject`
  (`lib/data/hive/dto/contact/third_party_contact_hive_obj.dart`) are referenced **only from
  their own file**. The box named `third_party_contacts_box` actually stores
  `ContactHiveObj`.
- `SettingKeys.databasePassword` (`'database-password'`) is declared and never read.
- `lib/utils/copy_map.dart` duplicates the SDK's internal `copy_map.dart`; the legacy DB
  imports the SDK's via `implementation_imports`, the ToM datasources import Twake's.

### 5.4 "Hive" naming that no longer means Hive

The Matrix side has not used Hive since the sqflite migration, but the vocabulary stayed:

`HiveThirdPartyContactDatasource(Impl)`, `HiveContactRepository`,
`HiveThirdPartyContactRepositoryImpl`, `HiveInvitationStatusDatasource/Repository/
Interactor`, `HiveGetInvitationStatusState`, `ContactsHiveErrorEnum`,
`SharedPreferencesContactCacheManager.keyContactsHiveError`, the local variables
`hiveContacts` / `hiveCollectionFederationDatabase` (which is the *ToM* database, not a
federation one), and `NetworkDI.hiveCacheDioInterceptorName`.

Some of these genuinely still touch Hive (the ToM boxes do). The misleading ones are the
error enum surfaced in UI state (`HasErrorFromHiveState`) and anything near
`client.database`. Renaming to `LocalContactRepository` / `LocalStorageError` etc. is
mechanical and would remove the main source of confusion when reading this layer.

### 5.5 Two one-way rename migrations still running on every launch

- `LegacySettingsMigrationManager.migrateLegacySettingKeys()` runs at every cold start and
  iterates 17 `chat.fluffy.*` → `chat.twake.*` key pairs plus the app-lock PIN
  (secure storage, or SharedPreferences on Linux).
- `ClientManager` reads `im.fluffychat.store.clients` as a fallback and rewrites to
  `im.twake.store.clients`.

Both are cheap but permanent. They deserve a dated removal note in the same way as §5.1.

### 5.6 Contact caching is split across two stores mid-migration

Contact *data* lives in Hive (`third_party_contacts_box`); contact *sync state* (three
error flags plus the last-vault-sync timestamp) lives in SharedPreferences via
`SharedPreferencesContactCacheManager`, whose key names still say "hive". Reads in
`TryGetSyncedPhoneBookContactInteractor` join the two by hand. Whichever store wins in
§4.2, these should end up in the same place.

---

## 6. Suggested order of work

| Priority | Item | Effort | Section |
|---|---|---|---|
| 1 | Fix `getIt.get` → `getAsync` on the two delete paths | XS | 4.4 |
| 2 | Add `invitationStatus` to `clear()`; clear per-box on web | XS | 4.3 |
| 3 | Batch + de-scan third-party contact reads/writes | S | 4.2 |
| 4 | Decide desktop: fix `openSqfliteDb` or drop the platforms | S | 4.1 |
| 5 | `LIKE 'roomId\|%'` local prefilter for in-room search | S | 4.6 |
| 6 | Delete the legacy Hive Matrix DB + `migrate_steps/` | M | 5.1, 5.2 |
| 7 | FTS5 index + incremental indexer (mobile first) | L | 4.6 |
| 8 | Collapse the ToM Hive DB into `cacheCustomObject`, drop `hive` | M | 4.7 |
| 9 | Rename the `Hive*` identifiers that no longer mean Hive | M | 5.4 |

Items 6–8 are best done in that order: deleting the legacy DB removes the last consumer of
`hive` on the Matrix side, and moving the ToM boxes removes the last consumer overall, at
which point `hive`, `hive_flutter` and `dio_cache_interceptor_hive_store` can all leave
`pubspec.yaml`.

---

## 7. File reference

```
lib/utils/client_manager.dart                                  client + DB construction
lib/utils/open_sqflite_db.dart                                 sqflite path / factory
lib/utils/famedlysdk_store.dart                                SharedPreferences wrapper
lib/utils/room_draft_storage.dart                              drafts
lib/utils/manager/legacy_settings_migration_manager.dart       fluffy → twake prefs
lib/utils/matrix_sdk_extensions/hive_collections_database.dart LEGACY Matrix DB (1861 L)
lib/utils/matrix_sdk_extensions/flutter_hive_collections_database.dart  legacy wrapper
lib/data/hive/hive_collection_tom_database.dart                ToM Hive DB
lib/data/hive/dto/**                                           Hive DTOs (one unused)
lib/data/datasource_impl/tom_configurations_datasource_impl.dart
lib/data/datasource_impl/federation_configurations_datasource_impl.dart
lib/data/datasource_impl/contact/hive_third_party_contact_datasource_impl.dart
lib/data/datasource_impl/invitation/hive_invitation_status_datasource_impl.dart
lib/data/local/**                                              prefs-backed cache managers
lib/data/network/dio_cache_option.dart                         dio hive + mem cache
lib/di/global/{hive_di,network_di,dio_cache_interceptor_for_client}.dart
lib/domain/usecase/room/chat_room_search_interactor.dart       in-room search (linear)
lib/domain/usecase/search/search_recent_chat_interactor.dart   chat list search (in-memory)
lib/migrate_steps/**                                           v6→v7, effectively dead
lib/widgets/matrix.dart                                        duplicate ToM DB open (:516)
``` -->