# glam f32 and i64 goldens

What glam 0.34.4 (features `std`, `f64`, `i64`, as mln-rs's workspace
`Cargo.toml` selects them; built for aarch64-apple-darwin in release, so
`Vec4`, `Mat4` and `Quat` are glam's NEON implementations) computes for each
ported `Vec2`, `Vec3`, `Vec4`, `Mat3`, `Mat4`, `Quat` and `I64Vec2` method on a
generated corpus. The tests in `../../f32_neon_mat4_test.odin` run every row
through this package and compare the outputs bit for bit.

| File | What it holds | Test |
| --- | --- | --- |
| `vec2.tsv` | Every ported `Vec2` method (`abs` … `round`). | `port__f32__vec2__matches_glam` |
| `vec3.tsv` | Every ported `Vec3` method, `from_slice` over slices of 3 to 5 elements. | `port__f32__vec3__matches_glam` |
| `vec4.tsv` | Every ported `Vec4` method, with vectors whose pairwise and sequential sums round differently. | `port__f32__neon__vec4__matches_glam` |
| `mat3.tsv` | Every ported `Mat3` method and `Neg` (as `neg`, Odin's `-m`), `Mul<Vec3>` among the `mul_vec3` rows. | `port__f32__mat3__matches_glam` |
| `mat4.tsv` | Every ported `Mat4` method, `Mul<Vec4>` and `Mul<Mat4>` among the `mul_vec4` and `mul_mat4` rows. | `port__f32__neon__mat4__matches_glam` |
| `quat.tsv` | Every ported `Quat` method. | `port__f32__neon__quat__matches_glam` |
| `i64vec2.tsv` | `I64Vec2::abs` (wrapping at `i64::MIN`, as release builds do) and `max_element`. | `port__i64__i64vec2__matches_glam` |

Each line is `<method>\t<inputs>\t<outputs>`, tokens separated by single
spaces: an f32 is the 8 lowercase hex digits of its `to_bits`, an i64 the 16
lowercase hex digits of its two's complement bits, a bool is `true` or
`false`, a `None` is `none`, a slice length or row index is 16 hex digits, a
`Mat3` or `Mat4` is its elements in column-major order. Lines starting with
`#` are comments. The inputs are xorshift64 draws (ordinary magnitudes from
1e-6 to 1e6, arbitrary bit patterns), special values (±0, ±1, half-way cases
of `round`, subnormals, `f32::MIN_POSITIVE`, ±1e38, ±`f32::MAX`, ±∞, NaN,
1 ± ε, π), vectors at the edges of `length` and `normalize` (zero,
underflowing, overflowing, non-finite), angles over multiples of π/8 and
beyond, singular, near-singular, overflowing and non-finite matrices,
affine and perspective matrices, and normalized and arbitrary quaternions.

Two NaNs match whatever their sign and payload: LLVM does not preserve a
NaN's sign or payload through its optimizations, so they differ between
Rust's release build and Odin's unoptimized test build without any
difference in the operations ported; no NaN payload reaches mln-rs's output.
Every other value, signed zeros included, must be identical.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another glam version or when a
method is added to the Odin code (add its rows to the oracle first). The oracle seeds
one generator per file, so adding rows to one file leaves the others unchanged.
