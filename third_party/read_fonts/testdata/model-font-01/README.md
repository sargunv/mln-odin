# read_fonts font model storage goldens

What read-fonts 0.46.0's font model storage (`model::{Blob, Source, TableFunction, Tables, Format}`,
`src/model/font/{blob,source,format,tables}.rs` with `data/generated/generated_tables.rs`) makes of a
font, built as `../README.md` says (default features, overflow checks off).
`port__model__font__tables__corpus_matches_read_fonts` (`../../model_font_tables_test.odin`) builds the
same text through this package and compares it exactly.

## Files

| File | What it holds |
| --- | --- |
| `<font>.model-font.txt` | For each font of the shared corpus (`../README.md`), each font of `other_fonts` (fonts under `../`, then this directory's `fonts/`), and the engine's `tests/fixtures/bare.cff`: the file's length and FNV-1a 64 and its `Format` (or `none`). Then, for every face index up to the font count (at most 64) and one past it: the `Tables` a shared blob builds (or `none`), whether a static blob builds tables, and the `Tables` a table function over that face builds (or `no face`). Built tables give each kept slot's (but `CPAL`'s) `<tag>_data()` (`-` or length and FNV-1a 64), then every `TableProvider` accessor `&Tables` overrides and the default methods composed from them (an offset data length, a count, or read-fonts' Display text of the error), then the same accessors read again (`again same`, or each line that changed). A table function also gives how often it was called for each tag, in first-call order. |
| `system-fonts.sha256` | The SHA-256 of `<font>.model-font.txt` for each macOS font (`../README.md`). |
| `mutants.txt` | For each font of `mutant_fonts`, the FNV-1a 64 of the same dump of 48 mutants: the font cut short, or with one to four bytes overwritten, half of them near the start of a table (`mutant` in the oracle's `src/lib.rs`, `golden_mutant` in `../../golden.odin`). `port__model__font__tables__mutants_match_read_fonts` compares it. |
| `fonts/ahem.ttf`, `fonts/tinos_subset.ttf`, `fonts/vazirmatn_var_trimmed.ttf`, `fonts/TTC.ttc` | The `font-test-data` fonts the Rust tests of `format.rs`, `interop.rs` and `tables.rs` read, which no other directory here holds. The crate is not published: they are copied unchanged from the fontations repository at tag `read-fonts-v0.46.0` (`font-test-data/test_data/ttf/` and `font-test-data/test_data/ttc/`). The tests' other fonts are `../cff-02/cantarell_vf_trimmed.ttf`, `../cff-02/material_icons_subset.ttf` and `../type1-01/notoserif-regular.subset.pfa`. |
| `fonts/synth-model-tables*.ttf`, `fonts/synth-model-tables.ttc` | Edge cases the oracle writes: tables that are empty, truncated, run past the end of the file, or whose end overflows a `u32`; the same font with its table directory reversed (no binary search); and a two-member collection of them. |

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree. Before it writes anything it runs the Rust
tests of `format.rs`, `interop.rs` and `tables.rs` on the fonts above.

The files need making again when mln-rs moves to another read-fonts version, or when a font joins the corpus or
`other_fonts`.
