# harfrust buffer engine goldens

What harfrust 0.16.2's private buffer engine (`src/buffer.rs`) does to
synthetic buffers. `../../shape_test.odin` runs the same operations through
this package and compares every row exactly. Whole fonts are covered by the
shaping goldens one directory up.

## `operations.tsv`

One seeded buffer per row: cluster level, buffer flags, `max_len`, `max_ops`,
the glyphs, and the operations run on it in turn. A glyph is
`glyph:mask:cluster:vars0:vars1`, hexadecimal but for the cluster. An operation
is `name,arguments=result=state`:

- the name is the `Buffer` method's; a range's `-` bound is `None`, and the
  result is `-` for a method that returns nothing;
- `clear_positions` also numbers the positions, `reverse_groups` joins a glyph
  with an odd id to the one before it, `reverse_clusters` equal clusters,
  `delete_glyphs_inplace` deletes the ids divisible by 3 (and moves `idx` back
  into the buffer), `sort` orders by glyph id, `allocate_lig_id` starts from
  the serial given;
- `groups` lists the runs `foreach_cluster!` (`start-end`),
  `foreach_syllable!` (`start/end`) and `foreach_group!` over equal masks
  (`start+end`) visit; `update_sets` hashes the digest's answers and the glyph
  set's members;
- the state is a hash of the buffer's cursors, limits, flags and both whole
  arrays after the operation (`state_hash` in the oracle).

The oracle draws only operations the engine's debug assertions allow. Some
buffers have low `max_len` and `max_ops`, so operations fail.

## `leaf.tsv`

The first field names the kind: `shape` (a buffer variable's width, index and
place, then its start, count and bits), `glyph` (a glyph id as `GlyphId`,
`GlyphId16` and code point), `attach` (a position's `var`, the chain and type
set; then those read before, and `var` after each setter), `unhide` (`vars[1]`,
then the glyph after), and `props` (4096 code points from `<block>000`: a hash
of the glyph's variables and the scratch flags after `init_unicode_props`).

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.
