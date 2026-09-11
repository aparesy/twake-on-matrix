# Drift search — phase 0 outcomes

Replaces the task-by-task implementation plan, which has served its purpose.
The full 1480-line original is in git history:
`git show 5d4ee9001:docs/superpowers/plans/2026-09-11-drift-search-foundation.md`

**Design of record:** `docs/superpowers/specs/2026-09-11-drift-search-design.md`
**Branch:** `search/indexed-4` · 9 commits · 34 search tests green

## What landed

| Task | Delivered |
|---|---|
| 1 | `drift` + FTS5 schema: `messages` and polymorphic `entities`, both external-content, `unicode61 remove_diacritics 2`. Migration covered by a test that actually discriminates. |
| 2 | `sqflite_ffi_smoke_test.dart` pinning the Matrix SDK's FFI path. The EOL migration it was meant to perform turned out blocked — see below. |
| 3 | `ftsMatchQuery()` — the single escaping helper every future query must use. |
| 4 | FTS5 + `highlight()` + `bm25()` proven **in a real Android APK**. |
| 5 | Web WASM assets committed; same three proven **in the browser**; per-PR asset guard. |
| 6 | Web throughput measured against the 10ms gate. |
| 7 | `SearchDatabaseProvider` — per-account open/close/clear/delete. |
| 8 | Index deletion wired into both logout paths. |

Nothing writes rows yet. That is plan 2.

## Numbers worth keeping

- Android and web `highlight()` output byte-for-byte identical — the spec's
  "identical behaviour across platforms" goal, verified rather than assumed.
- Web: `sharedIndexedDb` (not OPFS), 5000-row insert 538ms, query p95 8.0ms
  against a 10ms gate. **Desktop Chrome only, debug build, worst-case corpus.**
- Zero test regressions: the 9 pre-existing failing files give `+37 -51` on both
  this branch and merge-base `6f055c9f5`.

## Binding constraints (do not "upgrade" these)

```
riverpod_generator 3.0.0 → analyzer >=7 <9
drift_dev 2.34.3+        → analyzer ^13          (no overlap)
  ⇒ drift/drift_dev pinned 2.31.0
drift 2.31.0             → sqlite3 ^2.6.0        (resolved 2.9.3)
  ⇒ sqlite3 3.x unreachable; sqlite3_flutter_libs ^0.5.40 stays
```

Also: `drift_flutter ^0.2.8` (0.3.x drags in the EOL package), and the two FTS5
virtual tables are created by raw SQL in `SearchDatabase.migration` rather than
declared in the `.drift` file — a drift_dev bug in every version our analyzer
range allows, reproduced with its verbatim error before accepting the workaround.

## Open — carry into plan 2

1. **Web logout leaves decrypted bodies in origin storage** (spec §6.1).
   Harmless now because nothing writes bodies; **blocks plan 2's indexer.**
2. **iOS FTS5 gate unrun** — needs a macOS host. Android and web both pass.
3. **Mobile-web performance unmeasured** — the 10ms gate holds on desktop
   Chrome only, with 20% headroom and a 36.1ms outlier observed (spec §10).
4. **COOP/COEP headers** — a hosting decision, not a code change. Without them
   no web client gets OPFS.
5. **Task 8 was not independently reviewed** (budget stop). Small and
   analyze-clean, but it wires into a live user flow; worth a human eye.

## Method notes

Every capability claim was verified on the target platform, not the CI host —
the host's SQLite is a different build. Several plan defects were caught this
way before shipping: a nonexistent release tag, a diacritic test that passed
under every tokenizer mode, a helper that crashed on an empty search box and on
a NUL byte, probes dropped into patrol's test directory, and a lifecycle hook
for a user action that does not exist.
