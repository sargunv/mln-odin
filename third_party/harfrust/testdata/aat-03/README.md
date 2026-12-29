# harfrust `kern` and `kerx` goldens

What harfrust 0.15.0's private `src/aat/kern.rs` and `src/aat/kerx.rs` build
from seeded synthetic tables, and do to buffers with them: every subtable format, alone and
several to a table, over lookups of every AAT format, with tuples, `ankr`
points, state machines of more than 64 states, and tables cut short or with
overwritten bytes. The tests of `../../shape_test.odin` named
`port__aat__kern__golden_*` and `port__aat__kerx__golden_*` run the same
tables through this package and compare every row exactly. Whole fonts are
covered by the shaping goldens one directory up.

`apply.tsv` is from harfrust over read-fonts 0.47.0, which takes the class values
of a `kerx` format 2 subtable as byte offsets. A legacy state table's transition
to a state before the first is an error there, as over read-fonts 0.46.0.

## Rows

`-` is a missing table or an empty list. A font's name begins with its table's tag.

- `tables.tsv`: a font's name, its number of glyphs, and its `kern` or `kerx`
  table and its `ankr` table in hex.
- `caches.tsv`: a font's name, the table's `SafeToBreakAccel` once every
  subtable is built (`wouldbe`, then `eot_tail`, both hex), and the subtable
  caches, separated by ` | `: whether the subtable is readable, its
  `start_end_safe_to_break` in hex, its `SafeToBreakSubtable`, the ranges of
  `first_set`, the masks of `first_digest`, and the ranges of `second_set`.
- `apply.tsv`: a buffer kerned by a font's table.
  1. The font's name.
  2. The direction, the x scale, y scale and units per em, the plan's
     `kern_mask` (hex) and `requested_kerning`, whether the buffer tracks
     unsafe-to-concat, its cluster level, and its operation budget.
  3. The glyphs, `glyph:mask:cluster:vars0:vars1`, hexadecimal but for the
     cluster.
  4. The positions,
     `x_advance:y_advance:x_offset:y_offset:attach_chain:attach_type`.
  5. Whether `apply` returned `Some`, then the buffer's scratch flags (hex),
     whether it is still successful, its index and what is left of its budget.
  6. The glyphs and
  7. the positions after `apply`, `=` for no change.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.
