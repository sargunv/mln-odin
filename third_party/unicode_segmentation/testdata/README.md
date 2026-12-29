# unicode_segmentation goldens

Texts and their extended grapheme clusters, as unicode-segmentation 1.14.0, the
version mln-rs's `Cargo.lock` pins, has them. `grapheme_test.odin` compares the
clusters of each.

A line is a text: its code points in hex, with `|` between the clusters. Lines
that start with `#` are comments.

- `grapheme_break_test.txt` has the texts of the crate's tests: all 853 of
  Unicode 18.0.0's
  [GraphemeBreakTest.txt](https://www.unicode.org/Public/18.0.0/ucd/auxiliary/GraphemeBreakTest.txt)
  and the 9 that its `tests/test.rs` adds.
- `random.txt` has 3000 pseudo-random texts of 1 to 14 characters, drawn from one
  or more of each category and those that steer the rules.

## Oracle

The oracle, the Rust program that wrote `random.txt`, is not in this tree.

The files need making again when mln-rs moves to another version of
unicode-segmentation.
