# read_fonts variation goldens

What read-fonts 0.46.0's shared variation code (`tables::variations`)
computes for the item variation stores, delta set index maps and tuple
variation data of every font of the shared corpus (`../README.md`), three
variable macOS fonts, and synthesized edge cases.
`port__tables__variations__goldens_match_read_fonts`
(`../../tables_variations_test.odin`) builds the same text through this
package and compares it exactly.

## Files

| File | What it holds |
| --- | --- |
| `<font>.ivs.txt` | fvar's axis count; for HVAR, VVAR and MVAR, the table's item variation store (format, every region, every subtable with each row's deltas up to 160 and one past them) and each delta set index map (its fields, entry format, and `get` over every index, three past the count and four high ones); then for a set of coordinates, the scalars `compute_scalars` writes and each row's `compute_delta` plain, with all the scalars and with half of them. Errors are read-fonts' Display text. |
| `<font>.tuples.txt` | fvar's axis count; for gvar, the first 24 glyphs' tuple variation data: each tuple's peak, intermediate region, point numbers, deltas and scalars (fixed and `f32`) at each coordinate set, and the active tuples with and without gvar's shared scalars; the same for cvar. |
| `system-fonts.sha256` | The SHA-256 of `<font>.ivs.txt` and `<font>.tuples.txt` for each macOS font (`../README.md`). |
| `synth-store-*.bin`, `synth-store-*.ivs.txt` | Synthesized item variation stores (two axes, a straddling region and one whose peak is outside its range, short- and long-word subtables, a null subtable; truncations of it; zero deltas with a bad leading or trailing region index; a region list offset past the end) and their dumps. |
| `synth-map-*.bin`, `synth-map-*.map.txt` | Synthesized delta set index maps (each entry size and several inner bit counts in both formats, empty, short data, bits outside the masks, an unknown format, a truncated header) and their dumps. |

The macOS fonts are `system-sfarmenian.ttf` (gvar, HVAR, MVAR),
`system-notosansnagmundari.ttf` (gvar, HVAR) and `system-skia.ttf` (gvar),
used only when their SHA-256 matches the recorded one; the test skips a
missing or different one, and logs it.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another read-fonts version, or
when a font joins the corpus.
