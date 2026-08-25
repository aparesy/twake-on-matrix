import 'package:unorm_dart/unorm_dart.dart' as unorm;

final _combiningMarks = RegExp(r'\p{Mn}', unicode: true);

/// Folds text for accent- and case-insensitive comparison: decompose to NFD,
/// drop combining marks, then lower-case.
///
/// Decomposing first is what lets a single rule cover both a precomposed `é`
/// and an `e` already followed by a combining acute.
///
/// This is the expensive step of matching, so callers fold each value once and
/// reuse the result across every token they test against it.
String foldForSearch(String input) {
  return unorm.nfd(input).replaceAll(_combiningMarks, '').toLowerCase();
}
