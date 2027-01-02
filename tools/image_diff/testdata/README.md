# image_diff goldens

What Rust's `image_diff::differing_pixels` (tools/image-diff) and
`blazediff::diff` 8.1.3 (blazediff-shared 8.0.0, png 0.18.1, the versions
mln-rs's `Cargo.lock` pins) compute on an aarch64 Mac, for every
expected-image pair the render suite compares and for synthetic pairs. The
tests in `../lib_corpus_test.odin` compare this package and
`third_party/blazediff` against them.

`golden.tsv` holds tab-separated lines, `#` lines being comments:

| Line | Fields | Test |
| --- | --- | --- |
| `image` | index, repository-relative path of an expected PNG (each test's own `expected*.png` under `tools/render-test/testdata/{mln-rs,style-spec}/tests`, then its `tools/render-test/expectations`), width, height, FNV-1a 64 of the straight RGBA8 pixels as the engine's `decode_png` makes them (png's `EXPAND \| STRIP_16`, widened to RGBA), and the PNG's color type and bit depth | `port__corpus__expected_images_decode_as_rusts` |
| `pair` | kind, the two image indices, the threshold's f64 bits, and the outcome of `differing_pixels` on the two images premultiplied as the engine premultiplies, with a diff output | `port__corpus__render_suite_pairs_count_as_rusts__quarter_*` |
| `synth` | case name, FNV-1a 64 of the two input buffers, outcome | `port__corpus__synthetic_pairs_count_as_rusts`, `port__corpus__fused_kernel_verdicts_are_rusts` |
| `fma` | case number, threshold bits, the two pixels (`0xAABBGGRR`), and whether the fused and the unfused YIQ delta exceed the threshold | `port__corpus__fused_kernel_verdicts_are_rusts` |

Pair kinds, at the test's `metadata.test.threshold` (default 0.1285) unless
said: `self`, each expected image against itself (decoded twice, as a
`--self-check` compares); `cross`, each ordered pair of a test's expected
images of one size; `sibling`, a test's first expected image against the
first expected image of the nearest test of the same parent directory with
the same size (next in id order, else previous); `sibling-strict`, the same
at threshold 0.

Outcomes: `count <n> <FNV-1a 64 of the diff output>` (`-` without an
output), `mismatch <w1> <h1> <w2> <h2>` (`DimensionMismatch`), `error
<expected> <actual>` (`InvalidDataSize`), or `panic` where Rust's
`differing_pixels` panics (a buffer of the wrong length), which the Odin code
returns as an `Invalid_Data_Size` error.

Synthetic cases: antialiased discs and lines moved by a sixteenth of a pixel
(widths that are and are not multiples of 4), premultiplied and straight alpha
(blazediff's f64 checkerboard kernel, chunks mixing opaque and translucent
pixels), colors brighter than their alpha, a per-pixel sweep at thresholds 0 to
1000 and NaN, sizes 0×0 to 7×1, 1100-pixel rows (the cold pass's skips), a
1024×768 image (64-pixel blocks), one buffer passed twice, the faded and
transparent backgrounds and `diff_color_alt`, and mismatched sizes. The test
rebuilds each case with the oracle's generators (splitmix64 noise, 4×4-sample
coverage) and checks the input hashes first.

The `fma` pairs are why the Odin code computes as Rust's aarch64 build does:
NEON evaluates a 4-pixel chunk's YIQ delta with fused multiply-adds, the
scalar remainder of a row without, and these pixel pairs fall on either side
of the threshold depending on which. Each is diffed in a 67×1 image with the
pair at column 1 (a vector chunk) and at column 65 (the remainder); Rust's
counts differ between the two. No expected-image pair of the suite is
affected at the thresholds it uses.

Every expected image is 8-bit RGBA without interlacing, the only PNG that the
tests' own decoder reads: the engine's `decode_png`, which reads the others
too, is no dependency of this package.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree. It ran
from the root of mln-rs, on an aarch64 Mac, with the style spec's tests installed.

For the images that mln-rs d24c553fc to 8ed253ce8 changed, `differing_pixels` of mln-rs made their lines again. The two
tests that are new there, `static/light-shadow-intensity/offscreen-roof` and `terrain-ridge`, have none yet.

The files need making again when an expected image, an expectation or a test's
threshold changes, or when mln-rs moves to another blazediff or png version. The
generators in `../lib_corpus_test.odin` (`noise`, `perturb`, `disc`, `line`,
`premultiply`) and its case list must stay exact ports of the oracle's.
