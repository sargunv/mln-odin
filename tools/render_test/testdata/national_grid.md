# National Grid golden

What `tools/render-test/src/national_grid.rs` returns for generated
coordinates. `port__national_grid__golden` in `../national_grid_test.odin`
replays every row of `national_grid.txt` and compares every float by its bits.

Written by a Rust program (on macOS on Apple silicon: the values come from its
libm).

The build must be optimized: optimized Rust merges the sine and the cosine of
one angle into one call, which rounds some angles differently from two (the Odin code
calls `support.sin_cos`). The rows before `crs` are such angles; the last ones
reach the iterations' tolerances and step limit.

A row is a function, its inputs, `=` and its outputs, floats as the
hexadecimal bits of an `f64`:

- `cartesian_airy`, `cartesian_grs80`: `cartesian_from_lat_lng_height`.
- `lat_lng_height_airy`, `lat_lng_height_grs80`: `lat_lng_height_from_cartesian`.
- `helmert`: `ETRS89_TO_OSGB36.apply`.
- `tm_forward`, `tm_inverse`: `NATIONAL_GRID_PROJECTION`.
- `crs`: `national_grid`'s tile matrix set origin and extent, latitude range and
  meters per unit.
- `forward`, `inverse`: `national_grid`'s converter.
