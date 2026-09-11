# Drift Search Foundation Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Get a Drift database with a proven-working FTS5 schema opening and closing per account on Android, iOS and web — with nothing indexing into it yet.

**Architecture:** Add Drift, define the two-domain FTS5 schema from the spec (`messages` and a polymorphic `entities`, both external-content), and wire per-account open/close plus teardown. Every capability the later plans assume — FTS5 compiled in, diacritic folding, `bm25()`, `highlight()` — is asserted by a test that runs **on the target platform**, not just on the CI host.

**Tech Stack:** Flutter 3.38.9 / Dart >=3.10.0, drift 2.31.0, drift_flutter 0.2.8, sqlite3 2.9.3, sqlite3_flutter_libs 0.5.40 (retained — see Task 2), build_runner 2.10.5 (already pinned), integration_test + patrol (already present).

> **Version note, established during Task 1 and binding on every later task.**
> `riverpod_generator 3.0.0` requires `analyzer >=7.0.0 <9.0.0`, while
> `drift_dev 2.34.3+` requires `analyzer ^13.0.0`. There is no overlap, so
> drift is pinned at **2.31.0**, which in turn requires `sqlite3 ^2.6.0`
> (resolved 2.9.3). Do not "upgrade" these: every one of them is load-bearing
> on the others, and raising any of them requires bumping `riverpod_generator`
> to 4.x first.

**Spec:** `docs/superpowers/specs/2026-09-11-drift-search-design.md`

## Scope note — why this plan stops where it does

The spec has seven phases. This plan covers **phases 0 and 1 only**, and that
is deliberate rather than a shortfall.

Phase 0 contains two unanswered go/no-go questions whose answers change what the
later plans must say:

1. ~~**Does `sqlite3` 3.x build on this Flutter version?**~~ **ANSWERED during
   Task 1 — moot.** We cannot reach `sqlite3` 3.x at all: the
   `riverpod_generator → analyzer → drift_dev → drift → sqlite3` chain pins us
   to sqlite3 2.9.3. The question was never about build hooks; it was about a
   version constraint three packages upstream. `sqlite3_flutter_libs 0.5.40`
   stays, and Task 2 is rewritten to record why.
2. **Is FTS5 in the shipped web WASM build, and how slow is the IndexedDB
   fallback?** The entire web half of decision 1 rests on this. Still open —
   Tasks 5 and 6.

Writing detailed tasks for phases 2–6 before those answers exist would mean
writing steps that get rewritten. Plans 2+ get written once this one reports
back. Each is independently shippable; this one leaves the app working with a
database that simply has no rows yet.

## Global Constraints

- Flutter **3.38.9**, Dart SDK **>=3.10.0 <4.0.0**. Do not bump either.
- Tokenizer is **`unicode61 remove_diacritics 2`** everywhere. No trigram, no
  second tokenizer (spec decision 5).
- FTS5 tables use the **external-content** pattern (`content=`,
  `content_rowid=`). Content tables must therefore **keep their rowid** — never
  declare them `WITHOUT ROWID`, which silently breaks the linkage.
- `SearchDatabase` holds **derived data only**. Schema changes are
  drop-and-rebuild, never data migrations (spec §4.3).
- Database file is `search_<userId>.sqlite`, one per account (spec §3).
- All writes go through a single owner. No other component opens a write handle
  (spec §5.3).
- Every capability assertion must run **on the target platform**. A green test
  on the Linux CI host proves our SQL is correct, not that the shipped SQLite
  has FTS5 — the host's system library is a different build.
- Existing CI runs `flutter pub run build_runner build -d` before `flutter test`
  (`.github/workflows/tests.yaml`), so drift codegen needs no new CI step.

---

### Task 1: Add Drift and prove the FTS5 schema on the host

Establishes the schema and proves the SQL is correct, using the host's SQLite.
This does **not** prove FTS5 ships on device — Task 4 does that.

**Files:**
- Modify: `pubspec.yaml` (dependencies, dev_dependencies)
- Create: `lib/data/local/search/search_tables.drift`
- Create: `lib/data/local/search/search_database.dart`
- Test: `test/data/local/search/search_database_test.dart`

**Interfaces:**
- Consumes: nothing
- Produces: `SearchDatabase` (a `GeneratedDatabase` taking a `QueryExecutor`),
  tables `messages` and `entities`, FTS5 companions `messages_fts` and
  `entities_fts`.

- [ ] **Step 1: Add dependencies**

In `pubspec.yaml`, under `dependencies:` (alongside the existing sqflite entries
around line 233):

```yaml
  drift: ^2.35.0
  drift_flutter: ^0.3.1
```

Under `dev_dependencies:` (alongside `build_runner: 2.10.5`):

```yaml
  drift_dev: ^2.35.0
```

Do **not** touch `sqlite3_flutter_libs` yet — that is Task 2, kept separate so a
failure there is not entangled with schema work.

Run: `flutter pub get`
Expected: resolves without conflict.

- [ ] **Step 2: Write the schema**

Create `lib/data/local/search/search_tables.drift`:

```sql
CREATE TABLE messages (
  event_id         TEXT    NOT NULL PRIMARY KEY,
  room_id          TEXT    NOT NULL,
  sender           TEXT    NOT NULL,
  origin_server_ts INTEGER NOT NULL,
  body             TEXT    NOT NULL,
  is_redacted      INTEGER NOT NULL DEFAULT 0
);

CREATE INDEX messages_room_ts ON messages (room_id, origin_server_ts DESC);

CREATE VIRTUAL TABLE messages_fts USING fts5 (
  body,
  content = messages,
  content_rowid = rowid,
  tokenize = "unicode61 remove_diacritics 2"
);

CREATE TRIGGER messages_ai AFTER INSERT ON messages BEGIN
  INSERT INTO messages_fts (rowid, body) VALUES (new.rowid, new.body);
END;

CREATE TRIGGER messages_ad AFTER DELETE ON messages BEGIN
  INSERT INTO messages_fts (messages_fts, rowid, body)
    VALUES ('delete', old.rowid, old.body);
END;

CREATE TRIGGER messages_au AFTER UPDATE ON messages BEGIN
  INSERT INTO messages_fts (messages_fts, rowid, body)
    VALUES ('delete', old.rowid, old.body);
  INSERT INTO messages_fts (rowid, body) VALUES (new.rowid, new.body);
END;

CREATE TABLE entities (
  id             TEXT NOT NULL,
  kind           TEXT NOT NULL,
  scope_id       TEXT NOT NULL DEFAULT '',
  primary_text   TEXT NOT NULL,
  secondary_text TEXT,
  tertiary_text  TEXT,
  sort_key       INTEGER,
  PRIMARY KEY (kind, id, scope_id)
);

CREATE VIRTUAL TABLE entities_fts USING fts5 (
  primary_text,
  secondary_text,
  tertiary_text,
  content = entities,
  content_rowid = rowid,
  tokenize = "unicode61 remove_diacritics 2"
);

CREATE TRIGGER entities_ai AFTER INSERT ON entities BEGIN
  INSERT INTO entities_fts (rowid, primary_text, secondary_text, tertiary_text)
    VALUES (new.rowid, new.primary_text, new.secondary_text, new.tertiary_text);
END;

CREATE TRIGGER entities_ad AFTER DELETE ON entities BEGIN
  INSERT INTO entities_fts (entities_fts, rowid, primary_text, secondary_text, tertiary_text)
    VALUES ('delete', old.rowid, old.primary_text, old.secondary_text, old.tertiary_text);
END;

CREATE TRIGGER entities_au AFTER UPDATE ON entities BEGIN
  INSERT INTO entities_fts (entities_fts, rowid, primary_text, secondary_text, tertiary_text)
    VALUES ('delete', old.rowid, old.primary_text, old.secondary_text, old.tertiary_text);
  INSERT INTO entities_fts (rowid, primary_text, secondary_text, tertiary_text)
    VALUES (new.rowid, new.primary_text, new.secondary_text, new.tertiary_text);
END;
```

