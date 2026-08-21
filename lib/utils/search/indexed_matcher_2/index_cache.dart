import 'lunr_index.dart';

class _CacheKey {
  final Type type;
  final int fingerprint;

  const _CacheKey(this.type, this.fingerprint);

  @override
  bool operator ==(Object other) =>
      other is _CacheKey &&
      other.type == type &&
      other.fingerprint == fingerprint;

  @override
  int get hashCode => Object.hash(type, fingerprint);
}

/// Built indexes, keyed by `(T, population fingerprint)`.
///
/// Keyed by the pair rather than by `T` alone because sticker entries and
/// emote entries are both `MapEntry<String, ImagePackImageContent>`, and each
/// *pack* is a separate population of that same `T` — a per-`T` cache would
/// thrash as the user moves between packs.
///
/// Two tiers, both held for the life of the process. The session tier is
/// bounded by [capacity]; the static tier — emoji names, slash commands — is
/// exempt from that eviction, because a population derived from constants can
/// neither grow stale nor be worth rebuilding. Nothing else empties either
/// tier: only [clearAll] (logout, `clearCache()`) does.
class IndexCache {
  static const int capacity = 8;

  // Insertion-ordered; re-inserting on read gives LRU eviction order.
  final Map<_CacheKey, LunrIndex> _session = {};
  final Map<_CacheKey, LunrIndex> _static = {};
  final Set<_CacheKey> _poisoned = {};

  LunrIndex? get(Type type, int fingerprint) {
    final key = _CacheKey(type, fingerprint);
    final fromStatic = _static[key];
    if (fromStatic != null) return fromStatic;

    final fromSession = _session.remove(key);
    if (fromSession != null) _session[key] = fromSession;
    return fromSession;
  }

  void put(
    Type type,
    int fingerprint,
    LunrIndex index, {
    required bool isStatic,
  }) {
    final key = _CacheKey(type, fingerprint);
    if (isStatic) {
      _static[key] = index;
      return;
    }
    _session.remove(key);
    _session[key] = index;
    while (_session.length > capacity) {
      _session.remove(_session.keys.first);
    }
  }

  /// Marks a population as unbuildable, so the facade stops retrying it and
  /// keeps answering from `SearchEngine`.
  void poison(Type type, int fingerprint) =>
      _poisoned.add(_CacheKey(type, fingerprint));

  bool isPoisoned(Type type, int fingerprint) =>
      _poisoned.contains(_CacheKey(type, fingerprint));

  /// Drops everything. Called on logout and `clearCache()`.
  ///
  /// The only exit from the cache other than [capacity] eviction — session
  /// indexes are otherwise held for the life of the process.
  void clearAll() {
    _session.clear();
    _static.clear();
    _poisoned.clear();
  }
}
