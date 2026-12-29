# skrifa goldens: what the autohinter reads

What skrifa 0.49.0's automatic hinter reads from a corpus of fonts through its
`FontContext`, `Outline` and `Shaper`, built as mln-rs's `Cargo.lock` builds it
with overflow checks off. The `port__outline__autohint__context__golden__*`
tests in `../../outline_autohint_context_test.odin` build the same text through
this package and compare it exactly.

## Corpus

`golden_corpus` in the test and `CORPUS` in the oracle's `src/port_oracle.rs`
list the same fonts in the same order: fixtures of `crates/core/engine`, three
Noto Sans subsets of `tools/render-test`, damaged copies of some, and fonts of
read-fonts' and skrifa's own tests checked in under this package's and
read_fonts' `testdata/`. Each face is read at its default location and, if it
has a `wght` axis, at `wght=700`.

## Files

| File | What it holds |
| --- | --- |
| `contexts.tsv` | Per font, face and location: the glyph count, em size, style, pitch, symbol flag, number and FNV-1a hash of the character mappings, whether it has `GSUB` and `GDEF`, the lookup count and the coordinates. |
| `outlines.tsv` | Per sampled glyph, `unscaled`: the advance width, then the advance, the number and hash of the points and the contours holding the highest and lowest one; `jit` and, for every fourth glyph, `aot`: the overlap flag, em size, advance, orientation, contours and points (`fx,fy,flags,in_dir,out_dir,u,v,next,prev`) after analysis with each quirks mode; `freetype` and `harfbuzz` for every fourth glyph: the path at 24 ppem in each contour start style. `f32`s are IEEE bit patterns. |
| `shaping.tsv` | Per style that the font maps any character of, `nominal` or `best`: the glyphs of its standard and blue characters in each shaping mode; `coverage`: the styles assigned from `GSUB`, and the raw glyph styles as `count*style` runs. |
| `gsub.tsv` | What a `Shaper` makes of made-up `GSUB` tables of every lookup type and format, 16-bit and 24-bit, some damaged: the subtables are those of `../../../harfrust/testdata/ot-lookup-02/tables.tsv`, under random scripts, features and feature variations. Per table and location: the table and the `GDEF` with its variation store in hex, the coordinates, the lookup count, the clusters of ten styles where a feature changes them, then per style covered whether it was assigned and the FNV-1a 64 of all glyphs' raw styles if they changed. Read by `port__outline__autohint__shape__golden__gsub_tables_match_skrifa` in `../../outline_autohint_shape_test.odin`. |
| `fonts/` | `MOSTLY_OFF_CURVE` and `STARTING_OFF_CURVE` of the unpublished `font-test-data` crate, copied unchanged from <https://github.com/googlefonts/fontations> at tag `read-fonts-v0.46.0` (`font-test-data/test_data/ttf/{mostly_off_curve,starts_off_curve}.ttf`). |

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.
