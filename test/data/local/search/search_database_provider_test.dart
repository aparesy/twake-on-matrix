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

  test('deleteFor closes the database and drops the instance', () async {
    final db = await provider.open('@alice:example.org');
    // Force the lazy connection open before closing it: an executor that
    // was never actually queried has nothing to mark closed, and a query
    // afterwards would silently open a fresh one instead of throwing.
    await db.select(db.messages).get();

    await provider.deleteFor('@alice:example.org');

    expect(provider.current('@alice:example.org'), isNull);
    // drift exposes no `isOpen` getter, so assert closure indirectly: a
    // query against a closed connection must throw.
    expect(() => db.select(db.messages).get(), throwsA(anything));
  });

  test('deleteFor on an unopened user is a no-op, not a throw', () async {
    await provider.deleteFor('@nobody:example.org');
  });

  test('a fresh open after deleteFor builds a new instance', () async {
    final a = await provider.open('@alice:example.org');
    await provider.deleteFor('@alice:example.org');
    final b = await provider.open('@alice:example.org');
    expect(identical(a, b), isFalse);
  });
}
