# read_fonts font model goldens

What read-fonts 0.46.0's `model::Font` (`src/model/font.rs`, `src/model/variation.rs` and
`src/model/attribute.rs`) says of a font, built as `../README.md` says (default features, overflow checks
off). `port__model__font__corpus_matches_read_fonts` and `port__model__font__patched_axes_match_read_fonts`
(`../../model_font_test.odin`) build the same text through this package and compare it exactly.

## Files

| File | What it holds |
| --- | --- |
| `<font>.model.txt` | For each font of the shared corpus (`../README.md`), each font of `other_fonts` (fonts under `../`, then this directory's `fonts/`) and the engine's `tests/fixtures/bare.cff`: the file's length and FNV-1a 64, then the dump of `Font::new` at every face index up to the font count (at most 64) and one past it (`none` where it fails), and, where face 0 has a `CFF ` table, of that table alone as a standalone CFF font at indices 0 and 1. |
| `system-fonts.sha256` | The SHA-256 of `<font>.model.txt` for each macOS font (`../README.md`). |
| `cjk-vf-<axis>.otf.model.txt` | The same dump of the engine's `tests/fixtures/cjk-vf.otf` with its one axis replaced as `crates/core/engine/src/text/tests/weight.rs` replaces it (`patched_axes`): `ital`, `slnt` and `wdth` axes and inverted ranges. |
| `attributes.txt` | `Font::default_attributes` of `cjk-vf.otf` with every `usWidthClass`, edge weights, `fsSelection` and `macStyle` bits, with and without `post`, `OS/2` and `head`; and of `../type1-01/fonts/mm-font-info.pfa` with other `/Weight` names, italic angles and axis names, whose axes are listed too. `port__model__attribute__attributes_match_read_fonts` compares it. |
| `builder.txt` | An instance of three fonts for each way to set a builder's location after each other one, as `set_variations` and `set_coords` write over what the builder held. `port__model__font__builders_set_twice_match_read_fonts` compares it. |
| `mutants.txt` | For each font of `mutant_fonts`, the FNV-1a 64 of the same dump of 48 mutants: the font cut short, or with one to four bytes overwritten, half of them near the start of a table (`mutant` in the oracle's `src/lib.rs`, `golden_mutant` in `../../golden.odin`). `port__model__font__mutants_match_read_fonts` compares it. |
| `fonts/*.ttf` | font-test-data's `AMSTELVAR_AVAR2_A`, `MPLUS1CODE_VERTICAL_SUBSET` and `NAMES_ONLY`, which the ported unit tests read (with fonts of `../model-font-01`, `../model-charmap-01`, `../model-varc-01`, `../model-outline-01`, `../cff-01`, `../cff-02` and `../type1-01`). font-test-data is not published: they are copied unchanged from the fontations repository at tag `read-fonts-v0.46.0` (`font-test-data/test_data/ttf/`). |

A font's dump gives its kind, glyph count, units per em, whether it relies on its hints (asked twice), and
its CIDs; its axes, named instances and default attributes; and then, for each location below, the
instance's normalized coordinates (2.14 bits) and layout feature variations, and for a list of variations
also what `Axes::filter` keeps of it and the attributes there. Every `f32` is its IEEE bits. The locations
are:

- the settings mln-rs's `text/weight.rs` builds for eight weights, upright and italic;
- each of the first eight axes at its ends, its default, halfway between them and 100 beyond them;
- every axis at its maximum, every axis at its minimum in reverse order, and the maxima with an unknown
  axis and repeated axes after them;
- lists of 0 to 70 normalized coordinates;
- each of the first sixteen named instances and one past the last, alone and with overrides after an
  earlier setting, and the builder such an instance gives.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another read-fonts version, or when a font joins the
corpus or `other_fonts`.
