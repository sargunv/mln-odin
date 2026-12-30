# harfrust Khmer and Myanmar shaper goldens

What harfrust 0.16.2 (default features, read-fonts 0.47.0, as mln-rs's
`Cargo.lock` builds them) does in `src/ot/shaper/khmer.rs`, `myanmar.rs`, and
the syllable machines `indic_machine.rs`, `khmer_machine.rs` and
`myanmar_machine.rs`. `../../shape_test.odin` runs the same rows through this
package and compares every value exactly.

Fonts are named as in `../fonts.tsv` and `fonts.tsv`. A row whose system font
is missing or has another SHA-256 is skipped, with a log line. A system font's results are
their SHA-256 (`../README.md`). Fields are
separated by tabs; `-` stands for a value that is not set or an empty list.

## Files

| File | What it holds |
| --- | --- |
| `fonts.tsv` | More fonts, in the format of `../fonts.tsv`: Khmer and Myanmar fonts with GSUB lookups and no `morx` table, as with one harfrust shapes with AAT. Kept by hand (`shasum -a 256 <path>`); their paths are also in the oracle. |
| `machines.tsv` | The syllable machines: see below. |
| `plans.tsv` | A font's plan for a script: the nine masks of `KhmerShapePlan` (hex), then each GSUB stage as `pause\|lookups`: whether the stage ends in a pause proc, and the lookups as `index:` the flags `auto_zwnj auto_zwj random per_syllable` `:mask` (hex). |
| `compose.tsv` | The Khmer shaper's `decompose` hook of the code points `c0..17f`, `900..dff` and `1780..17ff` (`decompose`, code point, first and second part), and its `compose` hook (`compose`, first, second, result) of every pair of `40..17f` and `300..32f`, and of `900..dff` and `1780..17ff` with each character of the first's block of 80; all in hex. What is not listed is Rust's `None`. |
| `reorder.tsv` | The passes between text and the shapers' features: see below. |
| `shape_random.tsv` | Whole shaping, in the format of `../shape_random.tsv`; repeated ranges make their characters likelier. All fonts at their default position. |

### `machines.tsv`

A run of glyphs is written as their categories (decimal), its result as each
glyph's syllable byte (two hex digits, or `-` for an empty run), then `!` when
the machine set the buffer's broken-syllable flag. A row's first field is its
kind:

- `next`: every category the `state` rows go on with;
- `state`: the machine, a shortest run that leads to one of its states, and
  the results of that run and of it followed by each category of `next`; the
  rows together take every transition of every state;
- `random`: the machine, a run and its result.

### `reorder.tsv`

Each row runs the shaper's passes on a buffer of one text:

1. the font, whose plan the passes read, and the script;
2. whether the buffer has the flag `DO_NOT_INSERT_DOTTED_CIRCLE`;
3. the masks the Khmer plan is given (hex);
4. the text (hex code points, one per cluster);
5. the buffer after `setup_masks` and `setup_syllables`: its scratch flags
   (hex), then its glyphs, each `glyph_id:mask:cluster:vars[0]:vars[1]` (all
   but the cluster in hex);
6. the buffer before `reorder_khmer` or `reorder_myanmar`, its characters
   mapped to glyphs and some masks changed;
7. what the pass returns, then the buffer after it.

The rows come from a seeded generator in the oracle; each is complete by itself. Together they
take every branch of the passes but those no input reaches.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.
