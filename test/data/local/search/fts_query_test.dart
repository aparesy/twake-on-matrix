import 'package:flutter_test/flutter_test.dart';
import 'package:fluffychat/data/local/search/fts_query.dart';

void main() {
  test('quotes a plain word and appends a prefix star', () {
    expect(ftsMatchQuery('hello'), '"hello"*');
  });

  test('omits the prefix star when prefix is false', () {
    expect(ftsMatchQuery('hello', prefix: false), '"hello"');
  });

  test('escapes embedded double quotes by doubling them', () {
    expect(ftsMatchQuery('say "hi"'), '"say ""hi"""*');
  });

  test('neutralises FTS5 operators', () {
    expect(ftsMatchQuery('a:b'), '"a:b"*');
    expect(ftsMatchQuery('NOT foo'), '"NOT foo"*');
    expect(ftsMatchQuery('a OR b'), '"a OR b"*');
    expect(ftsMatchQuery('c++'), '"c++"*');
  });

  test('returns null for a blank needle', () {
    expect(ftsMatchQuery(''), isNull);
    expect(ftsMatchQuery('   '), isNull);
  });

  test('appends the prefix star regardless of trailing punctuation', () {
    // The star binds to the last *token* inside the quoted phrase, not to the
    // last character of the raw string, so trailing punctuation is harmless.
    // Step 5 verifies this against a real database rather than by assertion.
    expect(ftsMatchQuery('foo.'), '"foo."*');
  });

  test('strips NUL bytes (U+0000) before escaping', () {
    // A NUL byte is a well-formed Dart string character but truncates at the
    // sqlite3 FFI boundary, turning a well-formed quoted phrase into an
    // unterminated string and throwing a MATCH syntax error. See
    // search_database_test.dart for the real-database proof.
    expect(ftsMatchQuery('foo\u0000bar'), '"foobar"*');
  });

  test('returns null when the needle is made entirely of NUL bytes', () {
    expect(ftsMatchQuery('\u0000\u0000'), isNull);
  });

  test('keeps other C0 control characters, including tab and newline', () {
    // Verified empirically against a real FTS5 table (see
    // search_database_test.dart / task-3-report.md) that every C0 control
    // character except NUL (U+0000) passes through MATCH without error, so
    // only NUL is stripped here.
    expect(ftsMatchQuery('foo\tbar'), '"foo\tbar"*');
    expect(ftsMatchQuery('foo\nbar'), '"foo\nbar"*');
    expect(ftsMatchQuery('foobar'), '"foobar"*');
  });
}
