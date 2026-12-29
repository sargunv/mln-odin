# read_fonts axis table goldens

What read-fonts 0.46.0 reads from the fvar, avar, HVAR, VVAR, MVAR and cvar
tables of every font of the shared corpus (`../README.md`), six variable
macOS fonts, stand-ins for the `font-test-data` fonts read-fonts' own tests
read, and synthesized edge cases.
`port__tables__axis_tables_match_read_fonts` (`../../tables_fvar_test.odin`)
builds the same text through this package and compares it exactly.

read-fonts 0.47.0, which steps through MVAR's records by the size the table
states, wrote the MVAR parts of `synth-axes-*.ttf.axes.txt`.

## Files

| File | What it holds |
| --- | --- |
| `<font>.axes.txt` | fvar's header, its arrays, each axis with `normalize` over values around and between its bounds, the instances, and `user_to_normalized` without and with avar over each axis's values and several mixes and buffer lengths; avar's header, each segment map with `apply` over a set of coordinates, `get`, its index map and store; maxp's glyph count; for HVAR and VVAR, the header, then at each set of coordinates the scalars `compute_scalars` writes and, per accessor, a hash of every glyph's delta (plain, and a note where the deltas with all or half of the scalars differ) and the first 48 deltas; MVAR's header and records, then at each set of coordinates the instance's and `metric_delta`'s delta of each tag; cvar's header, its tuples (peak, intermediate region, deltas and scalars) read with the fvar axis count and one more, and the deltas `deltas` accumulates at each set of coordinates. Errors are read-fonts' Display text. |
| `system-fonts.sha256` | The SHA-256 of `<font>.axes.txt` for each macOS font (`../README.md`). |
| `standin-*.ttf` | Fonts holding what read-fonts' unit tests check of `font-test-data`'s `VAZIRMATN_VAR`, `AVAR2_CHECKER`, `AMSTELVAR_AVAR2_A`, `CVAR`, `HVAR_WITH_TRUNCATED_ADVANCE_INDEX_MAP` and `ift::CFF2_FONT` (that crate is not published); the oracle runs those tests against them before writing them. |
| `synth-axes-*.ttf` | Synthesized fonts: PostScript name ids, an axis whose maximum is below its minimum, duplicate tags, a short instance size, degenerate avar maps, unsorted and duplicate MVAR records, an HVAR without an advance map and with a format 1 map (a); a null or out-of-range store, index map, cvar data and a truncated VVAR (b); 70 axes with avar 2.0 (c). |

The macOS fonts are `system-sfarmenian.ttf`, `system-notosansnagmundari.ttf`,
`system-skia.ttf`, `system-sfhebrew.ttf`, `system-stixtwotext.ttf` and
`system-cjksymbolsfallback.ttc`, used only when their SHA-256 matches the
recorded one; the test skips a missing or different one, and logs it.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another read-fonts version, or
when a font joins the corpus.
