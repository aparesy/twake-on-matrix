import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluffychat/data/local/search/fts_query.dart';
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
    final rows = await db
        .customSelect(
          'SELECT m.event_id AS event_id FROM messages_fts '
          'JOIN messages m ON m.rowid = messages_fts.rowid '
          'WHERE messages_fts MATCH ? ORDER BY bm25(messages_fts)',
          variables: [Variable<String>(needle)],
        )
        .get();
    return rows.map((r) => r.read<String>('event_id')).toList();
  }

  test('FTS5 is available and the schema creates', () async {
    await db.customSelect('SELECT 1 FROM messages_fts LIMIT 0').get();
  });

  test(
    'insert into content table populates the FTS index via trigger',
    () async {
      await insertMessage(r'$a', 'hello world');
      expect(await search('hello'), [r'$a']);
    },
  );

  test('folds diacritics at index and query time', () async {
    await insertMessage(r'$a', 'Bonjour Équipe');
    expect(await search('equipe'), [r'$a']);
    expect(await search('Équipe'), [r'$a']);

    // "Équipe"/"equipe" alone does not discriminate remove_diacritics 2 from
    // mode 1 (or even a bare `fts5(body)` with no tokenize option at all,
    // since SQLite >=3.27 already defaults to mode 1): a single combining
    // acute folds identically under 1 and 2. "Việt"/"viet" does discriminate:
    // 'ệ' (U+1EC7) decomposes into *two* stacked diacritics (circumflex +
    // dot below), which mode 1's fixed accent table does not strip but mode
    // 2 does. Confirmed empirically against this project's bundled SQLite
    // (3.46.1) with a scratch probe before writing this assertion. A
    // regression from `remove_diacritics 2` to `1`, or to no diacritics
    // option, fails this line while leaving the "Équipe" lines above green.
    await insertMessage(r'$b', 'Việt Nam');
    expect(await search('viet'), [r'$b']);
  });

  test('folds case', () async {
    await insertMessage(r'$a', 'INVITE sent');
    expect(await search('invite'), [r'$a']);
  });

  test(
    'matches prefixes but not infixes (accepted regression, spec 1.1)',
    () async {
      await insertMessage(r'$a', 'Smith');
      expect(await search('smi*'), [r'$a']);
      expect(await search('mit'), isEmpty);
    },
  );

  test('delete removes the row from the index', () async {
    await insertMessage(r'$a', 'ephemeral');
    await (db.delete(db.messages)..where((t) => t.eventId.equals(r'$a'))).go();
    expect(await search('ephemeral'), isEmpty);
  });

  test('update reindexes the new body and drops the old', () async {
    await insertMessage(r'$a', 'before');
    await (db.update(db.messages)..where((t) => t.eventId.equals(r'$a'))).write(
      const MessagesCompanion(body: Value('after')),
    );
    expect(await search('before'), isEmpty);
    expect(await search('after'), [r'$a']);
  });

  test('bm25 orders the better match first', () async {
    await insertMessage(r'$a', 'drift drift drift');
    await insertMessage(
      r'$b',
      'drift mentioned once among many other words here',
    );
    // bm25() returns negative scores; more negative is a better match.
    expect(await search('drift'), [r'$a', r'$b']);
  });

  test('highlight returns spans around the match', () async {
    await insertMessage(r'$a', 'hello world');
    final rows = await db
        .customSelect(
          "SELECT highlight(messages_fts, 0, char(2), char(3)) AS marked "
          'FROM messages_fts WHERE messages_fts MATCH ?',
          variables: [const Variable<String>('world')],
        )
        .get();
    // char(2)/char(3) are STX/ETX; they wrap the matched term but do not
    // print visibly, so writing them out explicitly here avoids the invisible
    // literal that would otherwise silently fail to match.
    expect(rows.single.read<String>('marked'), 'hello world');
  });

  Future<List<String>> ftsShadowTableNames(String prefix) async {
    final rows = await db
        .customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'table' AND "
          '(name = ? OR name LIKE ?) ORDER BY name',
          variables: [
            Variable<String>(prefix),
            Variable<String>('${prefix}_%'),
          ],
        )
        .get();
    return rows.map((r) => r.read<String>('name')).toList();
  }

  test(
    'onUpgrade drops and rebuilds both FTS5 tables with no orphaned shadow tables',
    () async {
      // Seed data that must NOT survive the upgrade: this index is derived,
      // drop-and-rebuild, never migrated (see SearchDatabase's class doc).
      // (Avoid a hyphen in the needle: FTS5's query grammar treats "-" as a
      // NOT-prefix operator, not indexable word content.)
      await insertMessage(r'$old', 'legacycontent');
      await db
          .into(db.entities)
          .insert(
            EntitiesCompanion.insert(
              id: '@old:example.org',
              kind: 'contact',
              primaryText: 'Old Contact',
            ),
          );
      expect(await search('legacycontent'), [r'$old']);

      // messages_fts and entities_fts each bring 4 implicit shadow tables
      // (_data, _idx, _docsize, _config) alongside the virtual table itself.
      final messagesShadowBefore = await ftsShadowTableNames('messages_fts');
      final entitiesShadowBefore = await ftsShadowTableNames('entities_fts');
      expect(messagesShadowBefore, hasLength(5));
      expect(entitiesShadowBefore, hasLength(5));

      // Drive the upgrade path directly, the way opening the database with
      // a bumped schemaVersion would.
      await db.migration.onUpgrade(db.createMigrator(), 1, 2);

      // No orphans and no duplicates: the exact same shadow-table set as
      // before, not a leftover set plus a freshly created one.
      expect(await ftsShadowTableNames('messages_fts'), messagesShadowBefore);
      expect(await ftsShadowTableNames('entities_fts'), entitiesShadowBefore);

      // Pre-upgrade rows are gone from both the content tables and the FTS
      // index.
      expect(await db.select(db.messages).get(), isEmpty);
      expect(await db.select(db.entities).get(), isEmpty);
      expect(await search('legacycontent'), isEmpty);

      // Triggers rewire correctly: a *post*-upgrade insert is searchable.
      await insertMessage(r'$new', 'freshcontent');
      expect(await search('freshcontent'), [r'$new']);

      // The stale entry must be gone from the index itself, not just masked
      // by an empty content table: if the FTS5 tables were never actually
      // dropped and recreated, the pre-upgrade posting for "legacycontent"
      // silently survives at the same rowid the fresh insert above reused,
      // and a search for the old term would incorrectly match the new row.
      expect(await search('legacycontent'), isEmpty);
    },
  );

  test('entities index all three text columns', () async {
    await db
        .into(db.entities)
        .insert(
          EntitiesCompanion.insert(
            id: '@bob:example.org',
            kind: 'contact',
            primaryText: 'Bob Dupont',
            secondaryText: const Value('@bob:example.org'),
            tertiaryText: const Value('bob@example.org +33123456789'),
          ),
        );
    Future<int> hits(String needle) async =>
        (await db
                .customSelect(
                  'SELECT rowid FROM entities_fts WHERE entities_fts MATCH ?',
                  variables: [Variable<String>(needle)],
                )
                .get())
            .length;
    expect(await hits('Dupont'), 1);
    expect(await hits('bob'), 1);
    expect(await hits('33123456789'), 1);
  });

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

    expect(await raw(ftsMatchQuery('a:b')!), [r'$a']);
    expect(await raw(ftsMatchQuery('c++')!), [r'$a']);
  });

  // Extends the nasty-needle set above to empirically settle whether the
  // always-append-a-prefix-star design (no guard on the needle's trailing
  // character) is actually safe against a real FTS5 engine. If any of these
  // threw a MATCH syntax error, ftsMatchQuery would need a guard suppressing
  // the star after non-alphanumeric trailing content; none did, so the
  // always-append design stands as implemented.
  test(
    'trailing punctuation, quotes, and bare FTS5 syntax characters do not '
    'throw when starred',
    () async {
      Future<List<String>> raw(String q) async {
        final rows = await db.customSelect(
          'SELECT m.event_id AS event_id FROM messages_fts '
          'JOIN messages m ON m.rowid = messages_fts.rowid '
          'WHERE messages_fts MATCH ?',
          variables: [Variable<String>(q)],
        ).get();
        return rows.map((r) => r.read<String>('event_id')).toList();
      }

      // "foo." — trailing period.
      await insertMessage(r'$foo', 'foo. bar');
      expect(await raw(ftsMatchQuery('foo.')!), [r'$foo']);

      // "a-b" — FTS5 treats a bare hyphen as a NOT-prefix column operator
      // outside quotes; inside the quoted phrase it is just punctuation the
      // tokenizer discards.
      await insertMessage(r'$ab', 'a-b combo');
      expect(await raw(ftsMatchQuery('a-b')!), [r'$ab']);

      // '"quoted"' — the needle itself carries quotes, which get doubled by
      // escaping and then wrapped in the outer quoted phrase.
      await insertMessage(r'$q', 'a quoted word here');
      expect(await raw(ftsMatchQuery('"quoted"')!), [r'$q']);

      // "NEAR" — an FTS5 keyword operator outside quotes; harmless inside one.
      await insertMessage(r'$near', 'NEAR the edge');
      expect(await raw(ftsMatchQuery('NEAR')!), [r'$near']);

      // "*" — a bare FTS5 prefix-operator character with nothing else. The
      // tokenizer strips it entirely, leaving an empty quoted phrase; this
      // does not throw, it simply matches nothing.
      await insertMessage(r'$star', 'a star character');
      expect(await raw(ftsMatchQuery('*')!), isEmpty);

      // "^" — a bare FTS5 initial-token operator character. Same shape as
      // "*": tokenizes to nothing, matches nothing, does not throw.
      await insertMessage(r'$caret', 'a caret character');
      expect(await raw(ftsMatchQuery('^')!), isEmpty);
    },
  );

  test('a needle containing a NUL byte does not throw (fix round 1)', () async {
    // A NUL byte survives as a well-formed Dart string character but
    // truncates at the sqlite3 FFI boundary: the pre-fix helper produced
    // '"foo\x00bar"*', which SQLite saw as the unterminated string '"foo,
    // throwing SqliteException(1): unterminated string. ftsMatchQuery now
    // strips NUL bytes before escaping, so this must complete and match
    // normally.
    await insertMessage(r'$a', 'foobar record');
    final q = ftsMatchQuery('foo\u0000bar');
    expect(q, '"foobar"*');

    final rows = await db.customSelect(
      'SELECT m.event_id AS event_id FROM messages_fts '
      'JOIN messages m ON m.rowid = messages_fts.rowid '
      'WHERE messages_fts MATCH ?',
      variables: [Variable<String>(q!)],
    ).get();
    expect(rows.map((r) => r.read<String>('event_id')).toList(), [r'$a']);
  });

  test('a blank needle returns null, never a MATCH-able string', () async {
    // MATCH '' throws "fts5: syntax error near """" on a real engine, so the
    // helper must never hand back a string for a blank needle. Confirming
    // here (rather than only in fts_query_test.dart) that null is what
    // callers actually get back before it would reach a real MATCH.
    expect(ftsMatchQuery(''), isNull);
    expect(ftsMatchQuery('   '), isNull);
  });

  test(
    'prefix: false performs an exact-token match, not a prefix search',
    () async {
      await insertMessage(r'$a', 'hello world');

      // Without the prefix star, "hel" must NOT match a row containing only
      // "hello" — no prefix expansion happens.
      final exact = ftsMatchQuery('hel', prefix: false)!;
      final exactRows = await db.customSelect(
        'SELECT m.event_id AS event_id FROM messages_fts '
        'JOIN messages m ON m.rowid = messages_fts.rowid '
        'WHERE messages_fts MATCH ?',
        variables: [Variable<String>(exact)],
      ).get();
      expect(exactRows, isEmpty);

      // The same needle with the default prefix: true does match, as a
      // contrasting sanity check that the exact-match test above is actually
      // exercising the prefix flag and not some other failure.
      final withPrefix = ftsMatchQuery('hel')!;
      final prefixRows = await db.customSelect(
        'SELECT m.event_id AS event_id FROM messages_fts '
        'JOIN messages m ON m.rowid = messages_fts.rowid '
        'WHERE messages_fts MATCH ?',
        variables: [Variable<String>(withPrefix)],
      ).get();
      expect(
        prefixRows.map((r) => r.read<String>('event_id')).toList(),
        [r'$a'],
      );
    },
  );
}
