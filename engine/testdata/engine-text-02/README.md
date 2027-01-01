`shaper.txt` is what mln_engine's `Shaper` (crates/core/engine/src/text/shaper.rs) makes of 14 fonts at 18 weights and
styles: which glyphs it maps characters to, how it shapes six texts in each direction and in three languages, and the
metrics and bitmaps of the glyphs (FNV-1a hashes of the pixels). Floats are their bits. text_shaper_test.odin replays
it line by line:

- `font <path> <weight> <italic> <valid>`: opens the font; the lines below are its.
- `maps <code point> <glyph>`: `shaper_glyph_of`.
- `glyph <code> <width> <height> <left> <top> <advance> <bitmap size> <bitmap hash>`: `shaper_atlas_glyph` at the default scale.
  A color glyph's line goes on with the bits of its texture scale across and down and its paint, in hex.
- `text <direction> <language or -> <code points>`, then
  `shape <code>:<cluster>:<flags>:<x offset>:<y offset>:<advance> ..`: `shaper_shape`.

`color.txt` holds what it makes of the color glyphs of 20 fonts, at the scales 1 and 4:

- `font <path> <weight> <italic> <palette>`: opens the font with its first palette (`first`), its first for light
  backgrounds with the color 0 replaced (`light`), its first for dark ones with the colors 1 and 900 replaced (`dark`), or
  its palette 2 (`2`).
- `color <scale> <code> <width> <height> <left> <top> <advance> <bitmap size> <texture scale> <paint> <sums>`:
  `shaper_atlas_glyph`. The sums are those of the bitmap's red, green, blue and alpha.

The oracle, the Rust program that wrote these files, is optimized as mln-rs ships.