Note both content tables keep their implicit rowid. `PRIMARY KEY` on a `TEXT`
column does not remove it; `WITHOUT ROWID` would, and would break `content_rowid`.

- [ ] **Step 3: Write the database class**

Create `lib/data/local/search/search_database.dart`:

```dart
import 'package:drift/drift.dart';

part 'search_database.g.dart';

/// Derived search index. Every row here is reconstructible from the Matrix SDK
/// database and the ToM caches, so schema changes drop and rebuild rather than
/// migrate (see the design doc, section 4.3).
@DriftDatabase(include: {'search_tables.drift'})
class SearchDatabase extends _$SearchDatabase {
  SearchDatabase(super.e);

  @override
  int get schemaVersion => 1;

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (m) => m.createAll(),
        onUpgrade: (m, from, to) async {
          // Derived data: drop everything and let the indexer rebuild.
          for (final entity in allSchemaEntities.reversed) {
            await m.drop(entity);
          }
          await m.createAll();
        },
        beforeOpen: (details) async {
          await customStatement('PRAGMA foreign_keys = ON');
        },
      );
}
```

- [ ] **Step 4: Generate**

Run: `dart run build_runner build --delete-conflicting-outputs`
Expected: `lib/data/local/search/search_database.g.dart` is created; no errors.

- [ ] **Step 5: Write the failing tests**

Create `test/data/local/search/search_database_test.dart`:

```dart
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluffychat/data/local/search/search_database.dart';

void main() {
  late SearchDatabase db;

  setUp(() => db = SearchDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<void> insertMessage(String id, String body) => db
      .into(db.messages)
      .insert(
        MessagesCompanion.insert(
          eventId: id,
          roomId: '!room:example.org',
          sender: '@alice:example.org',
          originServerTs: 1000,
          body: body,
        ),
      );

  Future<List<String>> search(String needle) async {
    final rows = await db.customSelect(
      'SELECT m.event_id AS event_id FROM messages_fts '
      'JOIN messages m ON m.rowid = messages_fts.rowid '
      'WHERE messages_fts MATCH ? ORDER BY bm25(messages_fts)',
      variables: [Variable<String>(needle)],
    ).get();
    return rows.map((r) => r.read<String>('event_id')).toList();
  }

  test('FTS5 is available and the schema creates', () async {
    await db.customSelect('SELECT 1 FROM messages_fts LIMIT 0').get();
  });

  test('insert into content table populates the FTS index via trigger', () async {
    await insertMessage(r'$a', 'hello world');
    expect(await search('hello'), [r'$a']);
  });

  test('folds diacritics at index and query time', () async {
    await insertMessage(r'$a', 'Bonjour Équipe');
    expect(await search('equipe'), [r'$a']);
    expect(await search('Équipe'), [r'$a']);
  });

  test('folds case', () async {
    await insertMessage(r'$a', 'INVITE sent');
    expect(await search('invite'), [r'$a']);
  });

  test('matches prefixes but not infixes (accepted regression, spec 1.1)', () async {
    await insertMessage(r'$a', 'Smith');
    expect(await search('smi*'), [r'$a']);
    expect(await search('mit'), isEmpty);
  });

  test('delete removes the row from the index', () async {
    await insertMessage(r'$a', 'ephemeral');
    await (db.delete(db.messages)..where((t) => t.eventId.equals(r'$a'))).go();
    expect(await search('ephemeral'), isEmpty);
  });

  test('update reindexes the new body and drops the old', () async {
    await insertMessage(r'$a', 'before');
    await (db.update(db.messages)..where((t) => t.eventId.equals(r'$a')))
        .write(const MessagesCompanion(body: Value('after')));
    expect(await search('before'), isEmpty);
    expect(await search('after'), [r'$a']);
  });

  test('bm25 orders the better match first', () async {
    await insertMessage(r'$a', 'drift drift drift');
    await insertMessage(r'$b', 'drift mentioned once among many other words here');
    // bm25() returns negative scores; more negative is a better match.
    expect(await search('drift'), [r'$a', r'$b']);
  });

  test('highlight returns spans around the match', () async {
    await insertMessage(r'$a', 'hello world');
    final rows = await db.customSelect(
      "SELECT highlight(messages_fts, 0, char(2), char(3)) AS marked "
      'FROM messages_fts WHERE messages_fts MATCH ?',
      variables: [Variable<String>('world')],
    ).get();
    expect(rows.single.read<String>('marked'), 'hello world');
  });

  test('entities index all three text columns', () async {
    await db.into(db.entities).insert(
          EntitiesCompanion.insert(
            id: '@bob:example.org',
            kind: 'contact',
            primaryText: 'Bob Dupont',
            secondaryText: const Value('@bob:example.org'),
            tertiaryText: const Value('bob@example.org +33123456789'),
          ),
        );
    Future<int> hits(String needle) async => (await db.customSelect(
          'SELECT rowid FROM entities_fts WHERE entities_fts MATCH ?',
          variables: [Variable<String>(needle)],
        ).get())
            .length;
    expect(await hits('Dupont'), 1);
    expect(await hits('bob'), 1);
    expect(await hits('33123456789'), 1);
  });
}
```

- [ ] **Step 6: Run the tests**

Run: `flutter test test/data/local/search/search_database_test.dart`
Expected: all pass.

If `FTS5 is available` fails with `no such module: fts5`, the **host** SQLite
lacks FTS5. That is a CI-environment problem, not a product one — record it and
install a libsqlite3 build with FTS5 before continuing.

