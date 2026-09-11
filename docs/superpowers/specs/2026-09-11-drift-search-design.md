# Drift-backed client-side search

**Date:** 2026-09-11
**Branch:** `search/indexed-4`
**Status:** design, approved in outline — pending review of this document
**Supersedes for the indexed track:** `2026-08-13-lunr-inverted-index-experiment-design.md`

Background reading: `docs/db_report.md` §4.1 (why nothing is queryable by content
today) and `docs/pres.pdf` (the SimpleMatcher / IndexedMatcher survey). This
document is IndexedMatcher 3 from slide 10, scoped up from "chat-room search" to
every client-side search surface.

---

## 1. Decisions taken

These were settled before design and are not reopened here.

| # | Question | Decision |
|---|----------|----------|
| 1 | What moves to SQL? | **Everything.** Messages, rooms, members, contacts, blocked users, stickers, emotes. Every client-side search becomes a query. |
| 2 | Plaintext at rest on web? | **Yes**, same as mobile. Consistent with "we encrypt nothing at rest today" (slide 16). |
| 3 | Backfill depth | **Already-local events only.** One walk of `box_events` per room, then live. No history pagination. |
| 4 | Server `/search` | **Kept.** Local first, server results appended, de-duplicated by `event_id`. |
| 5 | Tokenizer | **`unicode61 remove_diacritics 2` everywhere.** No trigram special case. |

### 1.1 Accepted regressions

Recorded so they are not later mistaken for bugs.

- **Infix matching is lost in the pickers.** Today every picker matches with
  `.contains()`, so typing `mit` finds *Smith*. FTS5's `unicode61` tokenizer is
  word-based: prefixes match (`smi*` → Smith), infixes do not. Accepted
  knowingly in exchange for one tokenizer and one code path.
- **Coverage is bounded by decryptability.** Encrypted history is indexable only
  as far back as this device holds megolm keys. Coverage therefore differs per
  device and is not a function of effort.
- **Coverage is bounded by what has synced.** Decision 3 means history the
  device never pulled is not in the index; `/search` remains the only way to
  reach it, for unencrypted rooms only.
- **`Đ` / `đ` never folds to `D` / `d`.** Verified empirically on SQLite 3.46.1
  under `remove_diacritics` 0, 1 and 2 — all three leave it alone, because
  U+0110/U+0111 is a distinct Vietnamese letter with a stroke, not a letter
  carrying a diacritic. Consequence: **searching `dang` will never find
  `Đặng`**, and `do` will never find `Đỗ`. Given this product's Vietnamese user
  base this is the most likely of the accepted regressions to be reported as a
  bug, and it is *not* fixable by tokenizer choice: closing it needs a custom
  fold applied at both index and query time, which decision 5 rules out for now.
  Everything else Vietnamese does fold, but only under mode 2 — `Nguyễn` →
  `nguyen` and `Việt` → `viet` both fail under `remove_diacritics 1`, which is
  why that exact value is a Global Constraint and is now pinned by a
  discriminating test rather than by the old `Équipe`/`equipe` fixture, which
  passed under every mode except 0 and therefore guarded nothing.

### 1.2 Concern on record

Rewiring the *pickers* to SQL was advised against during brainstorming and
overruled. The reasoning, preserved for whoever reads this later: pickers search
live SDK state that sync mutates continuously, their corpora are hundreds of
rows where a linear scan already costs microseconds, and mirroring that state
into SQL introduces a second source of truth whose staleness is user-visible.
§5.2 is the machinery that exists to contain that risk. If picker staleness
becomes a recurring bug source, reverting the pickers to `SearchEngine` while
keeping the message index is a clean retreat — the two halves do not depend on
each other.

---

## 2. Goals and non-goals

**Goals.** One query path for every client-side search. Ranked results
(`bm25()`). Correct diacritic folding at index *and* query time. Highlight spans
produced by the engine that matched, not re-derived. Sub-10ms queries at 5k+
messages. Identical behaviour on Android, iOS and web.

**Non-goals.** Searchable encryption on the server (see the OpenSSE link on
slide 17). Encrypting the index at rest — out of scope by decision 2, and
pointless while the SDK database beside it is plaintext (slide 15). Desktop:
not a target, though Drift will work there where `openSqfliteDb` currently
returns `null`, so desktop stops being *actively broken* as a side effect.

