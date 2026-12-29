# harfrust Arabic shaper goldens

What harfrust 0.15.0 (default features, read-fonts 0.46.0, as mln-rs's
`Cargo.lock` builds them) does in `src/ot/shaper/arabic.rs`,
`arabic_fallback.rs`, `arabic_pua.rs` and `arabic_table.rs`.
`../../shape_test.odin` runs the same rows through this package and compares
every value exactly.

A font is named as in `synthetic.tsv`, `../fonts.tsv` or `fonts.tsv`. A row
whose system font is missing or has another SHA-256 is skipped, with a log
line. A system font's results are
their SHA-256 (`../README.md`). Fields are separated by tabs. A buffer is its scratch flags (hex), then
its glyphs, each `glyph_id:mask:cluster:vars[0]:vars[1]` (all but the cluster in
hex). A position is `x_advance:y_advance:x_offset:y_offset:attach_chain:attach_type`.

## Files

| File | What it holds |
| --- | --- |
| `tables.tsv` | `joining`: the first code point (hex) of each run of one joining type through `11000f`, its type in the table and its type once the general category decided `X` ones, as `ArabicJoiningType` numbers them. `pua`: every character that either private use map has, and what the simplified and the traditional map give it (hex, 0 for none). |
| `serialize.tsv` | The lookups that the fallback serializes: kind, flags, the mappings (`glyph:substitute`) or ligatures (`first+second:ligature`), the bytes in hex. The `_many` kinds make as many mappings (`i` to `i ^ 1`) or ligatures (`i / per_set`, `i + 1`, .. to `i`) as the third field says and hold the bytes' length and 64-bit FNV-1a hash, `-` for Rust's `None`: sizes around where a 16-bit count or offset overflows. |
| `synthetic.tsv` | Small fonts built to take each branch of the shaper, as their bytes in hex: with all, some or none of the presentation forms, with forms that share a letter's glyph or are at glyphs past 65535, with the glyphs of Windows-1256; with `GSUB` features (each adds another multiple of 1000 or 2000 to a glyph, so a glyph ID tells which applied); with an `stch` feature that makes tiles of several widths. |
| `fonts.tsv` | More system fonts, in the format of `../fonts.tsv`: fonts with Arabic and no `morx` table, as with one harfrust shapes with AAT instead of this shaper. Kept by hand (`shasum -a 256 <path>`); their paths are also in the oracle. |
| `plans.tsv` | Per font and script: the shaper's `mask_array` (hex), `do_fallback` and `has_stch`; the plan's `GSUB` stages, each whether it ends in a pause, then its lookups; whether the font has the Windows-1256 signature; and the font's fallback lookups, each its mask, its lookup properties and its two digests. |
| `joining.tsv` | `setup_masks` with one bit per action: script (`-` for none), whether the buffer asks for `PRODUCE_UNSAFE_TO_CONCAT` and `PRODUCE_SAFE_TO_INSERT_TATWEEL`, the text before and after (nearest first, hex, `-` for none), the buffer before and after. |
| `reorder.tsv` | The `reorder_marks` hook: start and end, the buffer before, the buffer after. |
| `stretch.tsv` | `record`: the pause after `stch`, with whether the font has the feature, the buffer before and after. `stretch`: the `postprocess_glyphs` hook on the font `arab-stch`, with the scale, the direction and the buffer's maximum length, the buffer and its positions before, whether the buffer is successful, and the buffer and its positions after. |
| `fallback.tsv` | The pause that applies the fallback lookups: font, script, the buffer before, what the pause returned, the buffer after. In a system font's buffer before, a glyph is its character, `u+<hex>`, or `0` for none. |
| `shape_random.tsv` | Whole shaping, in the format of `../shape_random.tsv`; repeated ranges make their characters likelier. All fonts at their default position. Mongolian goes through `use_.rs`, which joins with this shaper's code. |

The rows come from seeded generators in the oracle; each is complete by itself. Together they
take every branch of the four files but those that no input reaches.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree. `golden.rs`, and
`access_arabic.rs` and `access_fallback.rs`, through which it calls the private procs of
`arabic.rs` and `arabic_fallback.rs`.
