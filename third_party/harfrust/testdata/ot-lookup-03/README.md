# harfrust GPOS subtable goldens

What harfrust 0.16.2's private `src/ot/lookup/gpos.rs` computes: every kind and
width of positioning subtable, built from its table and applied glyph by glyph
over random buffers. `../../shape_test.odin` does the same through this package
and compares every row exactly. Whole fonts shaped from text are covered by the
goldens one directory up.

A glyph is `glyph:mask:cluster:vars0:vars1`, hexadecimal but for the cluster; a
position is `x_advance:y_advance:x_offset:y_offset:attach_chain:attach_type`.

A **run** walks a buffer as a lookup does. Its trace has a character per step:
`.` for a glyph the subtable's coverage lacks, then `1` or `0` for whether the
subtable applied, and after a `0` of a pair subtable, the result of applying it
again with the same second glyph. A mark attachment walks the buffer a second
time after a `|`, as the next lookup would.

## Rows of `synthetic.tsv`

Random tables over ten glyphs, half of them past 16 bits in the extended
formats, with null, hinting and variation-index devices, null and missing
subtables, classes outside the matrix, and counts past the values. Two in nine
are cut short or have bytes changed.

- `store`: the item variation store, two axes, of every run.
- `table`: number, kind, the table in hex, then the outcome of building it under
  several budgets. The kind is the subtable type and the table's format
  (`single1` to `single4`, `pair1` to `pair4`, `cursive1`, `cursive2`, `base1`,
  `base2`, `lig1`, `lig2`, `mark1`, `mark2`; `kern1`, `kern2` and `kern4` are
  `PairKern1` and `PairKern2` built from a pair table), with a `c` if it keeps
  class caches. An outcome is `work/bytes=` and `-` for `Ok(None)`, `!` for an
  exhausted build, or the budget left and the masks of `digest_second`
  (`work:bytes:a:b:c`), `!` in place of the masks if the digest exhausts it.
- `run`: table number; direction (`0` to `4`: ltr, rtl, ttb, btt, invalid),
  whether unsafe-to-concat flags are produced, lookup props, x scale, y scale and
  units per em (`0` for no scale), and the location or `-`; the glyphs; the
  positions; then the trace, `last_base`, `last_base_until`, the scratch flags
  and whether the buffer is successful, the masks, and the positions after. The
  runs of a table share its subtable, and so its class caches.

## Rows of `fonts.tsv`

Every single, pair, cursive and mark attachment lookup of the fonts of
`../fonts.tsv`: font, lookup, kind, steps in the traces, steps that applied, and
an FNV-1a 64 hash. A system font has one row: its name and the SHA-256 of its rows
without the name, each ended by a line feed (`../README.md`). A pair subtable is applied as `PairPos1` or `PairPos2` and,
if it holds only kerning, as `PairKern1` or `PairKern2` too, with class caches.

The hash covers, for each subtable in turn, the masks of `digest_second` of the
kinds built from it, then its four runs: for each kind the bytes of the trace
and of the state text, each glyph's mask, and each position's four values,
chain and type, all as little-endian 32-bit integers. The test draws the runs
again from the xorshift64 generator of `../README.md`, seeded with
`0x5eed09030001` for each font; `gpos_lookup_run` in the test shows the order.
Every second run is at the location `0x2000, -0x1000, 0x3000, 0x0800` (F2Dot14).

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree. It
builds with overflow checks, so no golden depends on wrapping.
