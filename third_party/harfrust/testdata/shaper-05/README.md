# harfrust Hangul, Thai and Hebrew shaper goldens

What harfrust 0.16.2 (default features, read-fonts 0.47.0, as mln-rs's
`Cargo.lock` builds them) does in `src/ot/shaper/hangul.rs`, `thai.rs` (Thai
and Lao) and `hebrew.rs`. `../../shape_test.odin` runs the same rows through
this package and compares every value exactly.

A font is named as in `synthetic.tsv`, `../fonts.tsv` or `fonts.tsv`. A row
whose system font is missing or has another SHA-256 is skipped, with a log
line. Fields are separated by tabs. A buffer is its scratch flags (hex), then
its glyphs, each `glyph_id:mask:cluster:vars[0]:vars[1]` (all but the cluster in
hex).

## Files

| File | What it holds |
| --- | --- |
| `synthetic.tsv` | Small fonts built to take each branch of the shapers, as their bytes in hex: with some or none of the syllables, jamo, tone marks and U+25CC; with the Windows, the Mac, both, some or none of the Thai private-use glyphs; with the Hebrew presentation forms or not. The `GSUB` features (`ljmo`, `vjmo`, `tjmo`, `calt`) each add another multiple of the number of mapped glyphs to a glyph, so a glyph ID tells which applied. |
| `fonts.tsv` | More system fonts, in the format of `../fonts.tsv`: fonts with Hangul, Thai or Hebrew and no `morx` table, as with one harfrust shapes with AAT instead of these shapers. Kept by hand (`shasum -a 256 <path>`); their paths are also in the oracle. |
| `preprocess.tsv` | The `preprocess_text` hook: font, script (`Hang` is the Hangul shaper, `Thai` and `Laoo` the Thai one), whether the buffer has the flag `DO_NOT_INSERT_DOTTED_CIRCLE` and how many glyphs its `len` counts past the last, the buffer before, then whether the hook returned `Some`, whether the buffer is successful, the operations used, `idx`, `out_len` and `len`, and the buffer after. |
| `masks.tsv` | The Hangul shaper's `setup_masks` hook: font, the buffer before, whose glyphs have each jamo feature, and the buffer after. |
| `compose.tsv` | The Hebrew shaper's `compose` hook: the plan's `has_gpos_mark`, first, second and result (hex), of every pair of a character in `41..5a`, `590..5ff` or `fb1d..fb4f` and one in `300..30f` or `590..5ff`. What is not listed is Rust's `None`. |
| `reorder.tsv` | The Hebrew shaper's `reorder_marks` hook: start and end, the buffer before, the buffer after. |
| `shape_random.tsv` | Whole shaping, in the format of `../shape_random.tsv`; repeated ranges make their characters likelier. All fonts at their default position. |

The rows come from seeded generators in the oracle; each is complete by itself. Together they
take every branch of the three files but those no input reaches.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.
