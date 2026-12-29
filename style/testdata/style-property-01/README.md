# Property values, as mln-rs converts and evaluates them

`properties.jsonl` has a row for each case of the `port__property__*` golden
tests of `style`, by its `kind`:

- `value`: a style JSON value converted as a property's (`flags`: `d`
  data-driven, `t` tokens, `e` elevation, `i` interpolated, `l` a layout
  property), or the conversion's error. Its wire bytes, dependencies, style
  property, and for an expression its `Debug`, zoom stops, and wire bytes with
  a prior global state retained. With the flags `dtei`, for three frames and
  each evaluation strategy, the wire bytes of the evaluated value, of its value
  at zoom 4.5, of its faded values there and of its uniform value, and the
  `Debug` of the expression it holds.
- `zoom`: a step of a walk through zooms, with the cross-fade there (the bits
  of its floats) at a time and for a fade duration.
- `transition`: a transition converted from style JSON, as nanoseconds.
- `light`: a property set on one light, step by step, with the light's
  properties after it.

A Rust program writes it.
