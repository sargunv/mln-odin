# Projection plugin goldens

What the Rust projection plugins (`crates/plugins/projections`) return for
generated and special coordinates. The `port__*__golden` tests of
`epsg3413_test.odin` replay every row and compare every float by its bits.

Written by a Rust program (on macOS on Apple silicon: the values come from its
libm).

The build must not be optimized: optimized Rust folds `e2.powi(4)` of
`Epsg3413Plugin::new` through `pow`, which moves the last bit of the last
`series` term and of no other row; the Odin code multiplies, as unoptimized Rust
does.

In `projections.txt` single spaces separate the fields of a row. A float is the
hexadecimal bits of an `f64`, every NaN as `7ff8000000000000`; `-` stands for
`None`. `<id>` is `3413`, `4326`, or one of the `PlanarPlugin`s the test builds.

- `C`: `Epsg3413Plugin::new()`'s `eccentricity`, `rho_per_t` and four `series`
  terms.
- `D <id>`: `desc()`: the name, the tile matrix set's origin and extent, the
  valid bounds (minimum, maximum), the latitude range, `meters_per_unit`,
  `wraps`, and the spherical metric's radius (`-`: planar).
- `F <id>`: a latitude and a longitude, then `forward`'s point or `-`.
- `I <id>`: a point, then `inverse`'s latitude and longitude or `-`.
