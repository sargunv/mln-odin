# harfrust damaged-font goldens

What harfrust 0.15.0 (default features, with read-fonts 0.46.0, one codegen
unit and no debug assertions, as in mln-rs's release profile) shapes with
fonts whose tables are damaged, as a font file from outside may be: harfrust
never panics on one, and the glyphs it still returns are compared exactly.
`../../shape_test.odin`'s `port__shape__golden_damaged_fonts__part_<n>`
damages the same fonts and shapes the same runs, and
`port__shape__golden_crafted_fonts` shapes the cases of `crafted.tsv`.

| File | What it holds |
| --- | --- |
| `fonts.tsv` | Each set's font, in the format of `../fonts.tsv`. |
| `corrupt.tsv` | One set per line: name, direction, script, language, seed, the inclusive hex code point ranges characters are drawn from, the maximum run length, then a hash per chunk of 8 damaged fonts. |
| `fonts/*.ttf` | Small fonts made to reach harfrust's limits: a ligature's component count past 255, marks of two components of a ligature, the nesting and operation budgets, the buffer's longest length, match positions that nested lookups move, and glyphs attached more than 32767 glyphs away; and the choices no font of the other corpora makes: `morx` with `GPOS`, a language system's required feature, and fractions without all their features. |
| `crafted.tsv` | One run per line: the font in `fonts/`, the direction, the script, the text as words of a character and how often it comes (`|` is the fraction slash), the glyph count and the run's hash, shaped with no language. |

A set draws from the xorshift64 generator of `../README.md`, seeded with `seed`. For each damaged font it draws the
damage and then 4 runs, each as `../README.md` says. The damage is one to six edits of the font's tables: a table is cut
short in the font's directory, or a word of it becomes zero, `0xffff`, a small number, a random number or another word
of the table (`damage` in the oracle has the order of the draws). Three edits in four fall in the layout tables, and
half of them in a table's first 256 bytes, which hold its header and its first lists. A variable font is shaped at
weight 700. Each run's glyphs are folded into the chunk's hash as in `../shape_random.tsv`; a font that no longer opens
gives empty runs.