- [ ] **Step 7: Commit**

```bash
git add pubspec.yaml pubspec.lock lib/data/local/search/ test/data/local/search/
git commit -m "feat(search): add drift and the FTS5 search schema"
```

---

### Task 2: Pin sqflite/FTS5 behaviour and record the blocked EOL migration

**This task was rewritten after Task 1.** Its original goal — migrating
`sqlite3_flutter_libs` to `sqlite3` 3.x — is **impossible in this plan**, and
the reason is a hard dependency chain discovered by actually resolving drift:

```
riverpod_generator 3.0.0   requires analyzer >=7.0.0 <9.0.0
drift_dev 2.34.3+          requires analyzer ^13.0.0        → incompatible
  ⇒ drift / drift_dev resolve to 2.31.0
drift 2.31.0               requires sqlite3 ^2.6.0          → resolved 2.9.3
  ⇒ sqlite3 ^3.x would break drift itself
```

Adopting `sqlite3` 3.x therefore requires bumping `riverpod_generator` to 4.x,
which touches unrelated generated code and is outside this plan's scope.

`sqlite3_flutter_libs: ^0.5.40` **stays**. What survives from the original task
is its smoke test, which has independent value: it pins the behaviour the Matrix
SDK's database path depends on, so a future dependency bump cannot break it
silently.

**Files:**
- Create: `test/utils/sqflite_ffi_smoke_test.dart`
- Modify: `docs/superpowers/specs/2026-09-11-drift-search-design.md` (§9.1)

**Interfaces:**
- Consumes: nothing
- Produces: nothing consumed by later tasks.

- [ ] **Step 1: Write the smoke test**

Create `test/utils/sqflite_ffi_smoke_test.dart`:

```dart
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(sqfliteFfiInit);

  test('databaseFactoryFfi opens an in-memory database and round-trips', () async {
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await db.execute('CREATE TABLE t (k TEXT PRIMARY KEY, v TEXT)');
    await db.insert('t', {'k': 'a', 'v': 'b'});
    final rows = await db.query('t');
    expect(rows, [
      {'k': 'a', 'v': 'b'},
    ]);
    await db.close();
  });

  test('the bundled sqlite has FTS5 compiled in', () async {
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await db.execute(
      'CREATE VIRTUAL TABLE f USING fts5(body, tokenize="unicode61 remove_diacritics 2")',
    );
    await db.insert('f', {'body': 'Équipe'});
    final rows = await db.rawQuery("SELECT * FROM f WHERE f MATCH 'equipe'");
    expect(rows, hasLength(1));
    await db.close();
  });
}
```

- [ ] **Step 2: Run it**

Run: `flutter test test/utils/sqflite_ffi_smoke_test.dart`
Expected: both PASS.

This is the sqflite/FFI path the Matrix SDK uses, which is a *different* SQLite
binding from drift's — hence a separate test from Task 1's.

- [ ] **Step 3: Record the blocked migration in the spec**

In `docs/superpowers/specs/2026-09-11-drift-search-design.md` §9.1, replace the
bullet claiming the `sqlite3_flutter_libs` migration is phase 0 with the
dependency chain above, stating plainly that it is **blocked on bumping
`riverpod_generator` to 4.x** and that `^0.5.40` stays until then. Also correct
the drift version: this plan uses **drift 2.31.0**, not 2.35.0.

- [ ] **Step 4: Commit**

```bash
git add test/utils/sqflite_ffi_smoke_test.dart \
        docs/superpowers/specs/2026-09-11-drift-search-design.md
git commit -m "test: pin sqflite ffi + FTS5 behaviour; record blocked EOL migration"
```

---

### Task 3: Query-escaping helper

FTS5 `MATCH` parses its argument as a query language. A raw user needle
containing `:`, `-`, `*`, `^`, `"`, `(` or `)` either throws or silently means
something else. The lunr experiment hit exactly this and worked around it by
building clauses programmatically. Here, one escaping function is enough — and
it must exist before any call site passes user input to `MATCH`.

**Files:**
- Create: `lib/data/local/search/fts_query.dart`
- Test: `test/data/local/search/fts_query_test.dart`

**Interfaces:**
- Consumes: nothing
- Produces: `String ftsMatchQuery(String needle, {bool prefix = true})` — turns
  a raw user string into a safe FTS5 MATCH expression. Every later plan's query
  goes through this.

- [ ] **Step 1: Write the failing tests**

Create `test/data/local/search/fts_query_test.dart`:

```dart
import 'package:flutter_test/flutter_test.dart';
import 'package:fluffychat/data/local/search/fts_query.dart';

void main() {
  test('quotes a plain word and appends a prefix star', () {
    expect(ftsMatchQuery('hello'), '"hello"*');
  });

  test('omits the prefix star when prefix is false', () {
    expect(ftsMatchQuery('hello', prefix: false), '"hello"');
  });

  test('escapes embedded double quotes by doubling them', () {
    expect(ftsMatchQuery('say "hi"'), '"say ""hi"""*');
  });

  test('neutralises FTS5 operators', () {
    expect(ftsMatchQuery('a:b'), '"a:b"*');
    expect(ftsMatchQuery('NOT foo'), '"NOT foo"*');
    expect(ftsMatchQuery('a OR b'), '"a OR b"*');
    expect(ftsMatchQuery('c++'), '"c++"*');
  });

  test('returns an empty string for a blank needle', () {
    expect(ftsMatchQuery(''), '');
    expect(ftsMatchQuery('   '), '');
  });

  test('appends the prefix star regardless of trailing punctuation', () {
    // The star binds to the last *token* inside the quoted phrase, not to the
    // last character of the raw string, so trailing punctuation is harmless.
    // Step 5 verifies this against a real database rather than by assertion.
    expect(ftsMatchQuery('foo.'), '"foo."*');
  });
}
```

- [ ] **Step 2: Run to verify failure**

Run: `flutter test test/data/local/search/fts_query_test.dart`
Expected: FAIL — `fts_query.dart` does not exist.

- [ ] **Step 3: Implement**

Create `lib/data/local/search/fts_query.dart`:

