// Capability probe: proves the sqlite3 build shipped inside the APK (not the
// Linux host's sqlite3) actually carries FTS5 with the unicode61 tokenizer
// and the highlight()/bm25() auxiliary functions this design depends on.
//
// This lives in integration_test_capability/, not integration_test/: the
// latter is patrol's test_directory (pubspec.yaml patrol.test_directory) and
// holds a harness that needs a live Synapse homeserver and a logged-in app.
// This probe needs neither — it must never be run through patrol_cli.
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
    const body = 'Bonjour Équipe';
    await db.into(db.messages).insert(
          MessagesCompanion.insert(
            eventId: r'$a',
            roomId: '!r:example.org',
            sender: '@a:example.org',
            originServerTs: 1,
            body: body,
          ),
        );

    final rows = await db.customSelect(
      'SELECT m.event_id AS event_id, '
      'highlight(messages_fts, 0, char(2), char(3)) AS marked, '
      'bm25(messages_fts) AS score '
      'FROM messages_fts JOIN messages m ON m.rowid = messages_fts.rowid '
      'WHERE messages_fts MATCH ?',
      // ftsMatchQuery returns String? (null means "blank needle, skip the
      // search"); 'equipe' is a non-blank literal so the bang is safe here.
      variables: [Variable<String>(ftsMatchQuery('equipe', prefix: false)!)],
    ).get();

    expect(rows, hasLength(1), reason: 'FTS5 missing or diacritics not folded');

    // The brief only checks `contains(START_SENTINEL)`, which would still
    // pass if highlight() put the start marker in the wrong place or dropped
    // the closing marker entirely. Assert the full expected string instead:
    // the matched token ("Équipe") wrapped exactly in U+0002 / U+0003, with
    // the rest of the body untouched.
    const expectedMarked = 'Bonjour \u0002Équipe\u0003';
    final marked = rows.single.read<String>('marked');
    // ignore: avoid_print
    print('highlight() output: ${marked.codeUnits}');
    expect(marked, equals(expectedMarked));

    final score = rows.single.read<double>('score');
    // ignore: avoid_print
    print('bm25() score: $score');
    expect(score, lessThan(0));
  });
}
