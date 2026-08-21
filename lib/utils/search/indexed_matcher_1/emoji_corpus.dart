import 'package:emojis/emoji.dart';

/// Shared by `InputBar.getSuggestions` and the launch warm-up. They must be
/// the same list: the population fingerprint is derived from the first
/// extractor, so a second declaration would build an index the call site
/// never hits.
final emojiFieldExtractors = <Iterable<String> Function(Emoji)>[
  (Emoji e) => [e.name],
  (Emoji e) => e.keywords,
];