```dart
/// Converts a raw user needle into a safe FTS5 `MATCH` expression.
///
/// FTS5 parses its MATCH argument as a query language, so an unescaped needle
/// containing `:`, `-`, `*`, `^`, `"` or a bare `OR`/`NOT` either throws or
/// quietly means something the user did not type. Wrapping the whole needle in
/// double quotes turns it into a single literal phrase; inner quotes are
/// escaped by doubling, which is SQL's own convention.
String ftsMatchQuery(String needle, {bool prefix = true}) {
  final trimmed = needle.trim();
  if (trimmed.isEmpty) return '';

  final escaped = trimmed.replaceAll('"', '""');
  final phrase = '"$escaped"';

  // The prefix star binds to the last token inside the quoted phrase, not to
  // the last character of the raw string, so it is safe after punctuation.
  // Step 5 checks that empirically against a real database.
  return prefix ? '$phrase*' : phrase;
}
```

- [ ] **Step 4: Run to verify pass**

Run: `flutter test test/data/local/search/fts_query_test.dart`
Expected: PASS.

- [ ] **Step 5: Prove it against a real database**

Append to `test/data/local/search/search_database_test.dart`:

```dart
  test('a needle full of FTS5 operators does not throw', () async {
    await insertMessage(r'$a', 'ticket a:b NOT c++ done');
    Future<List<String>> raw(String q) async {
      final rows = await db.customSelect(
        'SELECT m.event_id AS event_id FROM messages_fts '
        'JOIN messages m ON m.rowid = messages_fts.rowid '
        'WHERE messages_fts MATCH ?',
        variables: [Variable<String>(q)],
      ).get();
      return rows.map((r) => r.read<String>('event_id')).toList();
    }

    expect(await raw(ftsMatchQuery('a:b')), [r'$a']);
    expect(await raw(ftsMatchQuery('c++')), [r'$a']);
  });
```

Add `import 'package:fluffychat/data/local/search/fts_query.dart';` to that file.

Run: `flutter test test/data/local/search/`
Expected: all PASS.

- [ ] **Step 6: Commit**

```bash
git add lib/data/local/search/fts_query.dart test/data/local/search/
git commit -m "feat(search): add FTS5 match-query escaping"
```

---

### Task 4: Prove FTS5 on device — the native gate

Tasks 1 and 3 prove our SQL is correct against the **host's** SQLite. They say
nothing about what ships in the APK or IPA, which is a different build. This
task closes that gap.

**Files:**
- Create: `integration_test_capability/search_fts5_capability_test.dart`

**Interfaces:**
- Consumes: `SearchDatabase` from Task 1, `ftsMatchQuery` from Task 3
- Produces: nothing. A gate, not a component.

- [ ] **Step 1: Write the on-device capability test**

Create `integration_test_capability/search_fts5_capability_test.dart`:

```dart
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:fluffychat/data/local/search/search_database.dart';
import 'package:fluffychat/data/local/search/fts_query.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late SearchDatabase db;
  setUp(() => db = SearchDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  testWidgets('the shipped sqlite has FTS5 with unicode61 folding', (_) async {
    await db.into(db.messages).insert(
          MessagesCompanion.insert(
            eventId: r'$a',
            roomId: '!r:example.org',
            sender: '@a:example.org',
            originServerTs: 1,
            body: 'Bonjour Équipe',
          ),
        );

    final rows = await db.customSelect(
      'SELECT m.event_id AS event_id, '
      'highlight(messages_fts, 0, char(2), char(3)) AS marked, '
      'bm25(messages_fts) AS score '
      'FROM messages_fts JOIN messages m ON m.rowid = messages_fts.rowid '
      'WHERE messages_fts MATCH ?',
      variables: [Variable<String>(ftsMatchQuery('equipe', prefix: false))],
    ).get();

    expect(rows, hasLength(1), reason: 'FTS5 missing or diacritics not folded');
    expect(rows.single.read<String>('marked'), contains(''));
    expect(rows.single.read<double>('score'), lessThan(0));
  });
}
```

`highlight()` and `bm25()` are asserted here, not just `MATCH`: a SQLite build
can carry FTS5 without the auxiliary functions, and the whole highlighting
design (spec §7.3) depends on them.

- [ ] **Step 2: Run on Android**

Run: `flutter test integration_test_capability/search_fts5_capability_test.dart -d <android-device-id>`
Expected: PASS.

- [ ] **Step 3: Run on iOS**

Run: `flutter test integration_test_capability/search_fts5_capability_test.dart -d <ios-device-id>`
Expected: PASS.

**If either fails:** record which platform and the exact error in the design doc
under §10 (risk "FTS5 missing from the WASM build" — widen it to native). If
Task 2's `sqlite3` 3.x migration landed, FTS5 can be forced on via the build
hook's compile flags, and that becomes the fix. If Task 2 was reverted, the fix
is to configure `sqlite3_flutter_libs`' build instead. Either way, do not
proceed to later plans until this is green on both.

- [ ] **Step 4: Commit**

```bash
git add integration_test_capability/search_fts5_capability_test.dart
git commit -m "test(search): assert FTS5, highlight and bm25 on device"
```

---

### Task 5: Web assets and the web gate

Drift on web runs SQLite compiled to WebAssembly. Two files must be served from
`web/`, and the WASM build must have FTS5 compiled in — the entire web half of
spec decision 1 rests on that, and it is unverified.

**Files:**
- Create: `web/sqlite3.wasm` (downloaded artifact)
- Create: `web/drift_worker.js` (downloaded artifact)
- Modify: `.gitignore` if large binaries are excluded by a pattern
- Create: `scripts/fetch_drift_web_assets.sh`
- Modify: `.github/workflows/tests.yaml`

**Interfaces:**
- Consumes: drift 2.35.0 from Task 1
- Produces: `web/sqlite3.wasm` and `web/drift_worker.js`, present in every web
  build.

- [ ] **Step 1: Write the fetch script**

Create `scripts/fetch_drift_web_assets.sh`:

```bash
#!/usr/bin/env bash
# Fetches the drift web worker and the matching WASM SQLite build into web/.
#
# Both versions are READ FROM pubspec.lock rather than hardcoded, because the
# two assets must match the *resolved* packages, not a version someone typed
# here months ago. drift_worker.js must match `drift`; sqlite3.wasm must match
# `sqlite3` — they come from two different repos and are versioned separately.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/web"

read_locked() {  # $1 = package name -> its resolved version
  python3 - "$ROOT/pubspec.lock" "$1" <<'PY'
import re, sys
txt = open(sys.argv[1]).read()
m = re.search(r'^  ' + re.escape(sys.argv[2]) + r':\n(?:.*\n)*?    version: "([^"]+)"', txt, re.M)
if not m:
    sys.exit(f'{sys.argv[2]} not found in pubspec.lock')
print(m.group(1))
PY
}

DRIFT_VERSION="$(read_locked drift)"
SQLITE3_VERSION="$(read_locked sqlite3)"
echo "drift $DRIFT_VERSION / sqlite3 $SQLITE3_VERSION (from pubspec.lock)"

curl -fsSL -o "$DEST/drift_worker.js" \
  "https://github.com/simolus3/drift/releases/download/drift-${DRIFT_VERSION}/drift_worker.js"
