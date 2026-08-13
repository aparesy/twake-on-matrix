# Inverted-index search experiment (`lunr`)

Sibling of `2026-08-11-text-indexing-inverted-index-experiment-design.md`. Same
architecture, same call sites, same shadow-only contract — different library.
Read that document first; this one records only what differs.

## Why a second experiment

`text_indexing` had to be vendored and patched, and its English analyzer lost
diacritic, CJK, prefix and all-caps matches that `SearchEngine` finds today.
`lunr` (<https://pub.dev/packages/lunr>, a Dart port of lunr.js) is the obvious
alternative: a single dependency, no transitive analyzer package.

## Findings that shape the design

### It resolves without vendoring — but not from pub.dev

Published `lunr` 2.3.10 (2023-03-07) declares `sdk: ">=2.19.1 <3.0.0"`, exactly
the same blocker as `text_indexing`. The upstream default branch carries an
unpublished 2.3.11 with `sdk: ">=3.5.3 <4.0.0"`, so `pubspec.yaml` pins the git
commit instead:

```yaml
lunr:
  git:
    url: https://github.com/sjhorn/lunr.git
    ref: e75f769113cdc8f761c9b448dddf56524e55d163
```

2.3.11 also pins `intl: ^0.19.0` against this project's resolved 0.20.2. Unlike
an SDK bound, a package constraint *is* overridable, so one line in
`dependency_overrides` closes it. No vendored source, no patches — 0 files
under `packages/` versus 49 for `text_indexing`.

The cost of that pin: an unpublished, unversioned commit on a repo whose last
activity was 2024-12-08. It is not a dependency to ship on.

### The API is synchronous

`Builder.add`, `Builder.build` and `Index.search` all return directly. Every
`Future` disappears from this layer: `SearchIndexService.rebuild`/`query`,
`SearchIndexBootstrap.index*`, and `SearchShadowComparator.compareForTest` are
plain synchronous calls. `compare()` still defers into an unawaited microtask —
kept deliberately — so a keystroke never waits on the experiment.

The flip side is that `rebuild` blocks the calling isolate for its full
duration. The 5s recent-chats debounce carried over from the sibling branch is
load-bearing here, not just an optimisation.

### No single query mode works

lunr's index pipeline is `[trimmer, stopWordFilter, stemmer]`, so
`Amelie Laurent` is stored as `ameli`/`laurent`. That breaks both obvious
query strategies in opposite directions:

| Needle | `exactTerm` | `prefix` (`needle*`) |
|---|---|---|
| `Amelie` | hit | **miss** — `amelie*` is longer than the stem |
| `amel` | **miss** | hit |

`LunrQueryMode.termOrPrefix` issues both as optional clauses per token — the
typeahead pattern lunr's own guide recommends — and is the default the shadow
comparison runs with, so the divergences it logs are a floor rather than an
artefact of a bad setting.

### The index and search pipelines disagree

`Index.pipeline` is lunr's *search* pipeline, which holds the stemmer alone —
no trimmer. Dart's `\w` is ASCII-only, so the index-time trimmer strips a
leading `É` outright and `Équipe` enters the vocabulary as `quip`. Typing
`Équipe` back verbatim never reproduces that, so **an accent-initial word
cannot find itself**. This is a lunr configuration defect, not a folding gap,
and it is worse than the `text_indexing` behaviour it replaces.

### What lunr wins and loses versus `text_indexing`

| Case | `text_indexing` | `lunr` |
|---|---|---|
| `amel` vs `Amelie` (prefix) | miss | **hit** |
| `INVITE` vs `invite` (all-caps) | miss | **hit** |
| `/send` (stopword) | never indexed | **indexed** |
| `/me` (stopword) | never indexed | never indexed |
| `equipe` vs `Équipe` | miss | miss |
| `Équipe` vs `Équipe` | miss | miss |
| `teo` vs `Tèo` | miss | miss |
| CJK (`张`) | never indexed | never indexed |
| `melie` vs `Amelie` (infix) | miss | miss |

Every row was measured against the fixtures in
`test/utils/search/match_text_vietnamese_test.dart`.

### Cost

Desktop, synthetic contact corpus, so a floor for mobile. `termOrPrefix` is the
default mode; `thomas72` is a selective needle, `thom` matches 10% of the
corpus.

| Docs | Build | `thomas72` | `thom` | `SearchEngine` linear scan |
|---|---|---|---|---|
| 100 | 53ms | 48µs | 104µs | 414µs |
| 1 000 | 86ms | 24µs | 402µs | 3.1ms |
| 5 000 | 168ms | 18µs | 2.5ms | 16ms |

Builds are ~3x faster than `text_indexing`'s (486ms at 5 000). Queries beat the
linear scan by 6–900x depending on selectivity.

`LunrQueryMode.substring` (`*needle*`) is the one mode that would close the
infix gap, and it is unusable: 63ms per query at 5 000 documents, because a
leading wildcard forces a walk of the entire token set.

## Conclusion

lunr is the better of the two libraries — no vendoring, faster builds, prefix
and case matches that `text_indexing` loses — and it still fails the cases this
app already handles: diacritic folding, CJK, and infix matching, plus an
accent-initial word that cannot find itself.

That does not change the sibling experiment's recommendation. An inverted index
is worth building on the existing `DiacriticStripStep`/`LowerCaseStep`
pipeline. What lunr adds is evidence about *which part* to reuse: its
`Builder`/`Index`/`Vector` scoring machinery is sound and fast, and it accepts a
custom `Pipeline` and `Tokenizer`. Replacing those two with the app's existing
normalization steps is a far smaller job than writing an index, and is the
concrete next step this experiment points at.