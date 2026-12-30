# harfrust Indic shaper goldens

What harfrust 0.16.2 (default features, read-fonts 0.47.0, as mln-rs's
`Cargo.lock` builds them) does in `src/ot/shaper/indic.rs`,
`indic_table.rs`, `syllabic.rs` and `machine_cursor.rs`.
`../../shape_test.odin` runs the same rows through this package and compares
every value exactly.

Fonts are named as in `../fonts.tsv` and `fonts.tsv`. A row whose system font
is missing or has another SHA-256 is skipped, with a log line. A system font's results are
their SHA-256 (`../README.md`). Fields are
separated by tabs; `-` stands for a value that is not set.

## Files

| File | What it holds |
| --- | --- |
| `fonts.tsv` | More fonts, in the format of `../fonts.tsv`: fonts with Indic GSUB lookups and no `morx` table, as with one harfrust shapes with AAT instead of the Indic shaper. Kept by hand (`shasum -a 256 <path>`); their paths are also in the oracle. |
| `categories.tsv` | `get_categories` of every code point through `11ffff`: the first code point (hex) of each run of one result, its category and its position. |
| `compose.tsv` | The shaper's `decompose` hook of every code point in `900..dff` (`decompose`, code point, first and second part) and its `compose` hook of every pair whose second character is in the first's block of 80 (hex) (`compose`, first, second, result), all in hex. What is not listed is Rust's `None`. |
| `cursor.tsv` | `MachineCursor`: items (`1` is included, `0` is not, `2` is when a `0` follows), moves (`+n`, `-n`, `+=n`, `-=n`, `end`), then the index of a new cursor and after each move. |
| `plans.tsv` | `IndicShapePlan::new` for a font and script: the configuration's script, virama (hex), `reph_pos reph_mode blwf_mode` as Rust's discriminants, `has_old_spec is_old_spec`, the lookup ranges of `rphf pref blwf pstf vatu`, their `zero_context`, the 17 masks (hex), and `consonant_position_from_ot` (hex digit) of every code point of the virama's block of 80 (hex), `.` where the font has no glyph. |
| `reorder.tsv` | `initial_reordering` and `final_reordering`: see below. |
| `shape_random.tsv` | Whole shaping, in the format of `../shape_random.tsv`; repeated ranges make their characters likelier. All fonts at their default position. |

### `reorder.tsv`

Each row runs both passes on a buffer with the Devanagari plan of
`noto-sans-devanagari.ttf`, changed as the row says:

1. the index of the configuration in `INDIC_CONFIGS`, whose script the buffer
   has;
2. the configuration's virama (hex), `is_old_spec`, every feature's
   `zero_context`, whether the `rphf` lookups stand in for the `pref` lookups
   the font lacks, and whether the buffer has the flag
   `DO_NOT_INSERT_DOTTED_CIRCLE`;
3. the 17 masks (hex);
4. the buffer before `initial_reordering`: its scratch flags (hex), then its
   glyphs, each `glyph_id:mask:cluster:vars[0]:vars[1]` (all but the cluster in
   hex);
5. what `initial_reordering` returns, then the buffer after it;
6. the buffer before `final_reordering`, some of its glyphs substituted,
   ligated or multiplied as the features between the two passes would;
7. the buffer after `final_reordering`.

The rows come from a seeded generator in the oracle; each is complete by itself. Together they
take every branch of the two passes but those no input reaches.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.
