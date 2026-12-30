# Fonts of the limit tests

What the tests of `../../shape_test.odin` for damaged and hostile fonts read.
The fonts come unchanged from `harfrust/tests/fonts/{in-house,rb_custom}` of
github.com/harfbuzz/harfrust at tag 0.16.2; the published crate leaves them out.

- `kern-format1.ttf`: a `kern` table with a state machine.
- `kerx-stream-20.ttf` and `kerx-long-list-64.ttf`: `kerx` tables with a state
  machine whose action list is the font's own, or 64 values long.
- `e671efb00d233d04699b796e0495015fa4e73335.ttf`: the glyphs of `a` to `d`, for
  tests that bring their own layout table.
