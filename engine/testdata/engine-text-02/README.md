`shaper.txt` is what mln_engine's `Shaper` (crates/core/engine/src/text/shaper.rs) makes of 14 fonts at 18 weights and
styles: which glyphs it maps characters to, how it shapes six texts in each direction and in three languages, and the
metrics and bitmaps of the glyphs (FNV-1a hashes of the pixels). Floats are their bits. text_shaper_test.odin replays
it line by line:

- `font <path> <weight> <italic> <valid>`: opens the font; the lines below are its.
- `maps <code point> <glyph>`: `shaper_glyph_of`.
- `glyph <code> <width> <height> <left> <top> <advance> <bitmap size> <bitmap hash>`: `shaper_rasterize_glyph`.
- `text <direction> <language or -> <code points>`, then `shape <code>:<x offset>:<y offset>:<advance> ..`:
  `shaper_shape`.

The oracle, the Rust program that wrote these files, is optimized as mln-rs ships.