Engine-produced spans cover **every** highlighting surface the app has; there is
no HTML-rendered exception, because that path is dead code (§7.3).

---

## 3. Architecture

Four units, each independently testable.

```
                  ┌──────────────────────────────┐
  SDK sync/decrypt│                              │
  ───────────────▶│        SearchIndexer         │──writes──┐
  ToM contacts    │  write-through (messages)    │          │
  ───────────────▶│  snapshot reconcile (others) │          ▼
                  └──────────────────────────────┘   ┌─────────────┐
                                                     │SearchDatabase│  Drift
                  ┌──────────────────────────────┐   │  (per user)  │
  UI call sites   │      SearchRepository        │◀──└─────────────┘
  ───────────────▶│  typed queries, one per kind │
                  └──────────────────────────────┘
                                 │
                                 ▼
                  ┌──────────────────────────────┐
                  │      SearchResultMerger      │  local ∪ /search
                  └──────────────────────────────┘
```

- **`SearchDatabase`** — the Drift database. One file per `userId`, opened
  beside the SDK's, named `search_<userId>.sqlite`. Knows nothing about Matrix.
- **`SearchIndexer`** — the only writer. Owns write-through for messages, the
  debounced snapshot for everything else, backfill, and teardown.
- **`SearchRepository`** — the only reader. Typed queries returning domain
  models with highlight spans attached.
- **`SearchResultMerger`** — combines local results with `/search` (§8).

**Why a separate database file rather than FTS5 tables on the SDK's own sqflite
handle** (the alternative in `db_report.md` §4.1): Drift buys web support,
typed queries and real migrations, which the raw handle does not. The price,
paid explicitly in §6, is that `clearCache()`, logout and account deletion must
be wired by hand in two places, and we lose the SDK's `ZoneTransactionMixin`
write serialisation — so the indexer owns its own write queue (§5.3).

---

## 4. Schema

