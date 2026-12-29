# i_key_sort goldens

The order in which i_key_sort 0.12.0, the version mln-rs's `Cargo.lock` pins
(default features: `allow_multithreading` off, as in mln-rs), leaves sorted
records, ties included. `golden_test.odin` (`port__sort__golden_cases`)
regenerates every case's records, sorts them with this package and compares the
order exactly: which of several records with equal keys comes first reaches
i_overlay's output, and it comes from the bin layout and from the standard
library's `sort_unstable_by` that orders small slices and bins.

`sort.txt` holds 1,152 cases: each of eight APIs over nine field
distributions at sixteen sizes (0 to 100,000 records, around the small-slice
cutoff of 64 and the small sorts' thresholds of 20 and 32).

| API | Rust call | Records |
| --- | --- | --- |
| `tk_rec`, `tkb_rec` | `sort_by_two_keys(a, b)`, `sort_by_two_keys_and_buffer` | `Rec {a: u32, b: i32, c: i32, id: u32}`, 16 bytes |
| `tk_mark` | `sort_by_two_keys(x, y)` (i_overlay's graph ends) | `Mark {index: usize, x: i32, y: i32}`, `index` the id |
| `tkc_rec`, `tkcb_rec` | `sort_by_two_keys_then_by(b, c, cmp a)`, `_and_buffer` | `Rec` |
| `tkc_link` | `sort_by_two_keys_then_by(p, q, cmp r)` (i_overlay's child links) | `Link {p, q, r, id: usize}`, 32 bytes |
| `okc_mark`, `okcb_mark` | `sort_by_one_key_then_by(index, cmp x)`, `_and_buffer` (i_overlay's line marks) | `Mark`, `y` the id |

The `_and_buffer` cases reuse one buffer per record type across all their
cases, in file order, as i_overlay reuses its buffer. The distributions give
heavy key ties (spans of 2 to 4), more distinct keys than bins (spans of 300
and 100,000, so bins sort recursively), negative keys, full-range keys, the
types' edge values, a single primary key (the one-key fallback) and records
that are all equal.

Each case is a line `case <api> <seed> <n> <field spec>... <hash>`: the
records are drawn from a xorshift64 seeded with `seed`, one draw per
generated field in declaration order; a spec is `id` (the record's position,
no draw), `ext` (one of the type's edge values) or `lo:span` (`lo + next() %
span` truncated to the field's type, a `usize` masked to 63 bits; span 0 is
the type's full range). `hash` is the FNV-1a 64 of the sorted records' ids as
little-endian u64s; cases of at most 100 records also list the ids on a
`perm` line. mln-rs's own inputs reach this package through i_overlay, whose
goldens replay mln-rs's geometry.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another i_key_sort version or
Rust toolchain (the tie order of small slices and bins comes from the standard
library's `sort_unstable_by`).
