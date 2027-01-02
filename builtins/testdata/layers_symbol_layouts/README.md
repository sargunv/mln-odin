What the symbol layer's own Rust sources make of generated tiles.

`layouts.txt` holds tiles laid out through `mln_engine::bench::TileLayout`. A `case` line has the case's number and name,
the tile (overscaled zoom, z, x, y) and how many zooms up the ancestor is that the tile is cut from (0: it isn't cut).
`style` is the style, and `feature` lines are the features of the tile, or of its ancestor: the id, the number of
properties and each one's name and value (`u`, `i`, `d` or `s` before it for its type; in a string `_` is a space and `|`
a line break), then `P`, `L` or `A` for points, lines or a polygon, the number of parts (lines or rings), and each part's
number of points and those. A `bucket` line has a layer's id, how many bytes its bucket is on the wire (`mln_wire`,
without a context), their FNV-1a and its number of symbols; or `none`.

A `shape` line, before a case's buckets, is a text that the layout asks a font face to shape, and its shaping, which is
made up: the face's number (1000 and up in the style's order, 65535 for the device's fonts, whose glyphs are of face
2000), 1 where it stands upright or 0, the number of names in the font stack and those, the text, the number of glyphs,
and each one's code, offsets and advance, then `-` for a glyph that no font has, or `+` and its place in the atlas (x, y,
w, h) and its metrics (width, height, left, top, advance, and 1 at double resolution). Glyph `i` of
`n` comes from the character `i * characters / n` of the text. The faces at `local://fallback`
and `local://system` stand for an app's fallback face and the device's fonts.

The styles draw text and icons at points, in polygons and along lines: labels in Latin, Arabic, Devanagari, Chinese and
Japanese, of formatted sections with images, transformed, wrapped, vertical, with variable anchors, and fitted icons,
with sizes, offsets, fonts and sort keys by feature and by zoom, and filters that read the camera, on Mercator and on the
globe. The styles `faces`, `fallback` and `device` draw text with font faces, with an app's faces after them, and with
no glyph PBFs; the styles `state` read the global state. The glyphs of glyph PBFs are those of
tools/render-test/testdata/style-spec/assets/glyphs.

layers_symbol_layout_test.odin reads it, and under `PORT_LAYOUTS_OUT=<dir>` writes each bucket's bytes to
`<dir>/<case>-<layer>.bin`, as the oracle does.

The Rust program that wrote these files is not in this tree. It is an optimized build of the Rust files, over a copy of
the crates whose `TileLayout` numbers the font faces and makes up their shaping.
Since mln-rs ab6300735 a glyph's vertices have its planes and the height of one in place of a pixel offset, only a glyph
of the glyph atlas has the lowest bit of its packed size, and a distance field within a text makes the bucket's images
take the text's color. The hashes are of the buckets that this tree lays out with those rules: by the rules before, it
lays out the bytes that the Rust program hashed.
