# harfrust lookup application goldens

What harfrust 0.15.0's private lookup machinery (`src/ot/apply.rs`,
`src/ot/layout.rs`, `src/ot/gpos/mod.rs`) computes over seeded synthetic
buffers, on a font without layout tables. `../../shape_test.odin` runs the
same operations through this package and compares every row exactly. Whole fonts
are covered by the shaping goldens one directory up.

## Rows of `ot_apply.tsv`

The first field names the kind. A glyph is `glyph:mask:cluster:vars0:vars1`,
hexadecimal but for the cluster; a position is
`x_advance:y_advance:x_offset:y_offset:attach_chain:attach_type`.

- `random`: the first numbers of `ApplyContext::random_number`.
- `props`: a glyph's two `vars` words and two byte arguments `a` and `b`; the
  boolean properties as digits, in the test's order; general category, modified
  combining class, space fallback type, ligature id, ligature component,
  ligature component count and the count in a ligation; the `vars` after each
  setter on a fresh copy, then the scratch flags `set_continuation` leaves.
- `attach`: direction, the positions, and the positions after
  `position_finish_offsets`.
- `match`: the parameters (table, current glyph, copies of the first glyph put
  in the output before it, lookup props, lookup mask, `auto_zwnj`, `auto_zwj`
  and `per_syllable` as digits, input, backtrack and lookahead lengths, and the
  match function's base: 9 matches any glyph, else sequence value `v` matches
  glyph `(base + v) & 3`); the glyphs; `match_input`'s result (`-` for `None`),
  end and component count, then for a match its positions, and the result and
  end of `match_lookahead` and `match_backtrack`; and for a GSUB match, whether
  `ligate_input` to glyph 100 finished, the buffer's serial and the glyphs
  after `sync`.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.