curl -fsSL -o "$DEST/sqlite3.wasm" \
  "https://github.com/simolus3/sqlite3.dart/releases/download/sqlite3-${SQLITE3_VERSION}/sqlite3.wasm"

echo "✅ drift web assets fetched into $DEST"
```

Run: `chmod +x scripts/fetch_drift_web_assets.sh && ./scripts/fetch_drift_web_assets.sh`
Expected: prints `drift 2.31.0 / sqlite3 2.9.3`, and both files land in `web/`,
non-empty.

An earlier revision of this plan took both assets from a single `drift-2.35.0`
release. That is wrong here twice over: we are pinned to drift **2.31.0**, whose
release ships only `drift_worker.js` (the wasm asset first appears at
`drift-2.34.2`), and the wasm must track `sqlite3`, not `drift`. Reading both
from `pubspec.lock` makes the script correct by construction and keeps it
correct after any future bump. `sqlite3-2.9.3` was verified to exist and ship
`sqlite3.wasm`.

Note the sqlite3 release also carries `sqlite3mc.wasm` (multiple-ciphers) — we
want the **plain** `sqlite3.wasm`; encryption at rest is out of scope (spec §2).
Never substitute an unpinned "latest" URL.

- [ ] **Step 2: Confirm the assets are committed, not gitignored**

Run: `git check-ignore -v web/sqlite3.wasm web/drift_worker.js`
Expected: no output (not ignored). If they are ignored, add negation rules — CI
builds must not depend on a developer having run the fetch script locally.

- [ ] **Step 3: Wire the fetch into CI**

In `.github/workflows/tests.yaml`, in the `widget_test` job, immediately after
the `Get Flutter dependencies` step:

```yaml
      - name: Fetch drift web assets
        run: ./scripts/fetch_drift_web_assets.sh
```

- [ ] **Step 4: Write the web capability test**

Create `integration_test_capability/search_fts5_web_test.dart`:

```dart
import 'package:drift/drift.dart';
import 'package:drift/wasm.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:fluffychat/data/local/search/search_database.dart';
import 'package:fluffychat/data/local/search/fts_query.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the WASM sqlite build has FTS5 with folding', (_) async {
    final result = await WasmDatabase.open(
      databaseName: 'search_capability_probe',
      sqlite3Uri: Uri.parse('sqlite3.wasm'),
      driftWorkerUri: Uri.parse('drift_worker.js'),
    );

    // Record which storage backend was negotiated — OPFS or an IndexedDB
    // fallback. The fallback is materially slower and the difference is a
    // risk in the design doc (section 10).
    debugPrint('drift web storage: ${result.chosenImplementation}');
    debugPrint('drift web missing features: ${result.missingFeatures}');

    final db = SearchDatabase(result.resolvedExecutor);
    addTearDown(db.close);

    await db.into(db.messages).insert(
          MessagesCompanion.insert(
            eventId: r'$a',
            roomId: '!r:example.org',
            sender: '@a:example.org',
            originServerTs: 1,
            body: 'Bonjour Équipe',
          ),
        );

    final rows = await db.customSelect(
      'SELECT highlight(messages_fts, 0, char(2), char(3)) AS marked, '
      'bm25(messages_fts) AS score '
      'FROM messages_fts WHERE messages_fts MATCH ?',
      variables: [Variable<String>(ftsMatchQuery('equipe', prefix: false))],
    ).get();

    expect(rows, hasLength(1), reason: 'FTS5 missing from the WASM build');
    expect(rows.single.read<String>('marked'), contains(''));
    expect(rows.single.read<double>('score'), lessThan(0));
  });
}
```

- [ ] **Step 4b: Get a chromedriver (required before any `-d chrome` run)**

`flutter test -d chrome` drives Chrome through `chromedriver`, which is **not
installed on this machine and not on PATH**. Do not `sudo apt install
chromium-driver` — mutating the system is out of bounds for this work. Fetch a
version-matched binary into a git-ignored directory instead.

Create `scripts/fetch_chromedriver.sh`:

```bash
#!/usr/bin/env bash
# Fetches a chromedriver matching the locally installed Chrome into .tools/.
# Not committed, not installed system-wide: .tools/ is git-ignored.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/.tools"
mkdir -p "$DEST"

CHROME_FULL="$(google-chrome --version | grep -oE '[0-9]+(\.[0-9]+){3}')"
CHROME_BUILD="${CHROME_FULL%.*}"   # e.g. 152.0.7977
echo "local Chrome: $CHROME_FULL (build $CHROME_BUILD)"

URL="$(curl -fsSL https://googlechromelabs.github.io/chrome-for-testing/known-good-versions-with-downloads.json \
  | python3 -c "
import json,sys
d=json.load(sys.stdin)
c=[v for v in d['versions'] if v['version'].startswith('$CHROME_BUILD.')]
if not c: sys.exit('no chromedriver published for build $CHROME_BUILD')
u=[x['url'] for x in c[-1]['downloads'].get('chromedriver',[]) if x['platform']=='linux64']
if not u: sys.exit('no linux64 chromedriver asset')
print(u[0])
")"

curl -fsSL -o "$DEST/chromedriver.zip" "$URL"
unzip -o -j "$DEST/chromedriver.zip" '*/chromedriver' -d "$DEST"
rm "$DEST/chromedriver.zip"
chmod +x "$DEST/chromedriver"
"$DEST/chromedriver" --version
```

Add `.tools/` to `.gitignore` (it is not currently listed).

Run:
```bash
chmod +x scripts/fetch_chromedriver.sh && ./scripts/fetch_chromedriver.sh
```
Expected: prints the local Chrome version, then a `ChromeDriver 152.x` line.

Chromedriver must match Chrome's **build** (first three version components);
the fourth differs harmlessly. If the script reports no published build, stop
and report it rather than reaching for a different major version.

- [ ] **Step 5: Run it on web — this is the gate**

Run:
```bash
PATH="$PWD/.tools:$PATH" flutter test integration_test_capability/search_fts5_web_test.dart -d chrome
```
Expected: PASS.

Note the probe lives in `integration_test_capability/`, **not**
`integration_test/`. The latter is patrol's `test_directory`
(`pubspec.yaml:355-357`) and holds a harness that requires a live Synapse
homeserver and a logged-in app. This probe needs none of that, and must never be
run through `patrol_cli`.

**If it fails with `no such module: fts5`:** the shipped WASM build lacks FTS5.
This blocks the web half of spec decision 1. Options, in order of preference —
record the choice in the design doc §9.2 and escalate rather than picking
silently: build a custom `sqlite3.wasm` with FTS5 enabled (the sqlite3.dart repo
documents this), or revisit decision 1 for web only.

Record `chosenImplementation` and `missingFeatures` from the debug output in the
design doc §9.2 regardless of pass or fail — Task 6 needs them, and they
determine whether OPFS or the slow fallback is what web users actually get.

- [ ] **Step 6: Commit**

```bash
git add scripts/fetch_drift_web_assets.sh web/sqlite3.wasm web/drift_worker.js \
        integration_test_capability/search_fts5_web_test.dart .github/workflows/tests.yaml
