# read_fonts goldens

What read-fonts 0.46.0 (default features, as mln-rs's `Cargo.lock` builds it),
built with overflow checks off as in mln-rs's release builds, reads from a
corpus of font files. Each directory's golden test builds the same text through
this package and compares it exactly (`golden_expect` in `../golden.odin`, which
reports the first line that differs). A directory whose results differ with
read-fonts 0.47.0 has those of 0.47.0, and its README says which.

## Corpus

`golden_corpus` in `../golden.odin` lists the files in this order:

- the fonts of `crates/core/engine/tests/fixtures/` (WOFF and WOFF2 files
  are read as they are, not decoded);
- `fonts/noto-sans-*`: three subsets of Noto Sans;
- `fonts/synth-*`: synthesized edge cases the oracle writes (an empty file,
  text, a bad sfnt version, a `true` font, an unsorted directory with null,
  out-of-range, empty and duplicate records, and TTC headers of versions
  1.0, 1.1, 2.0 and 2.1 with legacy and extended directory lists and failing
  members);
- five macOS system fonts, used only when their SHA-256 matches the recorded
  one (a test skips a missing or different one, and logs it).

Some directories read more macOS fonts. What a test makes of a macOS font would
quote it, so this tree has only its SHA-256: a directory's `system-fonts.sha256`
has a line per text, `<digest>  <font>.<kind>.txt`, for the text that
`<font>.<kind>.txt` holds of another font. When a digest differs, the test writes
its text to `target/digest-mismatches/read_fonts/`.

## Files

| File | What it holds | Test |
| --- | --- | --- |
| `fonts/synth-*` | The synthesized corpus files. | (read by every golden test) |
| `fonts/noto-sans-*` | The subsets of Noto Sans, which the tests of `harfrust` and `skrifa` read too. | (read by every golden test) |
| `lib/<font>.directory.txt` | For each corpus file: `FileRef`, `CollectionRef` and `TTCHeader` results; every member's table directory, each record's lookup through `FontRef::table_data` (length and `compute_checksum` of the found data) and a missing-table error; then the `FileRef`/`FontRef::fonts` summary of the file truncated at its first 64 bytes, at every byte of each directory and around each table's start and end. Errors are read-fonts' Display text. | `port__lib__directories_match_read_fonts` |
| `lib/system-fonts.sha256` | The digests of `<font>.directory.txt` for the macOS fonts (above). | `port__lib__directories_match_read_fonts` |
| `lib/errors.txt` | The Display text of each `ReadError` variant (edge values, non-printable tags), the `model::Error` it converts to, and each `model::Error`. | `port__read__read_errors_display_as_read_fonts` |

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree. The
`lib` binary also writes `fonts/synth-*`.

The files need making again when mln-rs moves to another read-fonts version, or
when a font joins the corpus.
