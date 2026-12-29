# read_fonts cmap goldens

What read-fonts 0.46.0 reads from the cmap and DMAP tables of every font of
the shared corpus (`../README.md`), then of the fonts below.
`port__tables__cmap__subtables_match_read_fonts`
(`../../tables_cmap_test.odin`) builds the same text through this package and
compares it exactly. The crate's own unit tests (`port__tables__cmap__tests__*`)
read the `standin-*` fonts.

## Files

| File | What it holds |
| --- | --- |
| `standin-*.ttf` | Stand-ins for the `font-test-data` fonts read-fonts' cmap tests read (that crate is not on crates.io): each carries the cmap (and maxp) content those tests assert on, and nothing else. `vazirmatn-var` (format 4 with an explicit notdef at U+FFFF), `simple-glyf`, `cmap14-font1` (a format 14 subtable of two selectors, then format 4), `cmap6`, `cmap10`, `cmap12-font1` (format 12, maxp of 11 glyphs), `vorg` (best subtable is record 3, Windows full repertoire) and `cmap4-symbol-pua` (a Windows symbol subtable). |
| `synth-cmap-formats.ttf` | A subtable of every format (0, 2, 4, 6, 8, 10, 12, 13, 14, 15), an unknown platform with an unknown format, a format 12 claiming more groups than it holds, a format 10 whose codepoints wrap past `u32::MAX`, and an offset past the table. |
| `synth-cmap-overlap.ttf` | Unsorted, overlapping and backwards format 4 segments (one range offset reaching before its glyph id array), overlapping and saturating format 12 groups, overlapping format 13 groups, and read-fonts' `repetitive_cmap4` test data. |
| `synth-cmap-uvs.ttf` | A format 14 subtable of repeated and unsorted selectors, overlapping default ranges, unsorted mappings and empty lists, and a truncated format 15 subtable. |
| `synth-cmap-dmap.ttf` | A DMAP table beside its cmap. |
| `synth-cmap-short.ttf` | A cmap too short for its one record. |
| `<font>.cmap.txt` | Per font of the file, for its cmap and then its DMAP: the header, `best_subtable` and `uvs_subtable`; per encoding record its fields, `is_symbol`/`is_mac_roman`, the subtable's format, language, byte ranges (or the read error's Display text) and `subtable(index)`; run-length lists of `map_codepoint` over every codepoint the format can map plus probes up to `u32::MAX`, of `iter`, and of `iter_with_limits` with the default and with small limits; for format 14 and 15 subtables the same of `UvsSubtable`'s iterators and `map_variant` around every yielded codepoint for each selector and its neighbours; and `Cmap::map_codepoint` over every Unicode codepoint. A list equal to one before it in the same table is written as a reference to it (`iter = r0.map`). |
| `system-fonts.sha256` | The SHA-256 of `<font>.cmap.txt` for each macOS font (`../README.md`). |

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree. It
first runs read-fonts' cmap test assertions against the stand-ins.

The files need making again when mln-rs moves to another read-fonts version, or
when a font joins the corpus.
