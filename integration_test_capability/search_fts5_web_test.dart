// Capability probe: proves the sqlite3 WASM build served from web/ (not any
// native sqlite3) actually carries FTS5 with the unicode61 tokenizer and the
// highlight()/bm25() auxiliary functions this design depends on.
//
// This is the web counterpart of
// integration_test_capability/search_fts5_capability_test.dart (Android/
// native). It lives in integration_test_capability/, not integration_test/:
// the latter is patrol's test_directory (pubspec.yaml patrol.test_directory)
// and holds a harness that needs a live Synapse homeserver and a logged-in
// app. This probe needs neither -- it must never be run through patrol_cli.
import 'package:drift/drift.dart';
import 'package:drift/wasm.dart';
import 'package:flutter/foundation.dart' show debugPrint;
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

    // Record which storage backend was negotiated -- OPFS or an IndexedDB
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
      // ftsMatchQuery returns String? (null means "blank needle, skip the
      // search"); 'equipe' is a non-blank literal so the bang is safe here.
      variables: [Variable<String>(ftsMatchQuery('equipe', prefix: false)!)],
    ).get();

    expect(rows, hasLength(1), reason: 'FTS5 missing from the WASM build');

    // Strengthened beyond the brief's `contains(START_SENTINEL)`, which
    // would still pass with a misplaced marker or a missing closing marker.
    // Assert full string equality instead, matching the approach used by
    // the Android probe (search_fts5_capability_test.dart). The expected
    // value is printed first so the actual observed WASM output is on
    // record before it is pinned by the assertion.
    final marked = rows.single.read<String>('marked');
    // ignore: avoid_print
    print('highlight() output: ${marked.codeUnits}');
    const expectedMarked = 'Bonjour \u0002Équipe\u0003';
    expect(marked, equals(expectedMarked));

    final score = rows.single.read<double>('score');
    // ignore: avoid_print
    print('bm25() score: $score');
    expect(score, lessThan(0));
  });
}
