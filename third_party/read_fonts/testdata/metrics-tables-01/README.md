# read_fonts metrics-table goldens

What read-fonts 0.46.0 reads from the head, hhea/HHEA, vhea/VHEA,
hmtx/HMTX, vmtx/VMTX and maxp/MAXP tables of every font of the shared
corpus (`../README.md`), plus two fonts synthesized for these tables.
`port__tables__metrics_match_read_fonts` (`../../tables_hmtx_test.odin`)
builds the same text through this package and compares it exactly.

## Files

| File | What it holds |
| --- | --- |
| `synth-metrics-a.ttf` | A font with every extended table (HHEA, HMTX, MAXP with a 24-bit glyph count, VHEA with a negative maximum advance and a long-metric count past its VMTX), head flags and mac style with every bit set, maxp version 0.5, and stray bytes after the metrics. |
| `synth-metrics-b.ttf` | A font whose head flags are those of read-fonts' `TINOS_SUBSET` test font (the `flags` test reads it), an hhea count past its hmtx, maxp version 1.5, MAXP version 2.0, and a vmtx of bare side bearings. |
| `<font>.metrics.txt` | Per font of the file: each table's fields, byte ranges and `min_table_bytes`; the `Selected*` getters over each variant; the Display text of each read error; maxp/MAXP read from every truncation up to 40 bytes and the header tables at their minimum size and one byte short; each metrics table read with its header's count, none and one more, and from truncated data, with an FNV-1a hash of `advance`/`side_bearing` (and `GlyphMetricRecords`') over every glyph id below the glyph count plus two, and the values at the ids around each boundary. |
| `system-fonts.sha256` | The SHA-256 of `<font>.metrics.txt` for each macOS font (`../README.md`). |

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another read-fonts version, or
when a font joins the corpus.
