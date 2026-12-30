# harfrust GSUB and context subtable goldens

What harfrust 0.16.2's substitution and (chained) context subtables
(`src/ot/lookup/gsub.rs`, `src/ot/lookup/context.rs`) are built into and do to
synthetic buffers, on a font without layout tables. `../../shape_test.odin`
runs the same operations through this package and compares every row exactly.
Lookups of real fonts, with their nested lookups, are covered by the shaping
goldens one directory up.

Tables are seeded random ones of every format, the original 16-bit ones and
the extended 24-bit ones, over a few glyphs so that they match often. They have
null offsets, too few and too many sets, offsets and coverage indices past
65535, and contexts of 64 and 65 glyphs, where harfrust stops caching
coverages. Some are damaged: cut short, or with a byte changed.

## Rows of `tables.tsv`

1. The table's name. `t<lookup type>f<format>.<n>` is random, `long*` has a long
   context, `large*` sets past 65535, and `bad*` rules whose header can't be
   read or fewer substitutes than it counts.
2. The lookup type, GSUB's: 1 single, 2 multiple, 3 alternate, 4 ligature,
   5 context, 6 chained context, 8 reverse chained.
3. Whether a class context gets class caches.
4. The subtable's bytes in hex, in parts between dots; `z<n>` is `n` zero bytes.
5. The glyphs its coverage (a context by coverages: that of its first glyph)
   holds, as `glyph:coverage index`, the glyph in hex.
6. `none` if no subtable can be made of the table, else the masks of its second
   glyph digest in hex, its class cache cost, whether it gains from a coverage
   cache, and the work and bytes that building it and its digest take from the
   budget.
7. The same under smaller budgets, as `work:bytes:result:work left:bytes left`:
   `new` if building the subtable exhausts the budget, `digest` if the digest
   does, else `ok`.

## Rows of `applications.tsv`

A glyph is `glyph:mask:cluster:vars0:vars1`, hexadecimal but for the cluster.

- `apply`: the table; the kind of table, lookup props, lookup mask, and as
  digits `auto_zwnj`, `auto_zwj`, `per_syllable`, `random`, whether glyph classes
  are kept in the syllable byte, whether the buffer produces unsafe-to-concat
  flags, and whether the lookup is nested in another; the glyphs; then what
  applying the subtable at each glyph in turn gives (last to first for type 8):
  a character per step (`-` not covered, `1` applied, `0` not), whether
  `sync` succeeded (`-` if not called), whether the buffer is still successful,
  the operations used, the buffer's serial and the random state; and the glyphs
  after.
- `would`: the table, `zero_context`, the glyphs in hex, and whether
  `would_apply` holds. The last field is empty.

Applying a context's records only counts operations here, as the font has no
lookups to nest.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.
