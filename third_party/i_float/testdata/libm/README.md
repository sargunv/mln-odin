# libm goldens

What libm 0.2.16 (the version mln-rs's `Cargo.lock` pins through i_float
5.0.0, with libm's default features; built for aarch64-apple-darwin in
release) computes for the routines i_float reaches that are not exact
operations: `log2`, `exp2` and the `scalbn` that `exp2` calls. The tests in
`../../libm_math_exp2_test.odin` and `../../libm_math_scalbn_test.odin` run
every row through this package's port and compare the results bit for bit.

| File | What it holds | Test |
| --- | --- | --- |
| `log2.tsv` | `log2(x)` | `port__libm_math_log2__log2_matches_libm` |
| `exp2.tsv` | `exp2(x)` | `port__libm_math_exp2__exp2_matches_libm` |
| `scalbn.tsv` | `scalbn(x, n)` | `port__libm_math_scalbn__scalbn_matches_libm` |

Each data line is `<inputs>\t<output>`: an f64 is the 16 lowercase hex digits
of its `to_bits`; scalbn's `n` is a decimal `i32` after `x`, separated by one
space. Lines starting with `#` are comments.

The corpus: special values (±0, ±∞, NaNs, the ends of the normal and
subnormal ranges, 1 ± a few ulps, small integers, π, e, √2); for `log2`, every
power of two from 2^-1074 to 2^1023 with its neighbours, values on both sides
of the reduction boundary (√2/2) at normal and subnormal exponents, the
integers 1 to 4096, and the radii of tile-coordinate bounds (extents 256 to
2^20 with buffers) that i_float's adapter takes the logarithm of; for `exp2`,
both sides of every filter boundary (|x| ≥ 1022, x ≥ 1024, x ≤ -1075,
|x| < 2^-54), the table index wrap (`-3/256`), every integer from -1100 to
1100 (the adapter calls `exp2` on `i32` exponents) and every multiple of 1/512
in [-8, 8]; for `scalbn`, a grid of values against exponents at every
prescaling boundary (`i32::MIN` to `i32::MAX`); and, for each, xorshift64 draws
of arbitrary bit patterns and of ordinary magnitudes.

Two NaNs match whatever their sign and payload: LLVM does not preserve a
NaN's sign or payload through its optimizations, so they can differ between
Rust's release build and Odin's test build without any difference in the
operations ported; no NaN payload reaches mln-rs's output. Every other value,
signed zeros included, must be identical.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another libm version. The
generator is seeded per file, so the corpus is the same on every run.
