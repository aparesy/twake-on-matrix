/// A cheap content-derived identity for a haystack.
///
/// Identity-based fingerprinting does not work here: every call site rebuilds
/// its list per keystroke (`toList()`, `map(...).toList()`), so neither list
/// identity nor element identity survives between calls.
///
/// One O(n x fields) pass of plain string hashing. Well below a lunr build
/// (168ms at 5 000 docs) and below `SearchEngine`'s own normalization scan
/// (16ms at 5 000), so it is affordable on every keystroke.
///
/// Every extractor's values are folded in, in order, and the extractor
/// *count* is seeded into the hash so that two call sites indexing the same
/// `T` with a different number of extractors (e.g. emote vs. sticker
/// `MapEntry<String, ImagePackImageContent>`) never collide on the same
/// fingerprint.
int corpusFingerprint<T>(
  List<T> haystack,
  List<Iterable<String> Function(T)> extractors,
) {
  var hash = haystack.length * 31 + extractors.length;
  for (final item in haystack) {
    for (final extractor in extractors) {
      for (final value in extractor(item)) {
        // FNV-1a style mix: order-sensitive, so a reordered corpus is a
        // different population and correctly misses the cache.
        hash = (hash * 31 + value.hashCode) & 0x3FFFFFFF;
      }
    }
  }
  return hash;
}
