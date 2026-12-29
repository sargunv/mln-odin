# glam goldens

What glam 0.34.3 (features `std`, `f64`, `i64`, as mln-rs's workspace
`Cargo.toml` selects them; built for aarch64-apple-darwin in release) computes
for each ported method on a generated corpus. The tests in `../lib_test.odin`
run every row through this package and compare the outputs bit for bit.

| File | What it holds | Test |
| --- | --- | --- |
| `dvec2.tsv` | Every ported `DVec2` method (`abs` … `try_normalize`). | `port__f64__dvec2__matches_glam` |
| `dvec3.tsv` | Every ported `DVec3` method. | `port__f64__dvec3__matches_glam` |
| `dvec4.tsv` | Every ported `DVec4` method. | `port__f64__dvec4__matches_glam` |
| `dquat.tsv` | Every ported `DQuat` method and operator (`Mul<f64>` as `mul_f64`, `Add` as `add`, `Neg` as `neg`), and `DQuat::from_euler` for all 24 `EulerRot` orders over a grid of right angles plus random and special angles. | `port__f64__dquat__matches_glam` |
| `dmat.tsv` | Every ported `DMat2`, `DMat3` and `DMat4` method and operator (`Mul<DVec>` as `mul_vec*`, `Mul<DMat>` as `mul_mat*`, `Mul<f64>` as `mul_scalar`), each prefixed with its type (`dmat4_inverse`), and `dcamera::rh::proj::opengl::{perspective, orthographic}` (`opengl_perspective`, `opengl_orthographic`). | `port__f64__dmat__matches_glam` (`../f64_dmat4_test.odin`) |

The f32 and i64 types' goldens (`Vec2` … `Quat`, `I64Vec2`) are in `f32/`, from their own oracle; `f32/README.md`
describes them.

Each line is `<method>\t<inputs>\t<outputs>`, tokens separated by single
spaces: an f64 is the 16 lowercase hex digits of its `to_bits`, an f32 (from
`DMat4::as_mat4`) the 8 of its `to_bits`, a bool is `true` or `false`, a
`None` is `none`, an `EulerRot` or a row or column index is its value in 16
hex digits, and a matrix is its elements in column-major order. Lines starting with `#` are comments. The inputs are
xorshift64 draws (ordinary magnitudes from 1e-12 to 1e12, arbitrary bit
patterns), special values (±0, ±1, half-way cases of `round`, subnormals,
`f64::MIN_POSITIVE`, ±1e300, ±`f64::MAX`, ±∞, NaN, 1 ± ε, π), vectors at the
edges of `length` and `normalize` (zero, underflowing, overflowing,
non-finite), normalized and arbitrary quaternions, and `slerp` pairs on both
of its branches (nearly equal, equal, opposite, unrelated). The matrices are
random, ordinary, singular (a column a multiple of another), near-singular,
diagonals with tiny and huge entries (a subnormal determinant, an overflowing
cofactor), rotation products, affine transforms and camera-like chains
(projection × pitch × bearing × translation × scale, the shape of mln-rs's
view and tile matrices); the projections take the fields of view, aspects and
planes mln-rs's camera passes, the orthographic bounds its tile and viewport
ones, plus degenerate ones.

Two NaNs match whatever their sign and payload: LLVM does not preserve a
NaN's sign or payload through its optimizations (it may fold `x * -1.0` into a
negation, for one), so they differ between Rust's release build and Odin's
unoptimized test build without any difference in the operations ported; no
NaN payload reaches mln-rs's output. Every other value, signed zeros
included, must be identical.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another glam version or when a method is added to the Odin code (add its
rows to the oracle first). The oracle seeds one generator per file, so adding rows to one file leaves the others
unchanged.
