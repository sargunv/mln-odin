# read_fonts goldens: model-varc-01 (drawing variable composites)

What read-fonts 0.46.0 draws from `VARC` composites
(`model::glyph::outline::varc`), built as `../README.md` says (default
features, overflow checks off).

## Files

| File | What it holds | Test |
| --- | --- | --- |
| `fonts/varc-6868.ttf`, `fonts/varc-ac00-ac01.ttf`, `fonts/varc-ac01-conditional.ttf`, `fonts/varc-delta-precision.ttf`, `fonts/varc-static-gvar.ttf`, `fonts/material_symbols_subset.ttf` | The `font-test-data` fonts read-fonts' tests read as `varc::CJK_6868`, (none), `varc::CONDITIONALS`, `varc::DELTA_PRECISION`, `varc::STATIC_GVAR` and `MATERIAL_SYMBOLS_SUBSET`. The crate is not published: they are copied unchanged from the fontations repository at tag `read-fonts-v0.46.0` (`font-test-data/test_data/ttf/`). | The ported Rust tests of read-fonts' `model` modules |
| `<font>.model-varc.txt` | The composites of each `varc-*` font above and of `../varc-01/synth-varc-*.ttf`. | `port__model__glyph__outline__varc__fonts_match_read_fonts` |
| `fonts/synth-varc-cff2-axes.otf`, `fonts/synth-varc-gvar-extended-axes.ttf` | Fonts the oracle writes without `fvar`, whose axes only the variation store of `CFF2` or an extended `gvar` counts, with a case of `cases.bin` that sets them. | `port__model__glyph__outline__varc__fonts_match_read_fonts` |
| `fonts/synth-varc-cid.otf` | Leaves from the CID-keyed font of `../model-outline-01/`, one with a font DICT that cannot be read. | `port__model__glyph__outline__varc__fonts_match_read_fonts` |
| `mutants.txt` | For each font of `mutant_fonts`, the FNV-1a 64 of the same dump of 48 mutants: the font cut short, or with one to four bytes overwritten, half of them near the start of a table (`mutant` in the oracle's `src/lib.rs`, `golden_mutant` in `../../golden.odin`). | `port__model__glyph__outline__varc__mutants_match_read_fonts` |
| `cases.bin` | `VARC` tables the oracle synthesizes: a big-endian `u32` count, then each table's name (a length byte and the text) and data (a big-endian `u32` length and the bytes). One table per edge of the walk: every transform field alone and nested, their deltas, axis lists (one that repeats an axis, one past the font's axes, a negative index, an empty one), locations reset and inherited through nesting, every condition format, deltas the store lacks or no store at all, truncated records, cycles, and the depth and edge limits (64 and 65 levels, 2048 and 2049 edges). Then 48 random ones. | (read by the `cases_match_read_fonts` tests) |
| `cases.<base>.model-varc.txt` | Glyph 0 of each table of `cases.bin` as the `VARC` table over the other tables of a base font, whose glyphs are the leaves: `fraction` (`glyf`, no axes), `material_symbols_subset` (`glyf` with `gvar`, four axes), `cjk-vf` (`CFF2`, one axis) and `NotoSansJP-Regular.subset` (CID-keyed `CFF`, `../cff-02/`). | `port__model__glyph__outline__varc__cases_match_read_fonts__{glyf,gvar,cff2,cff}` |

A dump has a `location` line for each location it draws at (the default,
then, for a font with axes, 0.5, 1 and -1 on every axis, and a mix) with
`OutlineGlyphs::source`. Then, for each composite:

- `glyph <gid> size=<n>`: `required_memory_size`;
- `units`, `16` and `37.5`: the result of a draw in font units and at those
  sizes, and the commands the sink received before it returned: their count,
  then, for a draw in font units of at most 24, the commands (`M`, `L`, `Q`,
  `C` and `Z` with the bits of their coordinates), else the FNV-1a 64 of
  their text;
- `extents`: `OutlineGlyph::extents`, which draws in floating point;
- `buffers`: draws into the caller's memory, filled with `0xAA`, at offsets
  0, 1 and 7 from an eight-byte boundary: with exactly the bytes the draw
  uses, then with one byte less, and last with none. `same` is a draw equal
  to `units`.

Floats are written as their bits, every NaN as `NaN`. Errors are read-fonts'
Display text.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another read-fonts version.
