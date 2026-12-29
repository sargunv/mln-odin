# read_fonts goldens: type1-01 (Type 1 fonts)

What read-fonts 0.47.0's `ps::type1` module (its `type1` feature) reads from Type 1 fonts and how it
draws them, built with overflow checks off as in mln-rs's release builds.

Every golden is a list of lines; results are indented under the line they
belong to. The golden test `port__ps__type1__fonts_match_read_fonts` in
`../../ps_type1_test.odin` reads each font listed in `fonts.txt`, writes the
same lines through the Odin code and compares the whole text with `golden_expect`
(`../../golden.odin`). Fixed values are written as their bits in hex (`%08x`),
f32 values as `0x` and their bits, strings as the hex of their UTF-8 bytes (`-`
for none), errors as `model::Error`'s `Debug` name. `unicode_charmap` is written
as empty: this package has no Adobe Glyph List to build it from.

| File | What it holds |
| --- | --- |
| `notoserif-regular.subset.pfa`, `notoserif-regular.subset.pfb` | font-test-data's `type1::NOTO_SERIF_REGULAR_SUBSET_PFA` and `_PFB`, which the ported unit tests also read. font-test-data is not published, so these are copied from the fontations repository (`font-test-data/test_data/type1/`). |
| `cid-font-binary.cid`, `cid-font-hex.cid` | font-test-data's `type1::cid_font(false)` and `cid_font(true)` at tag `read-fonts-v0.47.0`: a CID-keyed font with two font dictionaries. The tests of `src/ps/type1/cid.rs` and `src/model/font.rs` read them. |
| `fonts/*` | Type 1 fonts the oracle synthesizes: PFA with hex (CRLF, CR and LF lines) and binary eexec sections, PFB with split binary segments, the predefined and custom (dense and sparse) encodings, charstrings with and without encryption, subroutines out of order and redefined, a `seac` glyph, Latin-1 names, multiple master fonts (the blends of the Rust multiple master tests, a two-axis font), and fonts that fail to parse. |
| `fonts.txt` | Every font, in order, as a path relative to this directory. |
| `<font>.type1.txt` | `Type1Font::new` and, where it succeeds: every accessor; `glyph` and `glyph_names` for each glyph id; `code` for each byte of the encoding; the multiple master design space and its conversions (`d2b`, `b2d`, `weights_to_blend`, `blend_to_weights`, `design_to_blend`); the `CharstringContext` answers (`subr`, `global_subr`, `seac`); each glyph (`g`) evaluated into a sink that writes every call (`m`, `l`, `c`, `z`, `hstem`, `vstem`, `hintmask`, `cntrmask`, `clear`, `finish`), its width, advance and extents at four sizes and its drawing (`pm`, `pl`, `pq`, `pc`, `pz`); the first twelve glyphs drawn through instances with six other weight vectors (`inst`). Last, `Type1Font::new` of the file cut at a spread of lengths (`cut`). |

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another read-fonts version.
