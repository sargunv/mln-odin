# harfrust Universal Shaping Engine goldens

What harfrust 0.16.2 (default features, read-fonts 0.47.0, as mln-rs's
`Cargo.lock` builds them) does in `src/ot/shaper/use_.rs`, `use_machine.rs`,
`use_table.rs` and `vowel_constraints.rs`. `../../shape_test.odin` runs the
same rows through this package and compares every value exactly.

Fonts are named as in `../fonts.tsv` and `fonts.tsv`. A row whose system font
is missing or has another SHA-256 is skipped, with a log line. A system font's results are
their SHA-256 (`../README.md`). Fields are
separated by tabs; `-` stands for a value that is not set or an empty list.

## Files

| File | What it holds |
| --- | --- |
| `fonts.tsv` | More fonts, in the format of `../fonts.tsv`: fonts for USE scripts with no `morx` table, as with one harfrust shapes with AAT. Kept by hand (`shasum -a 256 <path>`); their paths are also in the oracle. |
| `categories.tsv` | The USE category (decimal) of every code point up to `11ffff`: a row starts a range, which the next row ends. |
| `machine.tsv` | The syllable machine: see below. |
| `vowels.tsv` | The vowel constraints. `pairs`: a script, the first of 128 code points, and the pairs `a+b` of those 128 that get a dotted circle between them; every other pair stays as it is. `text`: a script, whether the buffer has the flag `DO_NOT_INSERT_DOTTED_CIRCLE`, a text, and the buffer after `preprocess_text_vowel_constraints` in the format of `reorder.tsv`. |
| `plans.tsv` | A font's plan for a script: the repha mask (hex); of a script that joins as Arabic does, the masks (hex) and the flags `do_fallback` and `has_stch` of the Arabic plan in it; then each GSUB stage as `pause\|lookups`: whether the stage ends in a pause proc, and the lookups as `index:` the flags `auto_zwnj auto_zwj random per_syllable` `:mask` (hex). Three `-` for a font whose plan is the default shaper's. |
| `compose.tsv` | The shaper's `compose` hook (first, second, result, in hex) of every pair of `40..17f` and `300..32f`, and of every pair within each block of 128 that starts at 900, 980, b00, b80, c00, c80, d00, d80, 1000, 1b00, 11080, 11100, 11300, 11380, 11480, 11580, 11900, 16100 and 16d00. What is not listed is Rust's `None`. |
| `reorder.tsv` | The passes between text and the shaper's features: see below. |
| `shape_random.tsv` | Whole shaping, in the format of `../shape_random.tsv`; repeated ranges make their characters likelier. All fonts at their default position. |

### `machine.tsv`

A run of glyphs is written as their categories (decimal), with an `m` after
that of a glyph whose character is a mark, its result as each glyph's syllable
byte (two hex digits, or `-` for an empty run; `ff`, which every glyph has
before the machine runs, stays on one no syllable has), then `!` when the
machine set the buffer's broken-syllable flag. A row's first field is its kind:

- `next`: the glyphs the `state` rows go on with;
- `state`: a shortest run that leads to one of the machine's states, and the
  results of that run and of it followed by each glyph of `next`; the rows
  together take every transition of every state;
- `random`: a run and its result.

### `reorder.tsv`

Each row runs the shaper's passes on a buffer of one text:

1. the font and
2. the script, whose plan the passes read;
3. whether the buffer has the flag `DO_NOT_INSERT_DOTTED_CIRCLE`;
4. `-` for the plan's own data, or the repha mask (hex) of data without an
   Arabic plan that replaces them;
5. the text (hex code points, one per cluster);
6. the buffer before `record_rphf`, some of its glyphs marked as substituted,
   ligated or multiplied: its scratch flags (hex), then its glyphs, each
   `glyph_id:mask:cluster:vars[0]:vars[1]` (all but the cluster in hex), where
   the glyph is its character, `u+<hex>`, or `0` for none;
7. the buffer before `record_pref`, with other glyphs marked as substituted;
8. as every font is a system font, the SHA-256 of the results, joined by tabs:
   the buffer after `setup_masks` and `setup_syllables`, after `record_rphf` and
   after `record_pref`, then what `reorder_use` returns and, after a space, the
   buffer after it.

The rows come from a seeded generator in the oracle; each is complete by itself. Those with the
Mongolian or the Adlam font and replaced data run characters of other scripts, as no font gives
a script that does not join lookups for the joining forms.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.
