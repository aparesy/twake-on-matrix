// Task 6: measures write and query throughput of drift's web storage
// backend against spec §11's performance gate ("query p95 under 10ms at
// 5000 documents"). This is a measurement, not a shipped component -- it
// lives in integration_test_capability/, not integration_test/ (patrol's
// test_directory; see the sibling web/native FTS5 capability probes for why).
//
// Per Task 5, this deployment's `flutter drive`-served Chrome negotiates
// `WasmStorageImplementation.sharedIndexedDb`, not OPFS (missing
// `sharedArrayBuffers` / `dedicatedWorkersInSharedWorkers`, which need
// COOP/COEP headers this app is not served with). There is no OPFS
// comparison to run here -- sharedIndexedDb is not a degraded contingency,
// it is the only path web users get. See the design doc §9.2/§10 and the
// Task 6 report for the recorded numbers and the gate verdict.
//
// Corpus note: every one of the 5000 inserted rows contains the query term
// ("Équipe"), so the MATCH below hits and bm25() scores the entire corpus
// before LIMIT 20 trims it. That is 100%-selectivity by construction -- a
// worst case for matching cost, not a typical-traffic number -- so the
// measured query time is pessimistic in this respect too, on top of the
// debug-mode build it runs under.
//
// This benchmark has only been run on desktop headless Chrome on a
// development machine (see the Task 6 report). It does not establish
// whether the measured p95 holds on mobile web (Android Chrome, iOS
// Safari); those share the sharedIndexedDb backend classification but not
// the hardware or the browser engine, and remain unmeasured.
import 'package:drift/drift.dart';
import 'package:drift/wasm.dart';
import 'package:flutter/foundation.dart' show debugPrint;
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

    // Per-query timings, so a real p95 can be computed alongside the brief's
    // mean -- the spec's gate (§11) is stated as a p95, not a mean, and those
    // are different statistics.
    const queryCount = 50;
    final perQueryMicros = <int>[];
    final queryWatch = Stopwatch()..start();
    for (var i = 0; i < queryCount; i++) {
      final before = queryWatch.elapsedMicroseconds;
      await db.customSelect(
        'SELECT m.event_id AS event_id FROM messages_fts '
        'JOIN messages m ON m.rowid = messages_fts.rowid '
        'WHERE messages_fts MATCH ? ORDER BY bm25(messages_fts) LIMIT 20',
        variables: [Variable<String>(ftsMatchQuery('equipe', prefix: false)!)],
      ).get();
      perQueryMicros.add(queryWatch.elapsedMicroseconds - before);
    }
    queryWatch.stop();

    final sortedMicros = [...perQueryMicros]..sort();
    // Nearest-rank method: the smallest value at or beyond the 95th
    // percentile of 50 samples (index 47 of 0..49, i.e. the 48th value).
    final p95Index = ((sortedMicros.length * 0.95).ceil() - 1)
        .clamp(0, sortedMicros.length - 1);
    final p95Micros = sortedMicros[p95Index];

    debugPrint('BACKEND: ${result.chosenImplementation}');
    debugPrint('INSERT 5000: ${insertWatch.elapsedMilliseconds}ms');
    debugPrint('QUERY mean: ${queryWatch.elapsedMicroseconds / queryCount}us');
    debugPrint('QUERY p95: ${p95Micros}us');
    debugPrint('QUERY all (us): $sortedMicros');
  });
}
