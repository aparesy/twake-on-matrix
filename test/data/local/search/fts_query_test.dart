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

  test('returns an empty string for a blank needle', () {
    expect(ftsMatchQuery(''), '');
    expect(ftsMatchQuery('   '), '');
  });

  test('appends the prefix star regardless of trailing punctuation', () {
    // The star binds to the last *token* inside the quoted phrase, not to the
    // last character of the raw string, so trailing punctuation is harmless.
    // Step 5 verifies this against a real database rather than by assertion.
    expect(ftsMatchQuery('foo.'), '"foo."*');
  });
}
