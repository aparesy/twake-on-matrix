import 'package:collection/collection.dart';

/// Accumulates the best-scoring items seen, keeping at most [limit] of them.
///
/// Holding a bounded heap rather than every match and sorting at the end keeps
/// this O(n log limit) in time and O(limit) in memory, which is what makes a
/// cap worth having on a corpus large enough to need one.
///
/// Ties keep source order, so a common query does not reshuffle a list that
/// was already meaningfully ordered — only genuinely better matches move up.
class RankedResults<T> {
  /// How many results to keep; `null` keeps every match.
  final int? limit;

  /// Worst-first, so the weakest survivor is always the one to evict.
  final PriorityQueue<_Scored<T>> _best = PriorityQueue<_Scored<T>>(
    _Scored.worstFirst,
  );

  RankedResults({this.limit});

  /// Offers an item with its score and its position in the source list, which
  /// is what breaks ties.
  void add(T item, int score, int sourceIndex) {
    _best.add(_Scored(item, score, sourceIndex));
    if (limit != null && _best.length > limit!) {
      _best.removeFirst();
    }
  }

  /// The retained items, best first.
  List<T> toList() {
    final ordered = _best.toList()..sort(_Scored.bestFirst);

    return ordered.map((scored) => scored.item).toList();
  }
}

class _Scored<T> {
  final T item;
  final int score;
  final int sourceIndex;

  const _Scored(this.item, this.score, this.sourceIndex);

  /// Lowest score first, and among equals the latest in source order — so
  /// eviction drops the weakest, and the earliest of a tie survives.
  static int worstFirst<T>(_Scored<T> a, _Scored<T> b) {
    final byScore = a.score.compareTo(b.score);

    return byScore != 0 ? byScore : b.sourceIndex.compareTo(a.sourceIndex);
  }

  static int bestFirst<T>(_Scored<T> a, _Scored<T> b) {
    final byScore = b.score.compareTo(a.score);

    return byScore != 0 ? byScore : a.sourceIndex.compareTo(b.sourceIndex);
  }
}
