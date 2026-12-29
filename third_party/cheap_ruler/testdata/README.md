# cheap_ruler goldens

What cheap-ruler 0.4.0, the version mln-rs's `Cargo.lock` pins, computes for
the calls mln-rs's distance expression makes: `CheapRuler::<f64>::new`,
`square_distance`, `distance` and `point_to_segment_distance`.
`lib_test.odin` makes the same calls with this package and compares every
result bit for bit.

Every f64 is the 16 lowercase hex digits of its bits; fields are separated by
tabs; lines starting with `#` are comments.

`cases.tsv` holds three kinds of rows:

- `ruler`: name, `DistanceUnit` variant, latitude, and the ruler's `kx` and
  `ky` (read back exactly from its `Debug` text). Every row after it measures
  with that ruler.
- `distance`: a, b, `square_distance(a, b)`, `distance(a, b)`.
- `segment`: p, start, end, `point_to_segment_distance(p, start, end)`.

| Rulers named | What they hold | Test |
| --- | --- | --- |
| `unit/<unit>/edge/<n>`, `unit/<unit>/random/<n>` | Every `DistanceUnit` at the equator, the poles, signed zeros, latitudes past 90, subnormal, huge, infinite and NaN latitudes, and 48 pseudo-random (xorshift64) latitudes in [-90, 90). | `port__lib__rulers_match_cheap_ruler` |
| `random/<n>` | Pseudo-random rulers (meters, every fourth one another unit, every sixteenth within 0.001° of the pole), each with city-scale, world-scale, antimeridian (also shifted by whole turns) and from-the-origin distances, and segments whose closest point is inside, before the start (t ≤ 0) or past the end (t ≥ 1), at an endpoint, degenerate, axis-aligned or across the antimeridian. | all three |
| `edge/<unit>/<n>` | Hand-written cases at five latitudes for every unit: longitude differences of exactly half a turn (ties that the round breaks away from zero), whole turns, signed zeros, poles, NaN, infinities, overflow and subnormals. | all three |
| `fixtures/km`, `fixtures/meters` | cheap-ruler's own test points and lines (`tests/fixtures/lines.rs`) at its test latitude: consecutive points, consecutive triples and every line segment. | all three |
| `spec/<test>` | The positions of the style spec's distance expression tests (`tools/expression-test/testdata/style-spec/tests/distance/**/test.json`: the expression's GeoJSON, then the evaluated features), up to 12 per test, with a meters ruler at the first position's latitude: every pair, and every position against every consecutive pair. mln-rs measures tile-space positions converted back to longitude and latitude, so these are the spec's inputs, not the exact values it measures. | all three |

`fixtures.tsv` holds the inputs and expectations of cheap-ruler's own
`test_distance` (`port__lib__cheap_ruler__test_distance`): `point` rows (x, y)
from `tests/fixtures/lines.rs` `POINTS`, and `turf_distance` rows from
`tests/fixtures/turf.rs` `DISTANCE`.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another cheap-ruler version.
