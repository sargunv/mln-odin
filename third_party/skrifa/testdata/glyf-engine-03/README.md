# skrifa goldens: glyf-engine-03 (the TrueType interpreter's loop)

What skrifa 0.49.0's `src/outline/glyf/hint/engine/` (with read-fonts 0.46.0
and overflow checks off, as in mln-rs's release builds) does with instructions
and programs, for the tests of `../../outline_glyf_hint_engine_corpus_test.odin`.
Every input but a font is written out, so the tests parse a line, run it and
compare its text exactly.

## Files

| File | A line | Test |
| --- | --- | --- |
| `ops.txt` | `<code> <stack> <words>.. = <result> <changed>..`: one instruction of `arith.rs`, `control_flow.rs`, `cvt.rs`, `data.rs`, `definition.rs`, `delta.rs`, `logical.rs`, `misc.rs`, `round.rs`, `stack.rs` or `storage.rs`, run from the state the words set; then `ODD` and `EVEN` of unrounded values, and `DELTAP1` in backward compatibility mode. | `ops_match_skrifa` |
| `opcodes.txt` | The same for every byte as an instruction, over three stacks: the whole dispatch, so also the instructions of `graphics.rs` and `outline.rs`. | `every_opcode_matches_skrifa` |
| `programs.txt` | `<fpgm> <prep> <glyph program> <words>.. = <run> \| <run> \| <run>`, each run a result and what it changed. The three programs run as `HintInstance::reconfigure` and `hint` run a font's. The first 23 are written by hand (definition sizes, the limits on instructions, jumps, loop calls and skipped code, what each program may spend of its own, recursion, overrides, missing operands, copy on write); the rest are random, and use the instructions of `ops.txt` only. | `programs_match_skrifa` |
| `fonts.txt` | `<font> <ppem> <scale> <target> <ClearType mode> <pedantic> fpgm\|prep\|<glyph> = <result> <hash>`: the programs of real fonts, up to 24 simple glyphs each. The hash is the FNV-1a 64 of the state's words joined with spaces; a glyph's leaves out `functions` and `instructions`. | `fonts_match_skrifa` |

Code is hex bytes, a repeated one written `<hex>*<count>`, runs joined with `,`;
points are `x,y` in raw bits; lists are joined with `;`; `-` is an empty list;
errors are read-fonts' Display text with `_` for spaces. `<changed>` lists the
words of the state (`stack=`, `at=` program;pc;call depth, `cvt=`, `storage=`,
`functions=` start,end,key,program,active, `budget=`, `vectors=`, `round=`, ...;
`dump` in the test) that differ from before the run. The small machine that all
but `fonts.txt` run on is `memory_make` in the test and `Memory::new` in the
oracle; the fonts are `corpus_fonts` and `FONTS`.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.