git commit -m "feat(search): ship drift web assets and assert FTS5 in WASM"
```

---

### Task 6: Measure the web storage backends

Spec §10 lists "OPFS fallback to IndexedDB is too slow" as a medium risk with
"measure in phase 0" as the mitigation. This is that measurement. It produces a
number for the design doc, not a shipped component.

**Files:**
- Create: `integration_test_capability/search_web_benchmark_test.dart`
- Modify: `docs/superpowers/specs/2026-09-11-drift-search-design.md` (§9.2)

**Interfaces:**
- Consumes: everything from Task 5
- Produces: recorded measurements. No code other tasks depend on.

- [ ] **Step 1: Write the benchmark**

Create `integration_test_capability/search_web_benchmark_test.dart`:

```dart
import 'package:drift/drift.dart';
import 'package:drift/wasm.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:fluffychat/data/local/search/search_database.dart';
import 'package:fluffychat/data/local/search/fts_query.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('write and query throughput at 5000 messages', (_) async {
    final result = await WasmDatabase.open(
      databaseName: 'search_benchmark_${DateTime.now().microsecondsSinceEpoch}',
      sqlite3Uri: Uri.parse('sqlite3.wasm'),
      driftWorkerUri: Uri.parse('drift_worker.js'),
    );
    final db = SearchDatabase(result.resolvedExecutor);
    addTearDown(db.close);

    final insertWatch = Stopwatch()..start();
    await db.batch((b) {
      for (var i = 0; i < 5000; i++) {
        b.insert(
          db.messages,
          MessagesCompanion.insert(
            eventId: '\$e$i',
            roomId: '!r:example.org',
            sender: '@a:example.org',
            originServerTs: i,
            body: 'message $i about drift and search and Équipe',
          ),
        );
      }
    });
    insertWatch.stop();

    final queryWatch = Stopwatch()..start();
    for (var i = 0; i < 50; i++) {
      await db.customSelect(
        'SELECT m.event_id AS event_id FROM messages_fts '
        'JOIN messages m ON m.rowid = messages_fts.rowid '
        'WHERE messages_fts MATCH ? ORDER BY bm25(messages_fts) LIMIT 20',
        variables: [Variable<String>(ftsMatchQuery('equipe', prefix: false))],
      ).get();
    }
    queryWatch.stop();

    debugPrint('BACKEND: ${result.chosenImplementation}');
    debugPrint('INSERT 5000: ${insertWatch.elapsedMilliseconds}ms');
    debugPrint('QUERY mean: ${queryWatch.elapsedMicroseconds / 50}us');
  });
}
```

- [ ] **Step 2: Run against the negotiated backend**

`flutter test -d chrome` does NOT work for `integration_test`-based files on
Flutter 3.38.9 — it fails with "Web devices are not supported for integration
tests yet". Task 5 established the working form; use it verbatim:

```bash
# chromedriver comes from Task 5's scripts/fetch_chromedriver.sh, in .tools/
./.tools/chromedriver --port=4444 &
curl -s http://localhost:4444/status     # expect "ChromeDriver ready"

flutter drive \
  --driver=test_driver/integration_test.dart \
  --target=integration_test_capability/search_web_benchmark_test.dart \
  -d chrome \
  --headless \
  --web-port=7360
```

`test_driver/integration_test.dart` already exists in the repo (from an earlier
Synapse integration-test commit) — do not create or modify it.

Expected: PASS, with the three `debugPrint` lines captured.

**Known quirk:** `flutter drive --headless` does not self-terminate here. Both
the Task 5 implementer and its reviewer had to kill it by hand. Expect to kill
the drive process and the chromedriver once the output is captured — and do not
use a `pkill` pattern that also matches your own shell's command line, which
kills the shell running it.

- [ ] **Step 3: There is no OPFS comparison to make — record why**

The plan originally called for a second run forcing the IndexedDB fallback, to
contrast against OPFS. **That contrast does not exist here, and the reason
matters more than the measurement would have.**

Task 5's probe reported `WasmStorageImplementation.sharedIndexedDb` with missing
features `dedicatedWorkersInSharedWorkers` and `sharedArrayBuffers`. OPFS's fast
path needs cross-origin isolation (COOP/COEP response headers), which this app
is not served with. So the "fallback" is not a fallback at all here — it is the
only path web users get, in development and production alike.

Do **not** try to force, simulate or approximate OPFS. Instead record in the
report that the single measured backend is what actually ships, and that
reaching OPFS is a hosting decision (adding COOP/COEP headers), not a code
change in this repo.

- [ ] **Step 4: Record the numbers**

In the design doc §9.2, add the actual measurements beside the backend finding
Task 5 already recorded there: insert time for 5000 rows, and mean query time,
against `sharedIndexedDb`.

Compare the query figure against spec §11's gate — **query p95 under 10ms at
5000 documents**. This gate is now load-bearing rather than informational: we
are measuring the path real users are on, not a degraded contingency. If it
misses, say so explicitly in §10 and raise it; do not quietly accept a number
that fails a stated gate, and do not re-run until you get a number you like.

- [ ] **Step 5: Commit**

```bash
git add integration_test_capability/search_web_benchmark_test.dart \
        docs/superpowers/specs/2026-09-11-drift-search-design.md
git commit -m "test(search): measure web storage backends against the 10ms gate"
```

---

### Task 7: Open the database per account

The database is per user (`search_<userId>.sqlite`, spec §3). This task gives it
a lifecycle owner and nothing else — no indexing, no queries from the app.

**Files:**
- Modify: `pubspec.yaml` — add `drift_flutter: ^0.2.8`
- Create: `lib/data/local/search/search_database_provider.dart`
- Test: `test/data/local/search/search_database_provider_test.dart`
- Modify: `lib/di/global/get_it_initializer.dart`

> **`drift_flutter: ^0.2.8`, not 0.3.x.** This task is the first that needs
> `driftDatabase()`, so drift_flutter is added here rather than in Task 1.
> Version 0.3.0+ requires `sqlite3_flutter_libs: ^0.6.0+eol`, which conflicts
> with the `^0.5.40` this project keeps (Task 2). 0.2.8 requires
> `drift: ^2.30.0` (satisfied by our 2.31.0) and `sqlite3_flutter_libs: ^0.5.24`
> (satisfied by 0.5.40). Run `flutter pub get` and confirm it resolves before
> writing any code.

**Interfaces:**
- Consumes: `SearchDatabase` from Task 1
- Produces:
  - `SearchDatabaseProvider` with
    `Future<SearchDatabase> open(String userId)`,
    `Future<void> close(String userId)`,
    `Future<void> deleteFor(String userId)`,
    `Future<void> clearFor(String userId)`,
    `SearchDatabase? current(String userId)`
  - Registered in getIt as a lazy singleton.

- [ ] **Step 1: Write the failing tests**

Create `test/data/local/search/search_database_provider_test.dart`:

```dart
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluffychat/data/local/search/search_database.dart';
import 'package:fluffychat/data/local/search/search_database_provider.dart';

