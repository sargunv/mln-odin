# glyf-bytecode-01 goldens

These files record how read-fonts 0.46.0 decodes TrueType bytecode
(`tables::glyf::bytecode`), the text of its hinting errors, and which fonts
`tables::glyf::is_hint_reliant` reports. The build matches `../README.md`:
default features, with overflow checks off. The golden tests in
`../../tables_glyf_bytecode_test.odin` build the same text through this
package and compare it exactly, using `golden_expect`.

| File | What it holds | Test |
| --- | --- | --- |
| `<font>.bytecode.txt` | Covers each font of each corpus file: its `is_hint_reliant` verdict, then every instruction of `fpgm`, `prep` and each instructed glyph program that `Loca::get_glyf` reaches, decoded with `decode_all` from offset 0 until the end or the first `DecodeError`. Each instruction line holds its offset, opcode byte, `Display` text, `InlineOperands::len` and `is_empty`; a program ends with its instruction count. macOS system fonts, and fonts over 64 KiB, fold the lines of each program table, and of all glyph programs together, into `block <n> fnv=<FNV-1a 64>` lines of up to 256 lines each. | `port__tables__glyf__bytecode__programs_match_read_fonts` |
| `system-fonts.sha256` | The SHA-256 of `<font>.bytecode.txt` for each macOS font (`../README.md`). | `port__tables__glyf__bytecode__programs_match_read_fonts` |
| `edges.txt` | Every opcode's `name`, `Display` and `is_push`. Then `Decoder` runs over synthesized bytecode: each fixed-size push truncated at every length and complete, `NPUSHB`/`NPUSHW` with missing counts, zero counts, short and complete operands, every byte in order, every non-push byte, starting offsets in and past the end, and 96 pseudo-random streams from a fixed xorshift64* seed. Each input appears as hex on its `input` line, which the Odin test reads back. Last come the `Display` text of `DecodeError`, of `HintErrorKind`s with edge payloads, and of `HintError`s over every program, glyph, opcode and offset combination, each with the `model::Error` it converts to. | `port__tables__glyf__bytecode__edges_match_read_fonts` |
| `hint-reliant.txt` | `is_hint_reliant` over synthesized fonts. Each `case` line describes its font: `glyf`, `GLYF` or no outline table; no OS/2 table or one with the WWS bit clear or set; the `name` records (platform, language in hex, name id and the string's UTF-8 as hex, built as read-fonts' `with_names` test builds them) or no `name` table, with bytes cut from its end; and the `cvt `, `fpgm` and `prep` checksums and lengths (each table is its checksum as the first word, then zeros). The line ends with the FNV-1a 64 of the built font and the verdict. The cases cover read-fonts' own name tests, the WWS order, Unicode and Macintosh records, NUL and non-ASCII characters, PDF tags, truncated tables, every listed table identity and near misses. | `port__tables__glyf__hint_reliant__fonts_match_read_fonts` |

The test skips a system font that is missing or whose hash differs.

## Oracle

It reads the corpus fonts, including `testdata/fonts/synth-*`, which the `lib` binary writes.
