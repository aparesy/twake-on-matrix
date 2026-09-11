import 'package:drift/drift.dart';

part 'search_database.g.dart';

/// Derived search index. Every row here is reconstructible from the Matrix SDK
/// database and the ToM caches, so schema changes drop and rebuild rather than
/// migrate (see the design doc, section 4.3).
///
/// The two FTS5 virtual tables (`messages_fts`, `entities_fts`) are created
/// via raw SQL in [migration] rather than declared in `search_tables.drift`.
/// Every drift_dev release whose analyzer constraint overlaps this repo's
/// pinned `riverpod_generator` (which caps `analyzer` below 9.0.0) predates
/// drift_dev 2.34.3 and carries a known bug
/// ("deserializing cached elements could cause `Unknown pending element`
/// errors", introduced in drift_dev 2.24.2) that corrupts analysis of
/// `fts5`-with-external-content virtual tables specifically: `dart run
/// build_runner build` throws `Could not deserialize DriftElementId(...,
/// messages_fts)` / `entities_fts` and silently drops both tables from
/// `allSchemaEntities`, so `MigrationStrategy.createAll()` never creates them.
/// Creating them by hand sidesteps drift_dev's fts5 analysis entirely while
/// keeping the on-disk schema byte-for-byte identical to the spec (same
/// `content=`/`content_rowid=` external-content linkage, same
/// `unicode61 remove_diacritics 2` tokenizer). The regular tables, index, and
/// sync triggers in the .drift file are unaffected by this bug and are
/// generated normally.
@DriftDatabase(include: {'search_tables.drift'})
class SearchDatabase extends _$SearchDatabase {
  SearchDatabase(super.e);

  @override
  int get schemaVersion => 1;

  static const _createMessagesFts = '''
CREATE VIRTUAL TABLE messages_fts USING fts5 (
  body,
  content = messages,
  content_rowid = rowid,
  tokenize = "unicode61 remove_diacritics 2"
)
''';

  static const _createEntitiesFts = '''
CREATE VIRTUAL TABLE entities_fts USING fts5 (
  primary_text,
  secondary_text,
  tertiary_text,
  content = entities,
  content_rowid = rowid,
  tokenize = "unicode61 remove_diacritics 2"
)
''';

  Future<void> _createFtsTables() async {
    await customStatement(_createMessagesFts);
    await customStatement(_createEntitiesFts);
  }

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      await _createFtsTables();
    },
    onUpgrade: (m, from, to) async {
      // Derived data: drop everything and let the indexer rebuild.
      await customStatement('DROP TABLE IF EXISTS messages_fts');
      await customStatement('DROP TABLE IF EXISTS entities_fts');
      for (final entity in allSchemaEntities.reversed) {
        await m.drop(entity);
      }
      await m.createAll();
      await _createFtsTables();
    },
    beforeOpen: (details) async {
      await customStatement('PRAGMA foreign_keys = ON');
    },
  );
}