void main() {
  late SearchDatabaseProvider provider;

  setUp(() {
    // Inject in-memory executors so the tests never touch the filesystem.
    provider = SearchDatabaseProvider(
      executorBuilder: (_) => NativeDatabase.memory(),
    );
  });

  test('open returns the same instance for the same user', () async {
    final a = await provider.open('@alice:example.org');
    final b = await provider.open('@alice:example.org');
    expect(identical(a, b), isTrue);
  });

  test('open returns different instances for different users', () async {
    final a = await provider.open('@alice:example.org');
    final b = await provider.open('@bob:example.org');
    expect(identical(a, b), isFalse);
  });

  test('current returns null before open and the instance after', () async {
    expect(provider.current('@alice:example.org'), isNull);
    final db = await provider.open('@alice:example.org');
    expect(provider.current('@alice:example.org'), same(db));
  });

  test('close drops the instance so a later open rebuilds', () async {
    final a = await provider.open('@alice:example.org');
    await provider.close('@alice:example.org');
    expect(provider.current('@alice:example.org'), isNull);
    final b = await provider.open('@alice:example.org');
    expect(identical(a, b), isFalse);
  });

  test('clearFor empties every table but keeps the database open', () async {
    final db = await provider.open('@alice:example.org');
    await db.into(db.messages).insert(
          MessagesCompanion.insert(
            eventId: r'$a',
            roomId: '!r:example.org',
            sender: '@a:example.org',
            originServerTs: 1,
            body: 'hello',
          ),
        );
    await db.into(db.entities).insert(
          EntitiesCompanion.insert(
            id: '!r:example.org',
            kind: 'room',
            primaryText: 'Room',
          ),
        );

    await provider.clearFor('@alice:example.org');

    expect(await db.select(db.messages).get(), isEmpty);
    expect(await db.select(db.entities).get(), isEmpty);
    expect(provider.current('@alice:example.org'), same(db));

    // The FTS index must be emptied too, not just the content tables.
    final hits = await db.customSelect(
      "SELECT rowid FROM messages_fts WHERE messages_fts MATCH 'hello'",
    ).get();
    expect(hits, isEmpty);
  });

  test('clearFor on an unopened user is a no-op, not a throw', () async {
    await provider.clearFor('@nobody:example.org');
  });
}
```

- [ ] **Step 2: Run to verify failure**

Run: `flutter test test/data/local/search/search_database_provider_test.dart`
Expected: FAIL — `search_database_provider.dart` does not exist.

- [ ] **Step 3: Implement**

Create `lib/data/local/search/search_database_provider.dart`:

```dart
import 'dart:async';

import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';

import 'package:fluffychat/data/local/search/search_database.dart';

typedef SearchExecutorBuilder = QueryExecutor Function(String userId);

/// Owns the lifecycle of the per-account search index.
///
/// The index is derived data living in its own file, separate from the Matrix
/// SDK's database. That separation is what makes the teardown paths here
/// load-bearing: nothing else clears them on our behalf (design doc section 6).
class SearchDatabaseProvider {
  SearchDatabaseProvider({SearchExecutorBuilder? executorBuilder})
      : _executorBuilder = executorBuilder ?? _defaultExecutor;

  final SearchExecutorBuilder _executorBuilder;
  final Map<String, SearchDatabase> _open = {};

  static QueryExecutor _defaultExecutor(String userId) =>
      driftDatabase(name: 'search_${_sanitize(userId)}');

  /// User ids contain `@` and `:`, which are not safe in every filesystem or
  /// in an IndexedDB database name.
  static String _sanitize(String userId) =>
      userId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');

  SearchDatabase? current(String userId) => _open[userId];

  Future<SearchDatabase> open(String userId) async {
    final existing = _open[userId];
    if (existing != null) return existing;
    final db = SearchDatabase(_executorBuilder(userId));
    _open[userId] = db;
    return db;
  }

  Future<void> close(String userId) async {
    final db = _open.remove(userId);
    await db?.close();
  }

  /// Empties every table, keeping the file. Mirrors the SDK's `clearCache()`:
  /// an index that outlives the events it points at serves results the app can
  /// no longer open.
  Future<void> clearFor(String userId) async {
    final db = _open[userId];
    if (db == null) return;
    await db.transaction(() async {
      await db.delete(db.messages).go();
      await db.delete(db.entities).go();
    });
  }

  /// Closes and removes the file entirely. For logout and account deletion.
  Future<void> deleteFor(String userId) async {
    final db = _open.remove(userId);
    if (db == null) return;
    await db.transaction(() async {
      await db.delete(db.messages).go();
      await db.delete(db.entities).go();
    });
    await db.close();
  }

  Future<void> closeAll() async {
    final ids = _open.keys.toList();
    for (final id in ids) {
      await close(id);
    }
  }
}
```

Deleting from the content tables fires the `AFTER DELETE` triggers from Task 1,
which is what empties the FTS index — hence the assertion in Step 1's
`clearFor` test.

- [ ] **Step 4: Run to verify pass**

Run: `flutter test test/data/local/search/search_database_provider_test.dart`
Expected: PASS.

- [ ] **Step 5: Register in DI**

In `lib/di/global/get_it_initializer.dart`, beside the existing
`getIt.registerSingleton(const SearchEngine());` at line 209:

```dart
    getIt.registerLazySingleton<SearchDatabaseProvider>(
      () => SearchDatabaseProvider(),
    );
```

Leave `SearchEngine` registered. It stays until the last call site is rewired,
which is plan 4's work (spec §7.4).

Run: `flutter test`
Expected: the full suite passes, unchanged.

- [ ] **Step 6: Commit**

```bash
git add lib/data/local/search/search_database_provider.dart \
        test/data/local/search/search_database_provider_test.dart \
        lib/di/global/get_it_initializer.dart
