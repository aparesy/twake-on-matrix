// Asset guard: inspects the *committed* web/sqlite3.wasm binary's symbol
// table for the ASCII byte sequences that indicate FTS5 (and the auxiliary
// functions this design depends on) are compiled in.
//
// What this DOES prove: that the sqlite3.wasm binary checked into web/ still
// contains the strings 'fts5', 'unicode61', 'remove_diacritics', 'bm25',
// 'highlight', and 'snippet' somewhere in its bytes. Those strings appear in
// the WASM build's symbol/string table when the corresponding C code was
// compiled in, so their absence is a reliable signal that a future
// dependency bump silently shipped a WASM build without FTS5.
//
// What this DOES NOT prove: that FTS5 actually works at runtime in a
// browser -- that a virtual table can be created, that the tokenizer folds
// diacritics correctly, that highlight()/bm25() return correct values. That
// is proven only by the manual capability probe at
// integration_test_capability/search_fts5_web_test.dart, which runs the real
// WASM build through a real browser via `flutter drive` + chromedriver. That
// probe is not run in CI (headless `flutter drive` hangs after completion on
// this Flutter version and needs a manual kill); this test is what runs on
// every PR instead, as a much cheaper regression guard for the one failure
// mode a dependency bump could introduce silently.
//
// See docs/superpowers/specs/2026-09-11-drift-search-design.md §9.2.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test('web/sqlite3.wasm still has FTS5 and its auxiliary functions', () {
    final wasmPath = p.join(
      Directory.current.path,
      'web',
      'sqlite3.wasm',
    );
    final file = File(wasmPath);
    expect(
      file.existsSync(),
      isTrue,
      reason:
          'web/sqlite3.wasm is missing at $wasmPath. Run '
          './scripts/fetch_drift_web_assets.sh, or check it was not '
          'accidentally deleted / gitignored.',
    );

    _assertWasmHasFts5Symbols(file.readAsBytesSync());
  });
}

/// Asserts [bytes] (the raw contents of a sqlite3 WASM build) contains each
/// of the ASCII byte sequences that indicate FTS5, its tokenizer, and its
/// auxiliary ranking/highlighting functions were compiled in. Fails with a
/// message naming exactly which symbol is missing, rather than a bare
/// `expect` mismatch.
void _assertWasmHasFts5Symbols(List<int> bytes) {
  const requiredSymbols = [
    'fts5',
    'unicode61',
    'remove_diacritics',
    'bm25',
    'highlight',
    'snippet',
  ];

  final haystack = String.fromCharCodes(bytes);
  final missing = [
    for (final symbol in requiredSymbols)
      if (!haystack.contains(symbol)) symbol,
  ];

  expect(
    missing,
    isEmpty,
    reason:
        'web/sqlite3.wasm is missing the following FTS5-related symbol(s): '
        '${missing.join(', ')}. This means the committed WASM build no '
        'longer has FTS5 (or one of the auxiliary functions this design '
        'depends on) compiled in -- likely from a sqlite3 package bump that '
        'changed which sqlite3.wasm release asset scripts/'
        'fetch_drift_web_assets.sh downloads. See '
        'docs/superpowers/specs/2026-09-11-drift-search-design.md §9.2.',
  );
}
