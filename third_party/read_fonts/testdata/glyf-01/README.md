# glyf-01 goldens

These files record what read-fonts 0.46.0 reads from the `glyf` and `loca` tables. The build matches
`../README.md`: default features, with overflow checks off. The golden tests in
`../../tables_glyf_test.odin` build the same text through this package. They compare it exactly, using
`golden_expect`.

| File | What it holds | Test |
| --- | --- | --- |
| `<font>.glyf.txt` | Covers each font of each corpus file. It records the `head` loca format, then the `loca` table (`len`, `all_offsets_are_ascending` and every `get_raw`). Next comes each glyph that `Loca::get` and `Loca::get_glyf` reach: its header, `SimpleGlyph` points (`points`, plus `read_points_fast` for `i32`, `f32`, `F26Dot6` and `Fixed`, run-length encoded as `item*count`), and `CompositeGlyph` components, glyphs and flags, and instructions. Each glyph also records its `MinByteRange` and field byte ranges. macOS system fonts, and fonts over 64 KiB, fold their glyph lines into `block a..b fnv=<FNV-1a 64>` lines, each covering 256 glyphs. | `port__tables__glyf__glyphs_match_read_fonts` |
| `system-fonts.sha256` | The SHA-256 of `<font>.glyf.txt` for each macOS font (`../README.md`). | `port__tables__glyf__glyphs_match_read_fonts` |
| `edges.txt` | Glyph records, each read as `Glyph`, `SimpleGlyph` and `CompositeGlyph`. The records are: read-fonts' own test buffers; glyphs of `fraction.ttf` truncated at their first bytes, every 13th byte, around their field ends and at their last bytes; and 240 pseudo-random records from a fixed xorshift64* seed. Then come synthesized `loca`/`glyf` pairs, in short and long format, with descending, out-of-range and empty entries. Each input appears as hex on its `input` or `loca_input` line, and the Odin test reads it back from there. | `port__tables__glyf__edges_match_read_fonts` |
| `flags.txt` | Covers `SimpleGlyphFlags` and `PointFlags` for every byte, and `CompositeGlyphFlags` for each single bit and selected patterns (`bits`, `from_bits`, `from_bits_truncate`, `Debug` and complement). Also covers the `PointMarker` operations, plus `Anchor::compute_flags` and `Transform::compute_flags` over edge values. | `port__tables__glyf__flags_match_read_fonts` |
| `point-coord.txt` | Lists the `PointCoord` impls of `F26Dot6`, `Fixed`, `i32` and `f32` (`from_fixed`, `from_i32`, `to_f32`, `midpoint`) over edge values. Floats are written as their bits. | `port__tables__glyf__point_coords_match_read_fonts` |

The test skips a system font that is missing or whose hash differs.

## Oracle

It reads the corpus fonts, including `testdata/fonts/synth-*`, which the `lib` binary writes.