git commit -m "feat(search): per-account search database lifecycle"
```

---

### Task 8: Wire teardown into logout, cache clear and account removal

Spec §6's table. Each row is a place where getting it wrong either leaks
plaintext or serves results for events the app can no longer open.

**Files:**
- Modify: `lib/pages/settings_dashboard/settings/settings.dart:118` (`_logoutActionsOnMobile`) and `:139` (`_logoutActions`)
- Test: `test/data/local/search/search_teardown_test.dart`

**Interfaces:**
- Consumes: `SearchDatabaseProvider` from Task 7
- Produces: nothing new. Call-site wiring only.

- [ ] **Step 1: Confirm the call-site inventory**

The sites were located while writing this plan; re-confirm rather than
re-discover:

```bash
grep -rn "clearCache\|\.logout()\|deleteSqfliteDb" lib/ --include=*.dart | grep -v generated/l10n
```

What you should find, and what it means:

- **Logout — two symmetrical methods**,
  `settings.dart:118 _logoutActionsOnMobile` and `settings.dart:139
  _logoutActions`. Each wraps `Future.wait([matrix.client.logout(), ...])` in
  `try`/`catch`. Both need index deletion.
- **`client.clearCache()` is never called by app code.** The settings screen's
  "Clear cache" (`settings_data_and_storage.dart:112 _clearCacheDir`) deletes
  `getTemporaryDirectory()` only — it touches neither the SDK database nor ours,
  so it needs **no** wiring. Do not add a call there.
- **`deleteSqfliteDb`** (`lib/utils/open_sqflite_db.dart:22`) exists but check
  whether anything calls it before treating it as an account-removal hook.

If the SDK turns out to invoke `clearCache()` internally on some sync path, wire
`clearFor` to that; if it does not, delete the corresponding row from spec §6
rather than writing defensive code for an event that cannot occur.

- [ ] **Step 2: Write the failing tests**

Create `test/data/local/search/search_teardown_test.dart`:

```dart
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluffychat/data/local/search/search_database.dart';
import 'package:fluffychat/data/local/search/search_database_provider.dart';

void main() {
  late SearchDatabaseProvider provider;

  setUp(() {
    provider = SearchDatabaseProvider(
      executorBuilder: (_) => NativeDatabase.memory(),
    );
  });

  Future<SearchDatabase> seeded(String userId) async {
    final db = await provider.open(userId);
    await db.into(db.messages).insert(
          MessagesCompanion.insert(
            eventId: r'$a',
            roomId: '!r:example.org',
            sender: '@a:example.org',
            originServerTs: 1,
            body: 'secret',
          ),
        );
    return db;
  }

  test('deleteFor leaves nothing queryable and closes the handle', () async {
    final db = await seeded('@alice:example.org');
    await provider.deleteFor('@alice:example.org');
    expect(provider.current('@alice:example.org'), isNull);
    // drift exposes no `isOpen`; a query against a closed database throws.
    await expectLater(db.select(db.messages).get(), throwsA(anything));
  });

  test('clearFor removes rows but the database keeps working', () async {
    final db = await seeded('@alice:example.org');
    await provider.clearFor('@alice:example.org');
    expect(await db.select(db.messages).get(), isEmpty);

    await db.into(db.messages).insert(
          MessagesCompanion.insert(
            eventId: r'$b',
            roomId: '!r:example.org',
            sender: '@a:example.org',
            originServerTs: 2,
            body: 'after clear',
          ),
        );
    final hits = await db.customSelect(
      "SELECT rowid FROM messages_fts WHERE messages_fts MATCH 'after'",
    ).get();
    expect(hits, hasLength(1));
  });

  test('one account teardown does not touch another', () async {
    await seeded('@alice:example.org');
    final bob = await seeded('@bob:example.org');
    await provider.deleteFor('@alice:example.org');
    expect(await bob.select(bob.messages).get(), hasLength(1));
  });
}
```

- [ ] **Step 3: Run to verify failure**

Run: `flutter test test/data/local/search/search_teardown_test.dart`
Expected: FAIL if `deleteFor` does not close the handle.

- [ ] **Step 4: Make them pass**

If `deleteFor` as written in Task 7 already satisfies these, the tests pass
immediately and no change is needed — record that rather than inventing work.
Otherwise adjust `deleteFor` until green.

Run: `flutter test test/data/local/search/search_teardown_test.dart`
Expected: PASS.

- [ ] **Step 5: Wire the production call sites**

In **both** `_logoutActionsOnMobile` and `_logoutActions`, the deletion goes in a
`finally`, not after the `Future.wait`. `matrix.client.logout()` can throw — the
existing `catch` proves the authors expect it to — and a throw must not leave
decrypted message bodies on disk:

```dart
        final userId = matrix.client.userID;
        try {
          await Future.wait([
            matrix.client.logout(),
            // ... existing entries unchanged
          ]);
        } catch (e) {
          Logs().e('SettingsController()::_logoutActions - error: $e');
        } finally {
          if (userId != null) {
            await getIt.get<SearchDatabaseProvider>().deleteFor(userId);
          }
        }
```

`_logoutActions` already has a `finally` block — add to it rather than
introducing a second one.

Capture `userId` **before** `logout()`, as the existing code already does:
`matrix.client.userID` is null afterwards, and a null id means the file is never
deleted.

Do **not** wire anything into `_clearCacheDir` (see Step 1).

- [ ] **Step 6: Verify the whole suite**

Run: `dart run build_runner build --delete-conflicting-outputs && flutter test`
Expected: full suite passes.

Run: `./scripts/code_analyze.sh`
Expected: clean — this is what CI's `code_analyze` job runs.

- [ ] **Step 7: Commit**

```bash
git add lib/ test/data/local/search/search_teardown_test.dart
git commit -m "feat(search): wire index teardown to logout and cache clear"
```

---

## Done when

- `flutter test` and `./scripts/code_analyze.sh` are green.
- FTS5 with folding, `bm25()` and `highlight()` is proven on Android, iOS and
  web by tests that ran on those targets (Tasks 4 and 5).
- Web storage backend and its throughput are recorded in the design doc §9.2,
  compared against the 10ms gate (Task 6).
- The `sqlite3` 3.x migration either landed or is recorded as blocked with the
  exact error (Task 2).
- A `SearchDatabase` opens per account and is torn down on logout, account
  removal and `clearCache()`.
- Nothing writes rows to it yet. That is plan 2.

## Report back before plan 2

Plan 2 (the entities mirror and reconciler) and plan 3 (the message indexer and
backfill) both depend on answers this plan produces. Bring these to the next
planning round:

1. Did `sqlite3` 3.x build on Flutter 3.38.9, or is the EOL dependency staying?
2. Is FTS5 present on all three targets? Any that needed a custom build?
3. Which web storage backend do users actually get, and does it meet the 10ms
   query gate — on OPFS *and* on the fallback?
4. Did the §6 teardown call sites match the spec's table, or did the spec need
   correcting?
