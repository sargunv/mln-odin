# Goldens of the package's root

What the Rust crate answers, for the tests of `golden_test.odin`.

Written by a Rust program.

- `root.jsonl`: a line each, an operation, its input and the lines Rust answers:
  what a terrain parses to or its error, the catalog's entries and what a style
  spec resolves to, the tokens, what the registry holds, what the projection
  overrides and terrains make of a style, and the FNV-1a hash of the images that
  the starfield decodes.

The sky of `liberty-3d` was edited, not written by that program: it is the one of
`upstream/examples/styles.json`.
