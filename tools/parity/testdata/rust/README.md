# The outcomes of Rust's tests

What each test of [mln-rs](https://github.com/maplibre/mln-rs), the Rust
renderer, did on macOS with Metal. `build.sh gate` and `build.sh parity` expect
the same of this tree. Recorded from commit `5c7a19143` with Rust 1.101.0 on an
Apple M6 with macOS 27.0.1, but for the render suite's other files, which are of
`79a30771c`: the lines of the 14 tests that are new since stand there by hand, with
what the tests do on macOS with Metal. No run has confirmed them on Linux, Windows
or Android. The style spec's tests are those of `mise run deps:style-spec`.

| File                         | Holds                                                                                                                                             | Read by                              |
| ---------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------ |
| `nextest/<crate>.json`       | Unit and integration tests: 4234, of which 4222 pass, 5 are ignored and 7 are skipped                                                             | `tools/parity`                       |
| `nextest/engine-mlt-v2.json` | The 4 unit tests that the engine's feature `mlt-v2`, which is off by default, adds                                                                | the same                             |
| `render-macos-metal.json`    | The render and query tests: 2520, of which 2410 pass and 110 are ignored. `difference` is the share of pixels that differ from the expected image | `build.sh render-test --compare`     |
| `render-macos-vulkan.json`   | The same tests drawn with Vulkan, through MoltenVK: 2413 pass and 107 are ignored                                                                 | `build.sh render-test --compare`     |
| `render-linux-vulkan.json`   | The same on Linux with lavapipe, Mesa's software driver: 2414 pass and 106 are ignored                                                            | `build.sh render-test --compare`     |
| `render-windows-d3d12.json`  | The same on Windows with WARP, Direct3D 12's software adapter: 2412 pass, 107 are ignored and one fails                                           | `build.sh render-test --compare`     |
| `render-android-opengl.json` | The same on Android's emulator with OpenGL ES: 2335 pass, 135 are ignored and 50 fail                                                             | `build.sh render-test --compare`     |
| `render-varying.json`        | Those whose `difference` changes from run to run, though they pass each time                                                                      | the same                             |
| `expression.json`            | The expression tests: 659, of which 98 fail                                                                                                       | `build.sh expression-test --compare` |
| `c-abi.json`                 | The C ABI suite's 501 cases, of which one fails, and its four exit programs                                                                       | `build.sh c-abi-test`                |

## Changing them

Take over a change to a Rust test by hand: a line here, and for a unit test its
row in `names.tsv`, which says where the test is in this tree. A whole suite is
recorded from the root of a checkout of mln-rs as follows.

The render suite, with `<dir>` an absolute path. An image that changed between
three runs belongs in `render-varying.json`.

```sh
cd tools/render-test
MLN_RENDER_BACKEND=metal MTL_DEBUG_LAYER=1 MTL_DEBUG_LAYER_ERROR_MODE=assert \
  cargo run -p mln-rs-render-test --bin render-test -- \
  --manifest manifests/macos-metal.json --output <dir> --jobs 0
jq -r '"[", (map({id, status, difference} + if .ignored then {ignored: true} else {} end | tojson) | join(",\n")), "]"' \
  <dir>/macos-metal.json > render-macos-metal.json
```

With Vulkan, `vulkan` stands in place of `metal` and `MLN_VULKAN_VALIDATION=abort`
is set too, with `VK_DRIVER_FILES` and `VK_LAYER_PATH` naming the manifests of
MoltenVK and of the validation layer. `render-macos-vulkan.json` was recorded
from one run with Homebrew's MoltenVK 1.4.2 and validation layer 1.4.363.0, and
`render-linux-vulkan.json`, on x86-64, from one with lavapipe of Mesa 26.2.4 and
validation layer 1.4.341. Another Mesa can draw some tests' ignored or allowed
pixels differently.

With Direct3D 12, `d3d12` stands in place of `metal`. A device takes WARP only
where there is no other adapter; `render-windows-d3d12.json` was recorded from
one run on x64 Windows 11 whose devices were made on WARP, with the
`dxcompiler.dll` 1.10.2611 that mln-rs pins. There
`static/within/within-feature-geojson` differs by a pixel more than its
allowance. On a graphics card, an AMD Radeon, it passes and two others fail:
`static/raster-npot-mipmap/pitch-60`, whose image shows how the card picks mip
levels, and `static/fill-extrusion-ambient-occlusion-wall/terrain`, whose ground
differs.

`render-android-opengl.json` was recorded from one run on the arm64 emulator of a
Mac, version 36 of Android, started without a window. `cargo build --release
--target aarch64-linux-android` built the runner, `tools/android-test-host` of the
checkout ran it, and `MLN_RENDER_BACKEND` was `gl`. OpenGL ES there is the
emulator's translator over SwiftShader. Most of the tests that fail draw the edges
of fill extrusions a pixel off, and `static/pixel-ratio/veryhigh` is wider than its
widest texture. `static/projection/globe/terrain/heatmap-elevation` and
`static/projection/globe/terrain/vertical-perspective` go past the allowances that
mln-rs has for this emulator, on version 37.4.2 of it.

The expression suite:

```sh
cargo run -p mln-rs-expression-test -- --verbose |
  jq -Rnr '"{\"cases\":[", ([inputs | capture("^\\* (?<status>\\w+) (?<id>\\S.*)$") | {id, status} | tojson] | join(",\n")), "]}"' \
  > expression.json
```

The C ABI suite, with this repository's runner and the library that
`cargo build -p mln-rs-c` builds:

```sh
sh <this repository>/tools/c_abi_test/run.sh --record c-abi.json \
  target/debug/libmaplibre_native_c.dylib
```

The unit and integration tests are those that `cargo nextest run` with
`--message-format libtest-json-plus` reports, in the environment of the render
suite, but for `render_tests_through_the_codec`. The crates that build without
the other backends ran with `metal` in place of `default-backends`; the plugins,
the examples, `mln-rs-plugin-c`, `mln-rs-bench` and `mln-rs-render-test` ran
with their default features, and `mln-rs-example-common` with `webgpu` as well.
`bench` was on for the engine and `mln-rs-builtins`, whose tests also need
`testing` and `gpu-conformance`, and every shader language for `mln-rs-gfx`.
`nextest/engine-mlt-v2.json` is from the engine with `mlt-v2` in place of `mlt`, without
the tests that `nextest/engine.json` has too. `not_in_baseline` lists the tests
that only another backend's feature builds.

`a_gpu_map_draws_and_animates_forecast_icons_and_ocean_pattern` of
`nextest/example-common.json` passed in the recorded run, and is expected to pass
here. Rust's depends on timing: alone on that machine it ends with "frame never
settled" each time.
