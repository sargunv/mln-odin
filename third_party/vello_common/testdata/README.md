# vello_common goldens

What vello_common 0.5.0, with kurbo 0.13.2 and fearless_simd 1.4.0, makes of
filled paths: the versions that mln-rs's `Cargo.lock` pins.
`strip_generator_test.odin` makes the same and compares every bit.

The results depend on how the SIMD level computes a multiply-add, so there are
two of them:

- `fused` is fearless_simd's level `Neon`, whose multiply-add rounds once, as its
  `Avx2` and `Avx512` do. The files were made on ARM64.
- `separate` is its level `Fallback`, whose multiply-add rounds the product too,
  as its `Sse2`, `Sse4_2` and `WasmSimd128` do.

A digest is an FNV-1a 64 in hex, of values in little-endian order. That of the
lines is of the bits of each line's `p0` and `p1`; that of the strips is of each
strip's `x`, `y` and `alpha_idx` with `fill_gap` in its top bit, then of the
alphas.

`paths.txt` has a block for each path:

| Line | What it holds |
| --- | --- |
| `case` | The name. |
| `viewport` | The width and height in pixels. |
| `rule` | The fill rule. |
| `transform` | The six coefficients of the affine transform. |
| `path` | The path, as SVG writes one with absolute commands. |
| `digests <level>` | The number of flattened lines, and the digests of the lines and of the strips. |
| `strips` | At the level `separate`: `x,y,alpha_idx,fill_gap` of each strip. |
| `segments` | The strips' segments in the whole viewport: `row:first-end@alpha_idx`, in tiles, or without an index for full tiles. |
| `clipped` | The segments in the tiles from (2, 1) up to (6, 4). |
| `alphas` | The alphas in hex, a word for each tile. Only where they are at most 24 tiles. |

Most paths are there with both fill rules. They have straight lines, curves of
every kind, self-intersections, holes, and parts outside each edge of the
viewport; others have a transform or an odd viewport.

`random.txt` has a line for each of 200 seeds: the seed and, for each level
(`fused`, then `separate`), the number of lines and the two digests of the
digests of 50 pseudo-random paths (splitmix64), whose generator the test has too.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree. It
built fearless_simd with its feature `force_support_fallback`, without which
ARM64 has no level `Fallback`.

The files need making again when mln-rs moves to another version of these crates.
