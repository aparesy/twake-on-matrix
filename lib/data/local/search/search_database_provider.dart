import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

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
      driftDatabase(name: _databaseName(userId));

  static String _databaseName(String userId) => 'search_${_sanitize(userId)}';

  /// User ids contain `@` and `:`, which are not safe in every filesystem or
  /// in an IndexedDB database name.
  static String _sanitize(String userId) =>
      userId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');

  /// Whether this provider was built with the production, file-backed
  /// executor rather than a test-injected one.
  ///
  /// Static method tear-offs are canonicalized by the Dart language, so this
  /// `identical` check reliably distinguishes "the default" from "whatever a
  /// test passed in" without any extra flag. It matters for [deleteFor]: the
  /// file path it deletes is only meaningful when this provider actually
  /// opened that file, which is not the case in tests (they inject
  /// `NativeDatabase.memory()` specifically to avoid touching disk).
  bool get _usesDefaultExecutor => identical(_executorBuilder, _defaultExecutor);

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
  ///
  /// This is row deletion, not file deletion, and that is deliberate here:
  /// the database stays open and usable immediately afterwards (see the
  /// `same(db)` assertion in the test), so there is no file to remove. It is
  /// *not* the operation used for logout -- see [deleteFor].
  Future<void> clearFor(String userId) async {
    final db = _open[userId];
    if (db == null) return;
    await db.transaction(() async {
      await db.delete(db.messages).go();
      await db.delete(db.entities).go();
    });
  }

  /// Closes the database and removes its backing file(s) from disk. This is
  /// the operation for logout and account deletion (design doc section 6:
  /// "Close, then delete the file").
  ///
  /// Row deletion is deliberately *not* used here, unlike [clearFor]. SQLite's
  /// `DELETE` does not zero freed page content by default -- that is what
  /// `PRAGMA secure_delete` is for -- so freed pages go on the freelist and
  /// can remain forensically recoverable from the file until a later write
  /// happens to reuse them. A WAL-mode connection compounds this: pre-delete
  /// pages can still sit in the `-wal` file even after the delete commits,
  /// until the next checkpoint truncates it. Since this database indexes
  /// decrypted message bodies, an emptied-but-still-present file would not
  /// satisfy "no decrypted content left at rest" after logout. Removing the
  /// file is the only one of the two operations that actually guarantees
  /// that.
  ///
  /// `driftDatabase()` returns only a `QueryExecutor` -- drift_flutter does
  /// not expose the resolved file path or a delete method -- so the path is
  /// recomputed here using the same convention it uses internally on native
  /// platforms: `getApplicationDocumentsDirectory()/$name.sqlite`. That is
  /// only valid when this provider built the executor itself; a test (or any
  /// caller) that injected its own `executorBuilder` gets its database closed
  /// but no file lookup, since there is no guarantee such an executor even
  /// has a matching file at that path.
  ///
  /// On web there is no `dart:io` file to remove -- a browser backend lives
  /// in IndexedDB/OPFS instead, which this provider does not configure (see
  /// the task report for why that is out of scope here) -- so deletion there
  /// is a close only.
  Future<void> deleteFor(String userId) async {
    final db = _open.remove(userId);
    if (db == null) return;
    await db.close();

    if (kIsWeb || !_usesDefaultExecutor) return;

    final name = _databaseName(userId);
    final directory = await getApplicationDocumentsDirectory();
    for (final suffix in const ['', '-wal', '-shm', '-journal']) {
      final file = File(p.join(directory.path, '$name.sqlite$suffix'));
      if (await file.exists()) {
        await file.delete();
      }
    }
  }

  Future<void> closeAll() async {
    final ids = _open.keys.toList();
    for (final id in ids) {
      await close(id);
    }
  }
}
