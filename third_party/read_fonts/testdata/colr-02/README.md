# read_fonts COLR paint-table goldens

What read-fonts 0.46.0's COLR tables PaintGlyph through PaintComposite
(`generated/generated_colr.rs`: the glyph, colr-glyph, transform, translate,
scale, rotate, skew and composite paints, `Affine2x3`, `VarAffine2x3` and
`CompositeMode`, ported in `../../generated_colr_2.odin`) read, through every
accessor. `../../generated_colr_2_test.odin` builds the same text through this
package and compares it exactly.

The shared corpus (`../README.md`) has no COLR table but in the two COLRv1
test fonts of `../colr-01/`, so those are the fonts read here; the COLR dump
of every corpus file is in `../colr-01/`.

## Files

| File | What it holds | Test |
| --- | --- | --- |
| `colr_1.ttf.paints.txt`, `colr_1_variable.ttf.paints.txt` | Every paint reachable from the font's base glyph list and layer list, once each, by its position in the COLR table, depth first through the child paints of these tables; each of these paints with every field, every byte range, its minimum range and bytes, its resolved children and `resolve_offset` at 0, 1 and its data length. | `port__tables__colr__font_paints_match_read_fonts` |
| `synth.txt` | Each table read from synthesized bytes (each `case` line names the table and gives the bytes in hex): patterned bytes cut short, whole and longer; offsets to a solid paint and a transform past the table, the transform cut short, and offsets to the table itself, to its end and past it. Then `CompositeMode::new` and `Scalar::from_raw` of every raw byte, with `to_raw` and the order against the default, and the defaults of `CompositeMode`, `Affine2x3` and `VarAffine2x3`. | `port__tables__colr__paint_tables_match_read_fonts` |

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another read-fonts version.
