# read_fonts goldens: collections-01 (`U32Set`)

`u32set.txt` is what read-fonts 0.47.0's `collections::int_set::U32Set`
(default features, overflow checks off) does over 40 seeded cases of 60
operations each. Every case keeps two sets, `A` and `B`, and draws its
operations from SplitMix64 seeded with `0x5EED0000 + case`:

- inserts of values, `start..=end` ranges (some reversed, so empty) and
  lists, sorted or not (`insert`, `insert_range`, `extend`,
  `extend_unsorted`), and the matching removals (`remove`, `remove_all`,
  `remove_range`), each followed by the set's length and a digest of its
  ranges;
- `contains`, `len`/`is_empty` and `clear`;
- the set operations between `A` and `B` (`union`, `intersect`, `subtract`,
  `reversed_subtract`), `intersects_set`, `is_subset`, `intersection_len`,
  `cmp`, `==` and equal `DefaultHasher` hashes;
- iteration forwards, backwards, from both ends at once and from a value,
  and `iter_ranges`;
- clones, `DefaultHasher` hashes and the `Debug` text of sets of at most
  1500 members, which shows the order of the pages, the page map and the
  page cache that `contains` keeps.

Values are mostly glyph-id sized, with page edges, values near `u32::MAX`,
a far cluster and values from the whole range mixed in.

`port__collections__int_set__bitset__u32_set_matches_read_fonts`
(`../../collections_int_set_bitset_test.odin`) draws the same operations,
builds the same text through the Odin port and compares it with
`golden_expect`.

## Oracle

The files need making again when mln-rs moves to another read-fonts version.
