# Goldens of the package's root

What the Rust crate answers, for the tests of `golden_test.odin`.

Written by a Rust program.

- `root.jsonl`: a line each, an operation, its input and the lines Rust answers:
  what a terrain parses to or its error, the catalog's entries and what a style
  spec resolves to, the tokens, what the registry holds, what the projection
  overrides and terrains make of a style, and the FNV-1a hash of the images that
  the starfield decodes.
- `rejected.txt`: a session of each showcase, on a map without a style and then
  on one with an empty style. A line `> <call>` is a call on the Lab; the lines
  after it are the events it logged, with how many equal ones followed each
  other.

Two things were edited, not written by that program: the values of the
starfield's `gradient` in `rejected.txt`, which are the ones the control offers,
and the sky of `liberty-3d` in `root.jsonl`, which is the one of
`upstream/examples/styles.json`.
