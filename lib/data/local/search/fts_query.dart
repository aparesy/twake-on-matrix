/// Converts a raw user needle into a safe FTS5 `MATCH` expression.
///
/// FTS5 parses its MATCH argument as a query language, so an unescaped needle
/// containing `:`, `-`, `*`, `^`, `"` or a bare `OR`/`NOT` either throws or
/// quietly means something the user did not type. Wrapping the whole needle in
/// double quotes turns it into a single literal phrase; inner quotes are
/// escaped by doubling, which is SQL's own convention.
///
/// A NUL byte (U+0000) is stripped before escaping: it is a well-formed Dart
/// string character, but it truncates the string at the sqlite3 FFI boundary,
/// turning a well-formed quoted phrase into an unterminated one and throwing
/// a MATCH syntax error. Every other C0 control character (U+0001-U+001F) —
/// including tab and newline from a pasted multi-line message — passes
/// through unchanged; this was verified empirically against a real FTS5
/// table (see search_database_test.dart), and none of them break MATCH, so
/// only NUL is special-cased.
///
/// Returns `null` for a blank needle: an empty string, a whitespace-only
/// string, or a needle made entirely of NUL bytes. `null` means "no query" —
/// the caller should skip the search entirely rather than pass this to
/// MATCH, since `MATCH ''` itself throws a syntax error.
String? ftsMatchQuery(String needle, {bool prefix = true}) {
  final trimmed = needle.trim();
  if (trimmed.isEmpty) return null;

  final sanitized = trimmed.replaceAll('\u0000', '');
  if (sanitized.isEmpty) return null;

  final escaped = sanitized.replaceAll('"', '""');
  final phrase = '"$escaped"';

  // The prefix star binds to the last token inside the quoted phrase, not to
  // the last character of the raw string, so it is safe after punctuation.
  // Step 5 checks that empirically against a real database.
  return prefix ? '$phrase*' : phrase;
}
