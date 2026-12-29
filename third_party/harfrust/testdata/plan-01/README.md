# harfrust plan-01 goldens

What harfrust 0.15.0 (default features, read-fonts 0.46.0, as mln-rs's
`Cargo.lock` builds them) builds before it shapes: the shaper `categorize`
picks (`src/ot/shaper/mod.rs`), the maps `OtMapBuilder` and `AatMapBuilder`
compile (`src/ot/map.rs`, `src/aat/map.rs`) and whole plans
(`src/planner.rs`). `../../shape_test.odin` builds the same through this
package and compares every row exactly.

Fonts are named as in `../fonts.tsv`, at the default variation position. A row
whose system font is missing or has another SHA-256 is skipped, with a log
line. A system font's results are
their SHA-256 (`../README.md`). Fields are separated by tabs; `-` stands for a value that is not set or
an empty list. A tag's spaces are written `_`, and the null tag `0`.

## Files

| File | What it holds |
| --- | --- |
| `categorize.tsv` | `shaper`: a shaper table's name and what it holds, which no two share: whether each hook is set (collect, override, data, preprocess, postprocess, decompose, compose, masks, reorder), the normalization preference, the GPOS tag, the zero width marks and the fallback position. `script`: a script, then the shaper for horizontal and for vertical text, one per GSUB script tag of `-`, `DFLT`, `latn`, `mymr`, `mym2`, `dev3` and `arab`, or one name for all. |
| `ot_map.tsv` | Seeded random features and pauses: font, script, language, operations (`simple` sets `is_simple`; `on:tag:flags:value`, `add:tag:flags:value`, `off:tag`; `gsub`, `gpos`, with a `p` when the pause has a function), a map (below), then per tag what the map answers: `tag:has_feature:mask:shift:1_mask:needs_fallback:gsub_index:gpos_index:gsub_stage:gpos_stage`. |
| `aat_map.tsv` | Seeded random features on fonts with and without a `feat` table: font, language, features (`tag:value:start:end`), what `add_feature` returned for each, the builder's features (`type:setting:is_exclusive:start:end`), then the chains (below), which only a font with `morx` or `mort` has. |
| `plans.tsv` | Plans in full: font, direction, script, language, user features, then a plan (below). |
| `plan_hashes.tsv` | Font and direction, then a hash per language of `-`, `sr`, `ur`, `mr`, `zh-Hant` and `x-hbscdev2-hbotabcd`: 64-bit FNV-1a over the plans, each followed by a line feed, of every script in the test's `SWEEP_SCRIPTS`, without user features. |

A map is six fields: the found scripts, chosen scripts, global mask, feature
variation indices and lookup coordinates; the features
(`tag:gsub_index:gpos_index:gsub_stage:gpos_stage:shift:mask:1_mask:flags`, the
flags being `needs_fallback`, `auto_zwnj`, `auto_zwj`, `random` and
`per_syllable`); the GSUB and the GPOS lookups (`index:mask:flags`, without
`needs_fallback`); the GSUB and the GPOS stages (the stage's last lookup, then
`p` when it has a pause function). Masks are hexadecimal.

Chains are `[flags:first:last,...]`, one bracket per chain.

A plan is a field of its shaper, its booleans in the test's order and its
fraction, `rtlm` and kerning masks, then its map and its chains.

`fonts/Roboto-Regular.ttf` (Apache License 2.0) is
`harfrust/benches/fonts/Roboto-Regular.ttf` of github.com/harfbuzz/harfrust at
tag 0.15.0, unchanged; the published crate leaves it out. The tests of
`src/ot/lookup_variations_tests.rs` read it.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree. Its
release profile has one codegen unit, as mln-rs's has. `ShapePlanner::new`
compares the shaper's address with that of the `const` `DEFAULT_SHAPER`, which
every codegen unit has its own copy of.
