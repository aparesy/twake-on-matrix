/// Converts a raw user needle into a safe FTS5 `MATCH` expression.
///
/// FTS5 parses its MATCH argument as a query language, so an unescaped needle
/// containing `:`, `-`, `*`, `^`, `"` or a bare `OR`/`NOT` either throws or
/// quietly means something the user did not type. Wrapping the whole needle in
/// double quotes turns it into a single literal phrase; inner quotes are
/// escaped by doubling, which is SQL's own convention.
String ftsMatchQuery(String needle, {bool prefix = true}) {
  final trimmed = needle.trim();
  if (trimmed.isEmpty) return '';

  final escaped = trimmed.replaceAll('"', '""');
  final phrase = '"$escaped"';

  // The prefix star binds to the last token inside the quoted phrase, not to
  // the last character of the raw string, so it is safe after punctuation.
  // Step 5 checks that empirically against a real database.
  return prefix ? '$phrase*' : phrase;
}
