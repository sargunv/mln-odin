# harfrust shape-01 goldens

What harfrust 0.15.0 (default features, read-fonts 0.46.0, as mln-rs's
`Cargo.lock` builds them) does in `src/fallback.rs` and `src/shape.rs` where
`../shape_cases.tsv` and `../shape_random.tsv` do not look: the fallback
positioning run directly on given glyphs, and shaping with every option a
buffer and `ShapeOptions` have, which mln-rs leaves at their defaults.
`../../shape_test.odin` runs the same rows through this package and compares
every value exactly.

Fonts are named as in `../fonts.tsv`, at the default variation position. A row
whose system font is missing or has another SHA-256 is skipped, with a log
line. A system font's results are
their SHA-256 (`../README.md`). Fields are separated by tabs; `-` stands for a value that is not set.

## Files

| File | What it holds |
| --- | --- |
| `recategorize.tsv` | `recategorize_marks`: for a range of code points (hex), `class:new_class` for every modified combining class (0 to 255) of a nonspacing mark that it changes. |
| `fallback.tsv` | `position_marks` (`marks`) or `fallback_spaces` (`spaces`): the font, its x and y scale, the buffer's direction, the plan's direction and script, `adjust_offsets_when_zeroing`, then the glyphs before and after, each `glyph_id:mask:cluster:vars[0]:vars[1]:x_advance:y_advance:x_offset:y_offset` (mask and vars in hex). |
| `options.tsv` | `shape`: the font, its scales, the buffer's direction, script, language, flags (hex), cluster level, invisible glyph, not-found variation selector glyph, pre-context (outward) and post-context (hex code points), the features (`tag:value:start:end`), the point size, the supplied plan's `direction:script`, the text (hex code points, one per cluster), then each output glyph as `glyph_id:mask:cluster:x_advance:y_advance:x_offset:y_offset`, or `error: ` and the error's text. A supplied plan has the buffer's language and the row's features. |

The `marks-random-*` and `random-*` rows come from a seeded generator in the
oracle; each row is complete by itself.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree. A
debug build also checks the crate's debug assertions and integer overflow on
every row.
