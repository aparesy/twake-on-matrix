// `hide Set`: lunr exports its own `Set` class (a query-time token set),
// which otherwise shadows `dart:core`'s Set throughout this file.
import 'package:lunr/lunr.dart' hide Set;

/// One document position and the score lunr gave it.
class ScoredPosition {
  final int position;
  final double score;

  const ScoredPosition(this.position, this.score);
}

/// A built lunr index over one haystack, addressed by position.
///
/// The lunr `ref` is the item's index in the list the index was built from,
/// so nothing here needs an id extractor. Callers guarantee, via the
/// population fingerprint, that they only query an index built from an
/// identical list.
///
/// Stock lunr: the pipeline is `[trimmer, stopWordFilter, stemmer]` and no
/// diacritic folding happens. That is deliberate — see the spec.
class LunrIndex {
  static const String _refField = '__ref';

  final Index _index;

  const LunrIndex._(this._index);

  /// Builds an index over [documents], where `documents[i]` holds item `i`'s
  /// field values with the most significant field first.
  ///
  /// Fields are boosted by position so earlier extractors weigh more, which
  /// mirrors the ordering call sites already declare.
  static LunrIndex build(List<List<String>> documents) {
    final fieldCount = documents.isEmpty ? 0 : documents.first.length;

    final index = lunr((Builder builder) {
      builder.ref = _refField;
      for (var field = 0; field < fieldCount; field++) {
        builder.field('f$field', {'boost': (fieldCount - field).toDouble()});
      }
      for (var position = 0; position < documents.length; position++) {
        final values = documents[position];
        builder.add({
          _refField: '$position',
          // Every declared field is written explicitly: `Builder.add` reads a
          // missing field as `'${doc[name]}'`, which stringifies null into the
          // literal token `null` and indexes it.
          for (var field = 0; field < fieldCount; field++)
            'f$field': field < values.length ? values[field] : '',
        });
      }
    });

    return LunrIndex._(index);
  }

  /// Positions matching [needle], best score first.
  ///
  /// Clauses are built programmatically rather than through `Index.search`,
  /// because needles are raw user input and lunr's query parser would read
  /// `:`, `+`, `-`, `~` or `^` as operators, or throw `QueryParseError`.
  ///
  /// Each token is issued as exact-term OR trailing-wildcard — lunr's own
  /// typeahead pattern. Neither half works alone: the index pipeline stems,
  /// so `Amelie` is stored as `ameli`; exact finds the whole word but not a
  /// prefix of it, and `amelie*` is longer than the stem it would match.
  List<ScoredPosition> query(String needle) {
    final terms = tokenizer(needle).map((token) => token.toString()).toList();
    if (terms.isEmpty) return const [];

    final matches = _index.query((query) {
      for (final term in terms) {
        // Clauses default to OPTIONAL, so both per term union their hits.
        query.term(term, Clause(usePipeline: true));
        query.term(
          term,
          Clause(usePipeline: false, wildcard: Query_wildcard_TRAILING),
        );
      }
    });

    return matches
        .map((match) => ScoredPosition(int.parse(match.ref), match.score))
        .toList();
  }
}
