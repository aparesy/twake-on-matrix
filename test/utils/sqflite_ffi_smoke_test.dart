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

    // "Équipe"/"equipe" folds identically under remove_diacritics 1 and 2 (a
    // single combining acute), so it does not actually pin mode 2. "Việt"/
    // "viet" does: 'ệ' (U+1EC7) stacks two diacritics (circumflex + dot
    // below); mode 1's fixed accent table leaves it unmatched, mode 2 strips
    // both and matches. Confirmed empirically against this project's bundled
    // SQLite (3.46.1) with a scratch probe before writing this assertion.
    // Vietnamese is squarely this product's user base (docs/pres.pdf).
    await db.insert('f', {'body': 'Việt Nam'});
    final vietRows = await db.rawQuery("SELECT * FROM f WHERE f MATCH 'viet'");
    expect(vietRows, hasLength(1));
    await db.close();
  });
}
