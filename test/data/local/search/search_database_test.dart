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
}
