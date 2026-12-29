# harfrust goldens

What harfrust 0.15.0 (default features, with one codegen unit, over read-fonts
0.47.0 for `shape_cases.tsv`, `shape_random.tsv` and `aat-03/apply.tsv` and
over 0.46.0 for the rest) shapes,
run as `crates/core/engine/src/text/shaper.rs` runs it: a `ShaperFont` at `24 * 64` units per em, a `ShapePlan` per script,
direction and language, one character per cluster, one `Buffer` reused for
every run, and a variable font at its weight (and italic) as
`crates/core/engine/src/text/weight.rs` sets it. `../shape_test.odin` shapes
the same runs through this package and compares every glyph exactly; it
compares the small public procs with `scripts.tsv` and `leaf_cases.tsv`.

What a macOS font gives would quote it, so this tree has only its SHA-256: here
and in the directories below, a system font's row has the inputs of the other
rows, then `sha256:` and the digest of its results, the remaining fields joined
by tabs. Results that are hashes alone stay as they are in the files of random
runs and in `corrupt/` and `plan-01/plan_hashes.tsv`. When a digest differs, the
test writes the text to `target/digest-mismatches/harfrust/`.

## Files

| File | What it holds |
| --- | --- |
| `fonts.tsv` | The corpus: each face's name, `repo` (a crate directory and the file's path in it) or `system` (a macOS font path), its index in the file, and the file's SHA-256. A system font that is missing or whose SHA-256 differs is skipped, with a log line. |
| `shape_cases.tsv` | One run per line: case name, font, weight, italic (`0`/`1`), direction (`ltr`, `rtl`, `ttb`), ISO 15924 script, BCP 47 language (`-` for none), the text as hex code points, then each output glyph as `id:cluster:x_advance:y_advance:x_offset:y_offset`. |
| `shape_random.tsv` | Seeded random runs per font: set name, font, direction, script, language, seed, the inclusive hex code point ranges characters are drawn from, the maximum run length, the runs per chunk, then one FNV-1a hash per chunk. |
| `scripts.tsv` | `harfrust::unicode::script` of every code point through `11000f`: the first code point (hex) of each run of one script, and the script's tag. |
| `leaf_cases.tsv` | A proc, its input and its output. `iso15924`: `Script::from_iso15924_tag` of a tag as a big-endian hex `u32`, `-` for `None`. `language`: `Language::new` of bytes in hex, then `as_bytes` and `as_str` in hex. `scale`: x scale, y scale, units per em and x, y, width, height, then `scale_x(x)`, `scale_y(y)` and the four fields of `scale_extents`. |

The cases are per-script samples on the repository fonts (`crates/core/engine/tests/fixtures`, the Noto Sans subsets of
`third_party/read_fonts/testdata/fonts`) and on macOS system fonts (OpenType, AAT
`morx`/`kerx`/`kern`/`trak`/`ankr`/`ltag`, USE scripts, Hangul, Thai, Hebrew, emoji), and edge cases (empty and control
text, default ignorables, unmapped and private-use code points, invalid languages, a script that does not match the
text). Every case runs at weight 400 unless it says otherwise.

### Random runs

A set draws its runs from an xorshift64 generator seeded with `seed`
(`x ^= x << 13; x ^= x >> 7; x ^= x << 17`, returning the new state). A run
is `1 + next() % max_len` characters; each is the `(next() % total)`-th code
point of the ranges taken in order, `total` being their combined size. Each
chunk folds `runs_per_chunk` runs into a 64-bit FNV-1a hash (offset basis
`0xcbf29ce484222325`, prime `0x100000001b3`): every glyph's id, cluster,
x advance, y advance, x offset and y offset as little-endian 32-bit integers,
then `ffffffff` after each run. All sets shape at weight 400, upright.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.
