# harfrust font query goldens

What harfrust 0.15.0 (default features, read-fonts 0.46.0, as mln-rs's
`Cargo.lock` builds them) answers in `src/shaper_font.rs` and `src/ot/mod.rs`:
the glyphs, metrics and layout data shaping asks a font for. The tests of
`../../shape_test.odin` named `port__shaper_font__golden_*` and
`port__ot__golden_{glyph_definitions,layout_tables,mark_sets,anchors,gdef_blocklist}`
ask this package the same and compare every row exactly.

Fonts are named as in `../fonts.tsv` and `fonts.tsv`. A row whose system font
is missing or has another SHA-256 is skipped, with a log line. A system font's results are
their SHA-256 (`../README.md`). A weight is set
on the `wght` axis; only fonts with that axis have rows at 700. Fields are
separated by tabs; `-` stands for a value that is not set or an empty list, and
a tag's spaces are written `_`. Hashes are 64-bit FNV-1a, over little-endian
32-bit integers unless said otherwise.

## Files

| File | What it holds |
| --- | --- |
| `fonts.tsv` | More fonts, in the format of `../fonts.tsv`: legacy Arabic symbol fonts, and fonts with symbol cmaps, variation sequences, vertical metrics, bitmaps, color glyphs and variable advances. |
| `cmap.tsv` | `nominal_glyph` of every codepoint of a range (hex, inclusive): how many the font maps, then a hash over each mapped codepoint and its glyph. Some ranges are past Unicode, and past the 21 bits the charmap cache holds. |
| `variants.tsv` | `variation_glyph` for a selector (hex) and every codepoint of the ranges of `cmap.tsv` and `5200..9fff`: the count and the hash as in `cmap.tsv`. A selector without glyphs has no row, but every font has one for `fe00`. |
| `metrics.tsv` | Per scale (`x y`): the font's units per em and `apply_trak`, then a hash per 32 of the sampled glyphs, over each glyph's horizontal and vertical advance, vertical origin (x, y), and extents (1 and the four fields, or 0 for none). The samples are every `max(num_glyphs / 128, 1)`-th glyph, then `num_glyphs`, `num_glyphs + 7`, `ffff`, `10000`, `ffffff` and `ffffffff`. |
| `gdef.tsv` | `has_gdef gsub_len gdef_len` of the cache; `has_glyph_classes` and the number of mark glyph sets; whether GDEF has a variation store and whether the instance uses it; hashes of `glyph_props`, and of `glyph_class` with `glyph_mark_attachment_class`; a hash of `is_mark_glyph` (one byte each) per set, and for one set past the last. The glyphs are the first 4096, then `num_glyphs`, `ffff`, `10000` and `ffffffff`. |
| `layout.tsv` | The answers of GSUB or GPOS (below), or for `-` which tables the font has: `gsub`, `gpos`, and what `layout_tables` yields. A result longer than 1200 characters is `#` and its length, `:` and the hash of its bytes. |
| `mark_sets.tsv` | `MarkSet::new` of a seeded random coverage table (hex; all formats, some unsorted, cut short or of an unknown format) with a work budget: the bitmap (`page`, its bias and words, or `digest` and its masks, both hex) or `exhausted`, the work left, glyphs, and per glyph what the bitmap answers (`?` when it can't tell) and what the coverage does. |
| `anchors.tsv` | `resolve_anchor` of a random anchor table (hex) with an item variation store (hex, `-` for none) at a normalized coordinate (2.14 bits): the bits of x and y. |
| `gdef_blocklist.tsv` | `is_gdef_blocklisted` of the GDEF, GSUB and GPOS lengths: the 40 listed fonts and lengths next to theirs. |

The queries of `layout.tsv`:

- `lookups`: `lookup_count`, then the properties (hex) of each lookup and of
  one past the last;
- `variations`: the selected feature variation record, whether the font has
  lookup variations and whether this table does;
- `features`: each feature's tag and lookup indices (`tag:1,2;`), and one past
  the last;
- `substitutions`: `record:feature:` and the lookup indices of each feature
  the first three feature variation records replace;
- `feature_index`, `scripts` (`found:index:tag`): for the test's lists of
  tags;
- `languages`: per script, and one past the last, `select_script_language` for
  the test's lists of tags;
- `language_features`: per script, and one past the last, for its default
  language, languages 0 and 1 and a missing one: the required feature, then
  `find_language_feature` of the test's tags.

`fonts/SimpArabicTest.ttf` and `fonts/TradArabicTest.ttf` are
`harfrust/tests/fonts/in-house/` of github.com/harfbuzz/harfrust at tag
0.15.0, unchanged; the published crate leaves them out. The unit tests of
`src/shaper_font.rs` read them.

## Oracle

`fonts.tsv` is kept by hand (`shasum -a 256 <path>`). The oracle, the Rust
program that wrote these files, is not in this tree.