Two FTS domains, not seven. Messages and everything-else behave differently
enough to justify separate tables, but rooms, members, contacts, blocked users,
stickers and emotes are all "an id, a kind, and two or three display strings" —
collapsing them into one table removes five near-identical table pairs, keeps
the reconciler to a single code path, and makes the global search screen
(slide 3's "one main search widget") a single ranked query rather than a
six-way fan-out.

Both domains use the **external-content** FTS5 pattern: a normal Drift table
holds the rows, an FTS5 virtual table indexes them, and triggers keep the two in
step. This is the pattern drift documents, it avoids storing body text twice,
and `highlight()` / `snippet()` work unchanged against it.

### 4.1 Messages

```sql
CREATE TABLE messages (
  event_id        TEXT NOT NULL PRIMARY KEY,
  room_id         TEXT NOT NULL,
  sender          TEXT NOT NULL,
  origin_server_ts INTEGER NOT NULL,
  body            TEXT NOT NULL,
  is_redacted     INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX messages_room_ts ON messages (room_id, origin_server_ts DESC);

CREATE VIRTUAL TABLE messages_fts USING fts5 (
  body,
  content = 'messages',
  content_rowid = 'rowid',
  tokenize = "unicode61 remove_diacritics 2"
);
```

Plus the three standard external-content triggers (`AFTER INSERT`,
`AFTER DELETE`, `AFTER UPDATE`) writing into `messages_fts`.

Note `is_redacted` rather than deletion: redaction must remove a message from
results, but the row is the idempotency anchor for re-decryption (§5.1), so it
is tombstoned rather than dropped. Queries filter `is_redacted = 0`.

### 4.2 Entities

```sql
CREATE TABLE entities (
  id             TEXT NOT NULL,
  kind           TEXT NOT NULL,   -- room | member | contact | blockedUser | sticker | emote
  scope_id       TEXT NOT NULL DEFAULT '', -- room_id for member/sticker/emote; '' otherwise
  primary_text   TEXT NOT NULL,   -- display name, room name, sticker shortcode
  secondary_text TEXT,            -- matrix id, direct-chat mxid, sticker body
  tertiary_text  TEXT,            -- emails + phone numbers, space-joined
  sort_key       INTEGER,         -- last activity for rooms; null otherwise
  PRIMARY KEY (kind, id, scope_id)
);

CREATE VIRTUAL TABLE entities_fts USING fts5 (
  primary_text, secondary_text, tertiary_text,
  content = 'entities',
  content_rowid = 'rowid',
  tokenize = "unicode61 remove_diacritics 2"
);
```

`scope_id` is `NOT NULL DEFAULT ''` rather than nullable because SQLite permits
NULLs in a non-`INTEGER` `PRIMARY KEY`, which would silently stop the key
enforcing uniqueness for exactly the unscoped kinds (rooms, contacts, blocked
users) that the reconciler relies on it to deduplicate.

`tertiary_text` flattens the multi-valued contact fields (`emails`,
`phoneNumbers`) that `presentation_search_extension.dart` currently extracts
individually. Field-scoped queries (`primary_text : foo`) preserve the
per-field weighting those extractors imply; column weights go into `bm25()`.

### 4.3 Migrations

Drift schema versioning from v1. `SearchDatabase` holds **derived data only** —
every row is reconstructible from the SDK database and the ToM caches. So the
migration strategy for any breaking change is *drop and rebuild*, not a data
migration. This is a deliberate, load-bearing simplification: it means schema
changes are cheap forever, at the cost of one backfill after an upgrade.

### 4.4 Query escaping

FTS5 parses its `MATCH` argument as a query language, so a raw user needle
containing `:`, `-`, `*`, `^`, `"`, `(`, `)`, or a bare `OR` / `NOT` / `NEAR`
either throws or silently means something the user did not type. The lunr
experiment hit the same class of problem and worked around it by constructing
clauses programmatically instead of passing the needle to a parser.

One helper, `ftsMatchQuery(String needle, {bool prefix = true})`, owns this:
wrap the needle in double quotes so it is a single literal phrase, double any
inner quote, and append `*` for prefix matching only when the needle ends in a
token character — `"foo."*` is a syntax error. **Every** query built from user
input goes through it; no call site passes a raw needle to `MATCH`.

---

## 5. The indexer

### 5.1 Messages — write-through

Hooks `client.onEvent` and, critically, the **decryption** path rather than the
receipt path: an encrypted event arrives as ciphertext and becomes indexable
only once decrypted, which may happen long after receipt and may happen more
than once for the same event. Consequences:

- Writes are `INSERT ... ON CONFLICT(event_id) DO UPDATE`. Re-decrypting an
  already-indexed event must be a no-op, not a duplicate.
- Only `m.room.message` events with a non-empty `plaintextBody` are indexed.
  State events, reactions and redactions are not messages.
- **Edits** (`m.replace`) update the *original* event's row and are not indexed
  as rows of their own — matching what the timeline renders.
- **Redactions** set `is_redacted = 1` on the target.

### 5.2 Entities — debounced snapshot reconcile

No per-event hooks. After each sync settles, a debounce (proposed 2s, tuned
against the 5s recent-chats debounce already in the codebase) triggers a
snapshot: read `client.rooms`, the relevant participant lists, the ToM contact
cache, the ignore list, and the room image packs; write them into `entities`
inside one transaction; delete rows of that kind no longer present.

The property that makes this the right mechanism: **every snapshot is a full
repair.** A bug that writes a wrong row produces a transient wrong result, not a
permanent one. Given §1.2, that self-healing is the main containment.

Cost control: participant lists are only snapshotted for rooms whose members are
already loaded, plus the currently open room. Snapshotting every member of every
room would force member loads the app otherwise defers. This means member search
in a room you have never opened returns partial results until it loads — an
acceptable and *self-correcting* gap.

### 5.3 Write serialisation

The SDK serialises its own database access with `ZoneTransactionMixin`; we are
outside that. `SearchIndexer` therefore owns a single-consumer write queue, and
all writes — write-through, snapshot, backfill — pass through it. Nothing else
in the app holds a write handle to `SearchDatabase`.

### 5.4 Backfill

On first open after upgrade, and after any drop-and-rebuild migration (§4.3),
walk `box_events` room by room and index what is already local. Per
`db_report.md` §2.1 the keys are `roomId|eventId`, so this is a prefix scan per
room rather than a full-table read.

- Chunked, yielding between rooms, so the UI never freezes. This is the mistake
  the lunr experiment made — its `rebuild()` blocked the isolate for its full
  duration and made a debounce load-bearing.
- Resumable: progress recorded per room in a `backfill_state(room_id,
  indexed_up_to_ts)` table, so a kill mid-backfill costs one room, not all.
- Idempotent by §5.1, so re-running is always safe.

---

## 6. Lifecycle

The wiring Drift costs us by living in a separate file from the SDK's. Each of
these is a place where getting it wrong leaks plaintext or serves stale results.

| Trigger | Required action |
|---------|-----------------|
| Login / account switch | Open `search_<userId>.sqlite`; start indexer; backfill if empty |
| Logout | Close, then **delete the file** |
| Account removal | Same as logout |
| SDK-initiated `clearCache()` | Wipe all tables and re-backfill. The SDK clears its events; an index that outlives them serves results the app can no longer open — slide 15's point |
| App background | Flush the write queue |

### 6.1 OPEN — web logout does not delete the index. Blocks plan 2.

Established while implementing phase 0's `SearchDatabaseProvider`.

**Deleting rows is not enough, on any platform.** SQLite's `DELETE` does not zero
freed pages (that is what `PRAGMA secure_delete` does), so content stays
forensically recoverable on the freelist until those pages are reused; WAL mode
compounds it, because pre-delete pages remain in the `-wal` file until the next
checkpoint. For a store of decrypted message bodies, an emptied-but-present file
does not satisfy "nothing at rest after logout". Native `deleteFor` therefore
removes the file **and its `-wal` / `-shm` / `-journal` sidecars** — deleting only
the main `.sqlite` would leave plaintext in the WAL.

**On web, none of that is possible and nothing equivalent is done yet.** There is
no `dart:io` file; the browser backend lives in IndexedDB/OPFS, which the
provider does not currently configure. So `deleteFor` on web performs a close and
nothing else, and **a web logout would leave decrypted message bodies in origin
storage**. Decision 2 puts the index on web and this section requires logout to
remove it, so this is an unmet requirement, not a nicety.

It is harmless *today* only because nothing writes message bodies yet — phase 0
leaves the database empty. **It must be closed before plan 2's indexer starts
writing real content.** Closing it means configuring the web backend explicitly
and deleting the IndexedDB/OPFS database on logout, rather than relying on a
`QueryExecutor` abstraction that exposes no storage handle.

Two corrections to what an earlier revision of this section assumed, both
verified against the code:

- **The app never calls `client.clearCache()`.** `grep -rn "clearCache" lib/`
  finds only l10n strings and the settings screen, whose "Clear cache" action
  (`settings_data_and_storage.dart:112 _clearCacheDir`) deletes
  `getTemporaryDirectory()` and nothing else. It touches neither the SDK
  database nor ours, so it needs no wiring. The `clearCache()` row above remains
  because the **SDK** can invoke it internally — confirm which paths do before
  implementing, and if none do, delete the row rather than writing defensive
  code for an event that cannot happen.
- **Logout is two symmetrical methods**, `_logoutActionsOnMobile` and
  `_logoutActions` in `lib/pages/settings_dashboard/settings/settings.dart:118`
  and `:139`. Both wrap a `Future.wait([...])` in `try`/`catch`; the second also
  has a `finally`. Index deletion must go in a `finally` in both, so a failing
  `client.logout()` cannot leave decrypted message bodies on disk.

---

## 7. The rewire

### 7.1 `SearchEngine` call sites (5)

Currently on `main`; the TW-313x series rewired these to `SearchEngine` and this
work rewires them again to `SearchRepository`.

| File | Corpus | Target query |
|------|--------|--------------|
| `lib/domain/model/room/room_list_extension.dart:20` | recent chats | `kind = 'room'` |
| `lib/presentation/mixins/search_recent_chat_mixin.dart:30` | recent chats | `kind = 'room'` |
| `lib/domain/model/extensions/contact/contact_extension.dart:335` | ToM contacts | `kind = 'contact'` |
| `lib/utils/extension/presentation_search_extension.dart:20` | contacts (predicate) | see below |
| `lib/pages/chat/input_bar/input_bar.dart:236` | room autocomplete | `kind = 'room'` |

`presentation_search_extension.dart` is the awkward one: `doesMatchKeyword` is a
**predicate on a single object**, called from widget build paths, not a query.
It cannot become a per-object SQL call. It becomes: the controller runs one
query, collects the matching id set, and the predicate degrades to a set
membership test. Every caller of `doesMatchKeyword` must be checked for whether
it has a controller in scope that can own that query.

### 7.2 Raw `.contains()` call sites (~20)

Never rewired to `SearchEngine`; they go straight to `SearchRepository`.

| File | Corpus | Target |
|------|--------|--------|
| `settings_blocked_users/settings_blocked_user.dart:95` | blocked users | `kind = 'blockedUser'` |
| `chat_details/removed/removed.dart:67` | removed members | `kind = 'member'`, scoped |
| `chat_details/assign_roles/assign_roles.dart:130` | members | `kind = 'member'`, scoped |
| `chat_details/exceptions/exceptions.dart:77` | members | `kind = 'member'`, scoped |
| `chat_details/assign_roles_member_picker/…:73` | members | `kind = 'member'`, scoped |
| `chat/sticker_picker_dialog.dart:33` | stickers | `kind = 'sticker'`, scoped |
| `chat_list/stories_header.dart:118` | stories | `kind = 'room'` |
| `chat/input_bar/input_bar.dart:121,141,164` | emotes | `kind = 'emote'`, scoped |
| `chat/input_bar/input_bar.dart:211,215` | room members | `kind = 'member'`, scoped |

Excluded — not search: `settings_data_and_storage_constants.dart:73` (file
extension test), `platform_infos.dart:97` (user-agent sniff).

### 7.3 Highlighting

The current highlighter re-derives the match with a `RegExp` on the **raw**
string, which is why folding and highlighting cannot both be correct today
(slide 6). Replaced by spans from the engine.

`SearchRepository` returns, alongside each row, the spans FTS5 reports via
`highlight(table, col, '<start-sentinel>', '<end-sentinel>')` using sentinels
outside the printable range (`U+0002` / `U+0003`), parsed into offset pairs.
Callers build `TextSpan`s from offsets and never see the sentinels.

| Symbol | Fate |
|--------|------|
| `string_extension.dart:220 buildHighlightTextSpans` | Replaced by span-driven builder |
| `string_extension.dart:277 substringToHighlight` | Deleted — `snippet()` does the ellipsis window |
| `string_extension.dart:203 htmlHighlightText` | **Deleted** — dead code, see below |
| `widgets/highlight_text.dart:28` | Takes spans instead of a keyword |
| `widgets/file_widget/base_file_tile_widget.dart:160` | Takes spans |
| `pages/chat_search/chat_search_view.dart:275` | Uses `snippet()` output |
| `pages/search/search.dart:79` | Uses `snippet()` output |

**There is no HTML highlighting path to preserve.** `htmlHighlightText` has zero
production call sites — `lib/utils/string_extension.dart:203` and six tests in
`test/string_extension_test.dart`, nothing else. Search results render as plain
text through `HighlightText`. It is deleted along with its tests in phase 6, and
engine spans therefore cover every highlighting surface the app actually has.

Recorded in case an HTML-rendered highlight is ever wanted: the mapping is
tractable, not blocked. `plaintextBody` is not the sender-supplied `body`
fallback — it is `HtmlToText.convert(formatted_body)` (`event.dart:319`), a
deterministic local function of the HTML. FTS5 offsets can therefore be mapped
back onto the source HTML by re-running that conversion (253 lines) with
position tracking, on demand, for the handful of results actually on screen — so
no offset map needs storing. Offsets derived that way land only inside text
nodes, which makes the result strictly more correct than today's regex, whose
tag-alternation exists precisely to avoid matching inside markup.

### 7.4 Deletions once the last caller is gone

`lib/utils/search/search_engine.dart`, `lib/utils/search/search_options.dart`,
`lib/utils/search/steps/`, and the `getIt.registerSingleton(const SearchEngine())`
at `lib/di/global/get_it_initializer.dart:209`.

---

## 8. Merging with server search

`ServerSearchInteractor` stays. The merge rule, per decision 4:

1. Query local FTS5, ranked by `bm25()`. Render immediately.
2. Issue `/search` in parallel. On response, append results whose `event_id` is
   not already present.
3. Server results are appended as a distinct, later block — **not** interleaved
   by score.

Point 3 is deliberate. `bm25()` scores and Synapse's ranks have no common scale
(slide 9's open problem); interleaving them would invent an ordering that means
nothing. A visible "older results from the server" boundary is honest about
where the numbers come from, and does not pretend to a unified ranking we do not
have. If product wants true interleaving, that is a separate piece of work
requiring a re-scoring pass over server results against local corpus statistics.

---

## 9. Packaging

### 9.1 Dependencies

**The `sqlite3_flutter_libs` EOL migration is blocked, not deferred.** It is
published `0.6.0+eol` ("update to version 3.x of package:sqlite3 instead") and
the repo pins `^0.5.40` (`pubspec.yaml:226`). Resolving drift against this
repo's graph showed why `sqlite3: ^3.x` is unreachable:

```
riverpod_generator 3.0.0 → analyzer >=7.0.0 <9.0.0
drift_dev 2.34.3+        → analyzer ^13.0.0          (no overlap)
  ⇒ drift / drift_dev resolve to 2.31.0
drift 2.31.0             → sqlite3 ^2.6.0            (resolved 2.9.3)
  ⇒ sqlite3 ^3.x would break drift itself
```

So it is blocked on bumping `riverpod_generator` to 4.x, which touches
unrelated generated code. `^0.5.40` stays until then;
`test/utils/sqflite_ffi_smoke_test.dart` pins the sqflite/FFI behaviour the
Matrix SDK depends on so a future bump cannot break it silently.

Versions: `drift` 2.31.0, `drift_flutter` **0.2.8** (0.3.x requires the EOL
package), `drift_dev` 2.31.0 (dev). `build_runner 2.10.5` and `matrix 7.2.2`
are already present. Dart `>=3.10.0` / Flutter 3.38.9 satisfy all of it.

### 9.2 Web

Drift on web runs sqlite3 compiled to WASM; `web/sqlite3.wasm` and
`web/drift_worker.js` are committed, fetched by
`scripts/fetch_drift_web_assets.sh` which reads both versions from
`pubspec.lock`.

**FTS5 confirmed present (Task 5)** — `unicode61 remove_diacritics 2` folding,
`highlight()` and `bm25()` all work in the browser, byte-for-byte identical to
the native Android result. That runtime probe
(`integration_test_capability/search_fts5_web_test.dart`) is a **manual
one-time check**: headless `flutter drive` hangs after completion on this
Flutter version and needs a manual kill, so it does not belong in a per-PR job.
What runs per PR is `test/utils/search/web_wasm_fts5_asset_test.dart`, which
inspects the committed wasm's symbol table for `fts5`, `unicode61`,
`remove_diacritics`, `bm25`, `highlight`, `snippet`. That guards against the
asset silently losing FTS5 in a dependency bump; it does not re-prove runtime
behaviour.

**Storage backend is `sharedIndexedDb`, not OPFS.** `missingFeatures` reports
`dedicatedWorkersInSharedWorkers` and `sharedArrayBuffers`; OPFS's fast path
needs the latter, which browsers gate behind cross-origin isolation
(COOP/COEP headers) that this deployment does not set. This follows from
headers, not per-device capability, so it holds for **every** web client.

**Throughput (Task 6), desktop headless Chrome only:** 5000-row insert 538ms;
50-query MATCH + `bm25()` + LIMIT 20 loop giving mean 7.23ms, **p95 8.0ms**
(nearest-rank; one outlier at 36.1ms, rest 6.1–8.5ms). Debug build and a
100%-selectivity corpus, so pessimistic on both counts. That **meets** §11's
10ms p95 gate on that configuration.

**It does not establish mobile web.** The backend classification generalises;
the performance number does not. Mobile Chrome and iOS Safari differ in
hardware and IndexedDB implementation, and with 20% headroom plus a 3.6×-gate
outlier there is no basis to extrapolate. See §10 and §11.

Safari's OPFS is worker-only, should COOP/COEP ever be added. Note this is a
*second* storage engine on web beside the SDK's IndexedDB — new first-load
payload weight.

### 9.3 CI

The asset fetch runs in the `widget_test` job before `flutter test`, so builds
do not depend on a developer having run the script locally.

## 10. Risks

| Risk | Severity | Mitigation |
|------|----------|------------|
| Mirror staleness in pickers (§1.2) | High | Snapshot reconcile is self-healing (§5.2); pickers can retreat to `SearchEngine` independently |
| FTS5 missing from the WASM build | High | Verify in phase 0 — it gates the entire web story |
| `clearCache()` not wired → index outlives events | High | §6; explicit test |
| `sqlite3_flutter_libs` stays on an EOL package indefinitely | Medium | Blocked on bumping `riverpod_generator` to 4.x (§9.1); not schedulable within this plan. Behaviour pinned by `test/utils/sqflite_ffi_smoke_test.dart` so a future bump can't regress it silently |
| Backfill jank on large accounts | Medium | Chunked + resumable (§5.4) |
| Plaintext at rest on web widens XSS blast radius | Medium | Accepted, decision 2 |
| `sharedIndexedDb` (the only web backend reachable here — see §9.2) is too slow | Medium | **OPEN.** Measured in phase 0 (Task 6) on **desktop headless Chrome only**: p95 8.0ms / mean 7.23ms at 5000 rows (debug-mode `flutter drive`, 100%-selectivity corpus — both pessimistic), meeting spec §11's <10ms p95 gate on that one configuration with only 20% headroom and a 36.1ms single-query outlier observed. This does **not** establish the gate holds on mobile web: Android Chrome (different hardware/V8) and iOS Safari (materially different IndexedDB implementation) are unmeasured, even though they share the same backend classification (no COOP/COEP anywhere ⇒ no OPFS for anyone). **Closes when:** the same benchmark is run on at least one real Android Chrome and one real iOS Safari target (device or equivalent emulator/simulator) and both meet the p95 gate; until then this risk stays open. |
| Index size growth unbounded | Low | External-content FTS5 avoids duplicate body storage; measure at 50k messages |

---

## 11. Testing

- **Characterization tests first.** Before rewiring each call site, capture its
  *current* matching behaviour in a test. Given §1.1's accepted regressions, we
  need to know exactly which behaviour changed and confirm each change is one we
  chose rather than one we caused.
- **Database tests** run against drift's in-memory `NativeDatabase`, no Flutter
  binding needed. Schema, triggers, folding, ranking, `highlight()` offsets.
- **Indexer tests** drive fake event streams: decrypt-twice idempotency, edit
  collapsing, redaction tombstoning, snapshot repair of a deliberately corrupted
  row.
- **Folding fixtures** reuse the corpus from the lunr experiment so the results
  are directly comparable: `Équipe`/`equipe`, `Tèo`/`teo`, `INVITE`/`invite`,
  `/send`, `/me`, CJK. The lunr run's known losses become this design's
  regression tests.
- **Performance gates**, on the same 100/1000/5000-document fixtures the lunr
  experiment measured, so the two are comparable: query p95 under 10ms at 5000,
  backfill throughput recorded per platform. Web: OPFS is not reachable in
  this deployment (no COOP/COEP headers; §9.2/§10), so there is no
  OPFS-vs-IndexedDB contrast to run — `sharedIndexedDb` is the only backend
  for every web client. What *is* still outstanding is a **mobile-browser**
  measurement: Task 6 (phase 0) measured only desktop headless Chrome; the
  gate must still be checked on Android Chrome and iOS Safari before this
  gate is considered closed for web (§10).
- **Lifecycle tests**: logout deletes the file; `clearCache()` empties and
  rebuilds; account switch opens the right file.

---

## 12. Order of work

| Phase | Content | Gate |
|-------|---------|------|
| 0 | Add drift; web WASM assets; **verify FTS5 in WASM**; measure OPFS vs IndexedDB. (`sqlite3_flutter_libs` → `sqlite3 3.x` is **not** in this phase — §9.1 — it's blocked on a `riverpod_generator` 4.x bump, outside this plan's scope) | App builds and runs unchanged on all three platforms |
| 1 | `SearchDatabase` schema, codegen, open/close per account, §6 lifecycle | Lifecycle tests green |
| 2 | `entities` mirror, snapshot reconciler, `SearchRepository` entity queries | Reconciler repairs corrupted rows in test |
| 3 | Rewire the ~25 picker call sites (§7.1, §7.2), behind characterization tests | Per-call-site diff reviewed against captured behaviour |
| 4 | `messages` FTS, write-through indexer, backfill from `box_events` | Performance gates met |
| 5 | Chat-room search + global search rewire; `SearchResultMerger` (§8) | Merge de-duplication tested |
| 6 | Highlighting rewire (§7.3); delete `SearchEngine` and `steps/` (§7.4) | No references remain |

Phases 2–3 and 4–5 are independent of each other and can proceed in parallel
after phase 1. Phase 6 requires both.
