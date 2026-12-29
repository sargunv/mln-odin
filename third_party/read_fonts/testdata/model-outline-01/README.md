# read_fonts model outline goldens

What read-fonts 0.46.0's model outlines (`model::glyph::outline`: `src/model/glyph/outline.rs` and
`outline/{glyphs,glyf,cff,type1,unscaled}.rs`, over the source orders of `src/model/glyph.rs`) draw, built as
`../README.md` says (default features, overflow checks off).
`port__model__glyph__outline__goldens_match_read_fonts__corpus` and `..__other_fonts`
(`../../model_glyph_outline_test.odin`) build the same text through this package and compare it exactly.

## Files

| File | What it holds |
| --- | --- |
| `<font>.outlines.txt` | For each font of the shared corpus (`../README.md`), each font of `other_fonts` (fonts under `../` and `fonts/`), and the engine's `tests/fixtures/bare.cff`: the file's length and FNV-1a 64; then for each face (at most 8), at the default location and at the two `locations` (`location` gives the F2Dot14 bits; `location none` where the font does not vary): what `OutlineGlyphs` reports for six source orders and how many glyphs `iter` yields (with an FNV-1a 64 of `<gid>=<source> `); then the first 80 glyphs, the last one and the one past it. A glyph's text is its source, its memory sizes and what its own type reports, its draws at no size, 16 and 13.37 pixels per em with both contour starts, its draws at 20 into caller memory of the size it asks for, half of it and none, its points in font units, and its extents. The first five glyphs are written out; of the rest only an FNV-1a 64 of the text. Floats are IEEE bits; a path or point list is `M`, `L`, `Q`, `C`, `Z`, `[`, `x,y,flags`, `]`. The memory sizes come from the element sizes of the buffers, which the Odin code keeps. |
| `system-fonts.sha256` | The SHA-256 of `<font>.outlines.txt` for each macOS font (`../README.md`). |
| `mutants.txt` | For each font of `mutant_fonts`, the FNV-1a 64 of the same dump of 48 mutants: the font cut short, or with one to four bytes overwritten, half of them near the start of a table (`mutant` in the oracle's `src/lib.rs`, `golden_mutant` in `../../golden.odin`). `port__model__glyph__outline__mutants_match_read_fonts` compares it. |
| `fonts/synth-cid-twelve-fds.otf`, `fonts/synth-cid-twelve-fds.cff` | A CID-keyed `CFF` table the oracle writes, in an SFNT font and on its own: twelve font DICTs, more than a font keeps parsed, each with its own widths, some with a `FontMatrix`, one that cannot be read, and a glyph whose width is negative. |
| `fonts/synth-cff-and-cff2.otf` | The engine's `cjk-vf.otf` with that `CFF` table beside its `CFF2`. |
| `fonts/cubic_glyf.ttf` | font-test-data's `CUBIC_GLYF`, which a Rust test of `unscaled.rs` reads. The crate is not published: it is copied unchanged from the fontations repository at tag `read-fonts-v0.46.0` (`font-test-data/test_data/ttf/`). The tests' other fonts are `../model-font-01/fonts/vazirmatn_var_trimmed.ttf`, `../model-varc-01/fonts/{varc-6868,varc-delta-precision,material_symbols_subset}.ttf`, `../cff-01/noto-serif-display-trimmed.ttf` and `../cff-02/cantarell_vf_trimmed.ttf`. |

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

It reads `../model-metrics-01/fonts/synth-varied-metrics.ttf`, which `model-metrics-01` writes; that oracle reads this
one's fonts, so a change to either's runs both twice. The files need making again when mln-rs moves to another
read-fonts version, or when a font joins the corpus or `other_fonts`.
