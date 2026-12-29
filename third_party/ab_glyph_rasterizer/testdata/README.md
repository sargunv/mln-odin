# ab_glyph_rasterizer goldens

What ab_glyph_rasterizer 0.1.10, the version mln-rs's `Cargo.lock` pins,
reports for lines drawn on its coverage grid. `raster_test.odin` draws the
same lines with this package and compares every pixel's alpha bit for bit,
through both `rasterizer_for_each_pixel_2d` and `rasterizer_for_each_pixel`.

`lines.tsv` holds one case per `case` row (name, width, height, and `new` for
a new rasterizer or `reset` for one shared rasterizer reset to the size),
followed by its `line` rows (p0.x, p0.y, p1.x, p1.y as f32 bits in hex) and
one `cov` row: the alpha of each pixel in order, as f32 bits in hex, with
`z<n>` for a run of n zero bits.

| Cases | What they hold | Test |
| --- | --- | --- |
| `glyph/<font>/<glyph id>[/x4]` | Glyphs of mln-rs's test fonts (`crates/core/engine/tests/fixtures`, the render tests' Noto Sans subsets), drawn as `crates/core/engine/src/text/rasterize.rs` draws them: skrifa 0.49.0's hinted outline at 24 ppem, its control box rounded out to whole pixels, overlapping glyphs (`x4`) at four times the size, quads and cubics flattened by mln-rs's own `draw_quad` and `draw_cubic`; one rasterizer reset for each. | `port__raster__glyph_outlines_cover_as_ab_glyph_rasterizer` |
| `edge/<name>` | Hand-written lines: horizontal and within `f32::EPSILON` of it, vertical, degenerate, sub-pixel, one- to many-pixel spans, lines leaving the grid on each side (including indices that wrap into the row above), empty grids, NaN and infinite coordinates, signed zeros. | `port__raster__edge_case_lines_cover_as_ab_glyph_rasterizer` |
| `random/<size>/<n>` | Closed pseudo-random polygons (xorshift64) reaching a quarter of the grid past each side, on grids from 8 x 8 to 64 x 48. | `port__raster__random_lines_cover_as_ab_glyph_rasterizer` |

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree. It
builds with overflow checks off, as mln-rs's release builds do: the crate's
index arithmetic wraps there.

The files need making again when mln-rs moves to another ab_glyph_rasterizer or
skrifa version, or changes how `rasterize.rs` flattens outlines.
