# read_fonts goldens: varc-01 (VARC, variable composites)

What read-fonts 0.46.0 reads from VARC tables (`tables::varc`): the header
and its offsets, the coverage, the condition list with every condition and
its children, the axis index lists, the multi-item variation store (its
sparse region list, each region's scalar at a grid of normalized
coordinates, and each variation data's delta sets), and every glyph's
components (flags, glyph id, indices, axis values and what fetching them
adds, and the decomposed transform with its matrix).

- `synth-varc-*.ttf`: fonts the oracle synthesizes. read-fonts' tests read
  VARC fonts from the unpublished `font-test-data` crate, so the ported
  tests read stand-ins holding what those tests read of them:
  - `synth-varc-cjk.ttf` for `CJK_6868`: cmap, glyf, fvar of seven axes,
    and a VARC table whose glyph for U+6868 has the components 2, 5 and 7,
    with a sparse region list of 39 regions and four multi-item variation
    data;
  - `synth-varc-conditionals.ttf` for `CONDITIONALS`: conditions of
    formats 1 to 5 in order and two axis index lists;
  - `synth-varc-edges.ttf`: component records with every flag,
    variable-length integers of every width, reserved fields, truncations,
    and malformed or extreme regions and variation data;
  - `synth-varc-empty.ttf` and `synth-varc-null.ttf`: null optional parts
    and an empty glyph index, and null required offsets.
- `<font>.varc.txt`, one per corpus file (`../README.md`) and per
  synthesized font: each font of the file and its VARC table, or the error
  reading it. For the synthesized fonts, also the table read from its data
  cut at a list of lengths (`cut` lines).
- `system-fonts.sha256`: the SHA-256 of `<font>.varc.txt`
  for each macOS font (`../README.md`).
- `synth.txt`: `VarcFlags` operations, conversions and `Debug` text on
  sample bits, and the fields and matrices of synthesized
  `DecomposedTransform`s (the Rust tests' cases, each field alone, values
  at the edges of f32, and the steps of F4Dot12 and F6Dot10 fields).

Floats are written as their IEEE bits, except that every NaN is written
`NaN`: Rust leaves a NaN's sign unspecified, and LLVM's rewrites of `a + -b`
into `a - b` change the sign the hardware gives a NaN result.

`port__tables__varc__goldens_match_read_fonts` (the corpus) and
`port__tables__varc__synthesized_goldens_match_read_fonts` (the synthesized
fonts and `synth.txt`), in `../../tables_varc_test.odin`, build the same
text through the Odin port and compare it with `golden_expect`.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree. It
checks on the stand-in fonts, with read-fonts itself, what the ported tests
assume of `font-test-data`'s fonts, and reads the corpus's synthesized fonts
from the package's `testdata/fonts/`.

The files need making again when mln-rs moves to another read-fonts version, or
when a font joins the corpus.
