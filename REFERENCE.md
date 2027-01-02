# Reference

The details behind [README.md](README.md): what has run where, the packages and how they
map to the Rust crates, every command, each system, and what differs from Rust.
[CONTRIBUTING.md](CONTRIBUTING.md) has the conventions of the code.

## What works

Maps draw on macOS, Linux, Windows, iOS, Android and in browsers, from Odin or,
outside a browser, through the same C API as mln-rs's `ffi/c`. The code uses only
Odin's own packages and the system's libraries, and for Direct3D 12 Microsoft's
shader compiler.

macOS with Metal is the reference. There `mise run gate` runs mln-rs's tests and
suites, and each test that both run ends as it does in Rust, the failures included:

| Suite                      | Outcomes equal to Rust's                               |
| -------------------------- | ------------------------------------------------------ |
| Unit and integration tests | 4,222; with the port's own, more than 11,700 pass      |
| Render and query tests     | 2,520: 2,410 pass, and 110 are on mln-rs's ignore list |
| Expression tests           | 659: 561 pass, and 98 are failures that mln-rs expects |
| C ABI tests                | 505: 504 pass, and one fails with both libraries       |

These are the runs of the same render suite and C ABI suite by system and backend.
A render test that isn't counted here is on the ignore list that mln-rs has for the
system. The rows of Linux, Windows, iOS and Android are of mln-rs 79a30771c, which had
14 render tests less:

| System          | Backend            | Ran on                | Render suite              | C ABI suite           |
| --------------- | ------------------ | --------------------- | ------------------------- | --------------------- |
| macOS, arm64    | **Metal**          | Apple's GPU           | 2,410 pass, none fails    | 504 pass, 1 fails (a) |
|                 | Vulkan (b)         | Apple's GPU, MoltenVK | 2,413 pass, none fails    | 511 pass, none fails  |
| Linux, x86-64   | **Vulkan**         | Mesa's lavapipe       | 2,400 pass, none fails    | 529 pass, none fails  |
|                 |                    | Intel GPU             | 2,399 pass, 1 fails (a)   | 529 pass (c)          |
|                 |                    | AMD GPU               | 2,397 pass, 3 fail (a)    | 529 pass (c)          |
|                 | OpenGL ES          | Mesa's llvmpipe       | 2,400 pass, none fails    | 512 pass, none fails  |
|                 |                    | Intel GPU             | 2,399 pass, 1 fails (a)   | 512 pass, none fails  |
|                 |                    | AMD GPU               | 2,393 pass, 7 fail (a)    | 512 pass, none fails  |
| Windows, x86-64 | **Vulkan**         | AMD GPU               | 2,397 pass, 3 fail (d)    | 510 pass, 10 fail (e) |
|                 | Direct3D 12        | WARP                  | 2,398 pass, 1 fails (a)   | has no such cases     |
|                 |                    | AMD GPU               | 2,397 pass, 2 fail (a)    |                       |
| iOS, arm64      | **Metal**          | the simulator         | 2,395 pass, none fails    | not run               |
| Android, arm64  | **Vulkan**         | the emulator          | 2,400 pass, none fails    | 486 pass, 14 fail (f) |
|                 | OpenGL ES          | the emulator          | 2,321 pass, 50 fail (a)   | 460 pass, 20 fail (f) |
| Browsers        | **WebGPU**, WebGL2 | Chrome on macOS       | 21 views, as on Metal (g) | has none              |

The backend in bold is the system's default.

- (a) The same tests fail with mln-rs there.
- (b) In builds that turn it on ([Scope](#scope)).
- (c) The cases that draw to a surface ask for Mesa's lavapipe, and use it here too.
- (d) The three tests that fail on an AMD GPU with Linux.
- (e) Nine present to a window and ran without a desktop; in a desktop's session
  eight of them pass, and the ninth reads another red from the screen than it drew.
  The tenth needs a Vulkan driver that exports Direct3D 12's fences.
- (f) Fourteen need the cache database, which Android lacks. With OpenGL ES six more
  need a window that the suite makes only for Vulkan.
- (g) The page of `examples/web` draws them, and at most 0.3% of an image's pixels
  differ from this library's render with Metal ([Browsers](#browsers)).

The unit tests pass on all of these systems but browsers, which have checks of their
own. Those of a service that a system lacks are skipped, and the two that run a whole
render suite end as its row above says. The expression suite ends the same way on
macOS, Linux, Windows and Android.

These are the services of each system that the library uses. On Linux and Windows
they load as the program runs:

- **Linux.** HTTP is libcurl's, fonts are found with fontconfig, and ICU sorts and
  formats. Without one of them the log says so, and requests fail, there are no
  system fonts, or strings compare by code point. The desktop example opens its
  window through X11, which a Wayland desktop has as XWayland, and draws with
  OpenGL ES for `--backend=opengl`. It has run on virtual displays, not on a
  monitor.
- **Windows.** HTTP is WinHTTP's, fonts are found with DirectWrite, and Windows'
  own ICU, which came with Windows 10 1903, sorts and formats. The desktop example
  opens a Win32 window and switches between Vulkan and Direct3D 12 as it runs.
  Either shares its frames as DXGI textures. Direct3D 12 needs `dxcompiler.dll`
  on the `PATH` or beside the program; Odin's `vendor/directx/dxc` has one.
- **iOS.** The same frameworks as on macOS. Nothing has run on an iPhone
  ([iOS](#ios)).
- **Android.** Maps draw into the app's window at the pace of Android's
  choreographer, or into hardware buffers that the app takes, and dynamic images
  copy from hardware buffers that it fills. HTTP is `HttpURLConnection`'s, fonts are
  found with Android's font matcher, its ICU sorts and formats, and the library's
  log goes to logcat. Nothing has run on a phone ([Android](#android)).
- **Browsers.** The page's thread draws the map while Web Workers lay out its tiles
  ([Browsers](#browsers)).

These parts of mln-rs are missing:

- Video sources, but on macOS and iOS.
- The offline database on Android. A browser has none in mln-rs either.
- mln-rs's backend on wgpu, for WebGPU outside a browser, and OpenGL on macOS and
  Windows.
- OpenHarmony, FreeBSD, Windows on Arm, visionOS, tvOS and Mac Catalyst. Linux on
  arm64 is type-checked and has not run.
- Android's `HttpEngine`.
- In a browser, the C API, WebAssembly plugins, `ffi/web-shaper` and the
  showcases of the example apps.
- `tools/binary-size` and `tools/device-farm`.

The known faults are [issues](https://github.com/sargunv/mln-odin/issues).

Measured with mln-rs's benchmarks on a Mac, both built for release, the port runs as
many instructions as the Rust code (1.0 times) and makes 0.3 times its allocations, as
geometric means of 130 scenarios.

## Layout

| Directory                               | What it holds                                          |
| --------------------------------------- | ------------------------------------------------------ |
| `facade`, `engine`, `style`, `builtins` | The renderer: its API, the map, styles and layer types |
| `gfx`, `backends`                       | The GPU interface, and the graphics APIs behind it     |
| `plugin_sdk`, `plugins`                 | Layer, source and expression plugins                   |
| `ffi`                                   | The C API, and the runtime under it                    |
| `examples`, `tools`                     | Example apps; test runners, generators and the linter  |
| `support`, `sys`, `third_party`         | Helpers, the system, and ported parts of Rust crates   |
| `upstream`                              | Headers, test data and other files copied from mln-rs  |

## Packages

The repository's root is the Odin collection `mln`, so `import "mln:engine"`
names the directory `engine`. Each Rust crate is one package.

| Package                                              | Rust crate                                   | What it holds                                                                                                                                             |
| ---------------------------------------------------- | -------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `facade`                                             | `src` (`mln-rs`)                             | One API over the engine and its built-in types, for apps in Odin                                                                                          |
| `engine`                                             | `crates/core/engine`                         | The map: camera and gestures, sources and tiles, workers, placement, text and images, storage and offline regions, the renderer, queries, plugin registry |
| `builtins`                                           | `crates/core/builtins`                       | The style spec's layer and source types, registered with the engine                                                                                       |
| `style`                                              | `crates/core/style`                          | Style documents: parsing, layers, sources, properties, expressions, transitions                                                                           |
| `wire`                                               | `crates/core/wire`                           | The binary encoding of values that cross to workers and plugins                                                                                           |
| `gfx`                                                | `crates/core/gfx`                            | The GPU interface that the engine draws through                                                                                                           |
| `backends/d3d12`                                     | `crates/backends/d3d12`                      | That interface on Direct3D 12, whose HLSL DXC compiles when a program is made                                                                               |
| `backends/gl`                                        | `crates/backends/gl`                         | That interface on OpenGL ES 3.0 and OpenGL 3.3, through EGL, and on a browser's WebGL2                                                                   |
| `backends/glsl`                                      | `crates/backends/glsl`                       | The compiler of the programs' Vulkan modules, which `tools/spirv` runs                                                                                    |
| `backends/metal`                                     | `crates/backends/metal`                      | That interface on Metal                                                                                                                                   |
| `backends/vulkan`                                    | `crates/backends/vulkan`                     | That interface on Vulkan                                                                                                                                  |
| `backends/webgpu`                                    | `crates/backends/webgpu`                     | That interface on a browser's WebGPU                                                                                                                      |
| `plugin_sdk`                                         | `crates/plugin-sdk`                          | What a plugin is written against                                                                                                                          |
| `plugins/*`                                          | `crates/plugins/*`                           | The plugins, one package each                                                                                                                             |
| `ffi/runtime`                                        | `ffi/runtime`                                | Maps, sessions and frame pacing behind thread-safe handles                                                                                                |
| `ffi/c`                                              | `ffi/c`                                      | The C API                                                                                                                                                 |
| `ffi/plugin_abi`, `ffi/plugin_c`                     | `ffi/plugin-abi`, `ffi/plugin-c`             | The plugin ABI's messages, and the SDK for plugins built as libraries of their own                                                                        |
| `examples/desktop`, `examples/custom_layer`          | `examples/desktop`, `examples/custom-layer`  | A map in a window, and a layer plugin in one file                                                                                                         |
| `examples/web`                                       | `examples/web`                               | A map in a web page                                                                                                                                       |
| `examples/common`                                    | `examples/common`                            | The showcases that the example apps share                                                                                                                 |
| `tools/render_test`, `tools/expression_test`         | `tools/render-test`, `tools/expression-test` | The runners of the render, query and expression suites                                                                                                    |
| `tools/c_abi_test`                                   | `tools/c-abi-test`                           | The C ABI suite's runner and its CMake project                                                                                                            |
| `tools/plugin_programs`                              | none                                         | The plugins' shader programs, for the tests and tools that compile them                                                                                   |
| `tools/spirv`                                        | `tools/spirv`                                | The generator of the programs' Vulkan modules                                                                                                             |
| `tools/wgsl_test`                                    | none                                         | The compilation of every shader's WGSL in a browser                                                                                                       |
| `tools/wasm_test`                                    | none                                         | The engine as a WebAssembly module, and its checks in Node.js and a browser                                                                               |
| `tools/webgpu_test`                                  | none                                         | The WebGPU backend's checks as a WebAssembly module, and frames of maps, in a browser                                                                     |
| `tools/webgl2_test`                                  | none                                         | The same for the OpenGL backend on a browser's WebGL2                                                                                                     |
| `tools/image_diff`                                   | `tools/image-diff`                           | The render tests' image comparison                                                                                                                        |
| `tools/bench`, `tools/bench_snapshot`                | `tools/bench`, `tools/bench-snapshot`        | The benchmarks, and the maker of their map data                                                                                                           |
| `tools/c_abi_gen`, `style_codegen`, `unicode_tables` | the crates of the same names                 | Generators, below                                                                                                                                         |
| `tools/derive_gen`                                   | `crates/core/style-derive`, `wire-derive`    | A generator in place of the derive macros and `macro_rules!`                                                                                              |
| `tools/lint`, `tools/parity`                         | none                                         | The linter, and the comparison of test outcomes with Rust's                                                                                               |
| `tools/ios_test_host`                                | `tools/ios-test-host`                        | What starts a test program in the iOS simulator, in its directory or inside an app                                                                        |
| `tools/android_test_host`, `support/test_host`       | `tools/android-test-host`                    | What runs a test program on Android, in the process of a Java VM                                                                                          |
| `tools/test_runner`                                  | none                                         | What `build.sh test` runs, in Python: it builds each package's tests, runs them and reports                                                               |
| `tools/common`                                       | none                                         | What the tools share: child processes, directories, error texts                                                                                           |
| `support`                                            | none                                         | What Rust's standard library does and Odin's doesn't: reference counts, closures, channels, float text, sorts, logging; `support/testkit` is for tests    |
| `sys/platform`                                       | none                                         | What the libraries ask of the system: files, mapped memory, dynamic libraries, threads, the clock and error texts                                         |
| `sys/darwin`, `sys/sqlite3`                          | none                                         | Bindings to macOS and to the system's SQLite                                                                                                              |
| `sys/curl`, `sys/fontconfig`, `sys/x11`              | none                                         | Bindings to these libraries of a Linux system, which load as the program runs                                                                             |
| `sys/winhttp`, `sys/dwrite`, `sys/iphlpapi`          | none                                         | Bindings to WinHTTP, DirectWrite and IP Helper on Windows, which load as the program runs                                                                 |
| `sys/icu`                                            | none                                         | Bindings to the ICU of a Linux system or of Windows, which loads as the program runs                                                                      |
| `sys/jni`                                            | none                                         | Calls to Java on Android, by names and signatures                                                                                                         |
| `sys/web`                                            | none                                         | The JavaScript that instantiates a WebAssembly module that Odin compiled, and the numbers of the JavaScript values that the module's code holds           |
| `third_party/*`                                      | the dependencies in `Cargo.lock`             | The parts of those crates that mln-rs reaches, one package each                                                                                           |

A package that holds code from another crate also holds that crate's license
files, in `licenses/<crate>/` where it has code from more than one. The second
table of `rust_files.tsv` lists the crates, their versions and those files.

A package imports only packages below it. From the bottom: `support`, `sys` and
`third_party`; `wire`, `gfx` and `plugin_sdk`; `style`, `backends/*` and
`ffi/plugin_abi`; `engine`; `builtins`; `facade` and `ffi/runtime`; `ffi/c`, the
examples and the suites' runners. A plugin imports `plugin_sdk` and none of the
renderer's packages, which only its tests use. [`packages.json`](packages.json)
lists each package with its layer and the packages it may import, which the
linter holds it to, and `sh build.sh packages` prints them in order.

## Finding your way from Rust

A package's path is its crate's path without `crates/`, `crates/core/` and
`src/`, with `-` as `_`. An Odin package is one flat directory, so a module's
path becomes a file name. [`rust_files.tsv`](rust_files.tsv) names each file's
Rust source and its license, and says which files have none:

| Rust                                     | Odin                                                   |
| ---------------------------------------- | ------------------------------------------------------ |
| `crates/core/engine/src/render/terrain/` | `engine/render_terrain.odin`, `render_terrain_*`       |
| `#[cfg(test)] mod tests` in `x.rs`       | `x_test.odin`                                          |
| a test target, `<crate>/tests/<name>.rs` | the package `<crate>/tests/<name>`                     |
| `#[cfg(target_os = "macos")]`            | `x_darwin.odin`, with `x_stub.odin` for what is left   |
| a feature in `Cargo.toml`                | a `#config` define in the package's `config.odin`      |
| `struct CanonicalTileId`                 | `Canonical_Tile_ID`                                    |
| `CanonicalTileId::new`, `::children`     | `canonical_tile_id_make`, `canonical_tile_id_children` |
| `impl Drop`                              | `<type>_destroy`, which the owner calls                |
| `Result<T, E>`                           | `(T, E)`, whose zero `E` is success                    |
| a trait object                           | a struct of procedures and a data pointer              |

A long module is split into parts, `x_2.odin` and so on. `make` returns a value,
`create` a pointer that its `destroy` frees, and `init` fills one in place.
`x_destroy(self: ^X)` frees what `self` owns and leaves the zero value. `self`
is not nil unless the comment says so. Destroying a zero value does nothing. In
a type with an `arc` header, a destroy leaves the header as it is. Package
clauses are `mln_` and the path, as in `package mln_ffi_c`. A test keeps its
Rust name with `::` as `__`; `port__*` tests have no Rust counterpart.

## Scope

The platforms are those of [What works](#what-works), macOS the most complete.
The code keeps mln-rs's seams for others:

- The engine draws through the `Gpu` interface of `gfx`, and only a file for
  each backend, `engine/target_backends_metal.odin`, `_vulkan.odin`, `_d3d12.odin`,
  `_gl.odin`, `_gl_js.odin` and `_webgpu_js.odin`, ties it to one. Defines turn them on:
  `MLN_ENGINE_METAL` and `MLN_ENGINE_WEBGPU`, on by default, `MLN_ENGINE_VULKAN`
  with `MLN_GFX_SPIRV`, on by default on Linux, Android and Windows,
  `MLN_ENGINE_D3D12` with `MLN_GFX_HLSL`, on by default on Windows, and
  `MLN_ENGINE_GL` with `MLN_GFX_GLSL_ES`, on by default on Linux and Android,
  which in a browser is WebGL2.
  Shader programs have a source for each shading language. Metal's, Vulkan's,
  OpenGL's, WebGPU's and Direct3D 12's are filled in, and a build keeps the text
  of its own backends' (`gfx/config.odin`). Another backend is a package under
  `backends/`, a file like that one, its sources and a define that turns it on.
- Files, threads and what else every system has are behind `sys/platform`. Other
  code that calls the system is in `_darwin.odin` files. Each has a stub with
  the same procedures. Where macOS and iOS differ, there is a `when` over
  `ODIN_PLATFORM_SUBTARGET`, or a pair of files such as
  `engine/frame_pacer_appkit_darwin.odin` and `_uikit_darwin.odin`. To keep the
  stubs complete, `build.sh check` type-checks the libraries for Windows, for
  Linux on arm64 and x86-64 and, without the tools, for Android and for
  WebAssembly in a browser (`js_wasm64p32`). Of those, the builds for x86-64,
  Windows' and Linux's, are linked and tested on such machines, Android's on its
  emulator ([Android](#android)), and the one for browsers is linked and run
  ([Browsers](#browsers)). Another platform replaces
  stubs with files of its own.
- The C API has every function of the headers. One that is for another backend
  or platform checks its arguments and returns `MLN_STATUS_UNSUPPORTED`.

Of mln-rs, this tree leaves out what [What works](#what-works) lists as missing,
and the tests of unwinding and of what Rust's compiler refuses.

The second version of MapLibre's tile format is read only by builds with
`-define:MLN_ENGINE_MLT_V2=true`, as it is off by default in mln-rs too.

## Building and testing

`mise install` installs the pinned compiler, formatter, CMake, and for the
WebAssembly builds Node.js, LLVM's linker and Binaryen. The tests, the gate and
the suites' comparisons also need Python 3, and all of it Xcode's command line
tools. Each task runs the command of `build.sh` that has its name, and
`sh build.sh --help` has the details. Arguments for a suite's own runner go
after `--`.

On Windows `sh build.sh` runs in the shell of Git for Windows, with Odin and
Python 3 on the `PATH` and the C++ tools and SDK that Visual Studio's installer
has. Its Python is `python3` there too.

| Command                                  | What it does                                                                           |
| ---------------------------------------- | -------------------------------------------------------------------------------------- |
| `mise run check [package...]`            | Type-checks packages with their tests and the vet flags, then for the other systems    |
| `mise run check-features [set...]`       | Repeats that under each Cargo feature set; `--list` names them                         |
| `mise run test [package [test...]]`      | Runs tests, with leaks as failures and Metal's API validation on; tests may be globs   |
| `mise run parity [package...]`           | Compares the outcomes that `build.sh test` wrote with those of Rust's tests            |
| `mise run lint`, `mise run fmt`          | The linter, and the formatter; `mise run fmt --check` only checks                      |
| `mise run gen`                           | Writes the generated files again; `--check` only checks                                |
| `mise run build dylib`                   | Builds the C library; `lib` for the static one, `--release` to optimize                |
| `mise run build exe examples/desktop`    | Builds a program, here `target/debug/desktop`                                          |
| `mise run expression-test`               | The expression suite                                                                   |
| `mise run render-test -- --output <dir>` | The render and query suites; add `--filter /line-dasharray/ --jobs 0` for some of them |
| `mise run c-abi-test`                    | Rust's C ABI suite against this C library; `MLN_RENDER_BACKEND=vulkan`, or `gl` on Linux |
| `mise run wgsl-test`                     | Compiles every shader's WGSL in a headless Chrome's WebGPU                             |
| `mise run wasm-test`                     | Runs the engine as a WebAssembly module, in Node.js and in a headless Chrome's worker  |
| `mise run webgpu-test`                   | Runs the WebGPU backend's checks in a headless Chrome, and matches maps drawn there    |
| `mise run webgl2-test`                   | Runs the OpenGL backend's checks on Chrome's WebGL2, and matches maps drawn there       |
| `mise run web-check`                     | Compares maps that the web page draws there with this system's renders of them         |
| `mise run wasm tools/wasm_test`          | Builds such a module and prints its sizes; `--release` optimizes it with `wasm-opt`    |
| `mise run web`                           | Builds `examples/web`, a map in a web page, into `target/debug/web`                    |
| `mise run bench -- --filter <scenario>`  | The benchmarks; `--compare <ref>` compares this tree with another commit               |
| `mise run gate`                          | Every check above but the benchmarks, against Rust's outcomes                          |

The tests and suites read the style spec's shared tests, 165 MB that the first
`mise run` downloads into `upstream/`. `build.sh` doesn't: without mise's tasks,
run `mise run deps:style-spec` once.

Builds and reports go to `target/`. Tests of packages with threads run in a
process each; `build.sh test --isolated` does so for any package. On macOS tests
that draw need a Metal device and fail without one, unless `MLN_REQUIRE_METAL=0`
is set, which passes them unrun. On other systems a test of what the library or
the machine lacks, such as Android's cache database or a graphics device, is
skipped, and the last lines count them by what they need. On Linux the tests need
libcurl, fontconfig and ICU 62 or later, and those that draw a Vulkan device, for
which Mesa's software driver, lavapipe, will do. On Windows they draw with Direct3D
12, unless `MLN_RENDER_BACKEND` names another backend. The render suite reads
`upstream/tools/render-test/manifests/macos-metal.json`, `macos-vulkan.json`
with `MLN_RENDER_BACKEND=vulkan`, `linux-vulkan.json` on Linux, or
`windows-d3d12.json` on Windows, and its paths are relative to
`upstream/tools/render-test`. The manifest for Linux allows for
what lavapipe draws, which `VK_DRIVER_FILES` picks; a graphics card's filtering
and rasterization can take a test past its allowance. On Vulkan macOS needs
Homebrew's `vulkan-loader` and `molten-vk`, and `vulkan-validationlayers` to
check the calls. The C ABI suite
needs CMake, a C23 and C++23 compiler and the Vulkan headers and loader
(`mise bootstrap packages apply`), and downloads Unity, its test framework, when
it is first configured. On Windows it needs clang-cl, which `CC` and `CXX` name,
Ninja, `VULKAN_SDK` and the environment of Visual Studio's x64 tools. The
benchmarks need their map data (`mise run bench:fixtures`).

To call the compiler yourself, pass
`-collection:mln=<absolute path of the repository>` and the flags at the top of
`build.sh`.

## iOS

Building for iOS needs Xcode with its iOS platform, not only the command line
tools. `sh build.sh build lib --ios` builds the static C library for iPhones
into `target/ios/iphoneos/debug`, and `--ios-simulator` the one for the
simulator into `target/ios/iphonesimulator/debug`; `dylib` and `--release` work
as they do for macOS. The oldest iOS that they run on is 17.4.

`sh build.sh test --ios [package [test...]]` builds the libraries' tests for the
simulator and runs them there. `sh build.sh render-test --ios --output <dir>`
does so with the render suite, with `ios-metal.json`. Its outcomes are those of
macOS, but for `static/pixel-ratio/veryhigh`, which is wider than the
simulator's widest texture. `MLN_IOS_SIMULATOR` names the simulator, by its name
or its identifier. Without it they use one called `mln-odin`, which the first
run makes and boots. A simulator reads and writes the Mac's files, so the
reports are under `target/ios` and the suite's output is where it is asked for.

With `--ios-app` in place of `--ios`, each program runs inside an app in the
simulator's foreground (`tools/ios_test_host`), as an iPhone would run it.
UIKit has the main thread then, and the tests that start another program fail,
as an app can't.

## Android

Building for Android needs the SDK, in its usual directory or the one that
`ANDROID_HOME` names, with the NDK that mln-rs's mise environment
`target-android` installs; `ANDROID_NDK_HOME` names another.
`sh build.sh build dylib --android` builds the C library for arm64 into
`target/android/arm64/debug`, and `--android-x86-64` for x86-64 into
`target/android/amd64/debug`. It runs on Android 10 (API level 29) and later. An
app can't load Android's SQLite, so there is no cache database, and the ambient
cache is in memory.

An app calls `mln_android_init` with its JNI environment and a `Context` before it
makes a runtime. From then on the library reads the app's assets, follows the
network's state and finds the system's fonts, by the app's languages. HTTP and
the locale-sensitive expressions need only the Java VM. `HttpURLConnection` is the
one transport: `HttpEngine`, which Android 14 has, is not used.

`sh build.sh test --android [package [test...]]` runs the tests, and
`render-test --android --output <dir>`, `expression-test --android` and
`c-abi-test --android` the suites. The render suite takes `android-vulkan.json`, or
with `MLN_RENDER_BACKEND=gl`, `android-opengl.json`. Each program is a shared
library that a Java VM loads, as an app's code is (`tools/android_test_host`), and
runs as the device's shell user. `MLN_ANDROID_DEVICE` names the device, as `adb devices` does.
Without it they use an emulator called `mln-odin`, which the first run makes and
starts from the system image `system-images;android-36;default;<ABI>`. That needs
the SDK's emulator, platform tools and build tools, and a JDK on the `PATH`. The
files that the tests read are copied to `/data/local/tmp/mln-odin` of the
device, and the reports come back to `target/android`.

The process of a Java VM ends with the first test that hangs or whose assertion
fails, as Android ends no thread from another. The runner reports that test and
runs the rest again, but the text of that failure is lost.

The emulator's Vulkan driver now and then deadlocks when several threads create a
process's first devices, buffers and images at once. The first tests of
`backends/vulkan` then hang, and pass when the runner runs them again on their own.

The emulator's OpenGL ES draws the edges of fill extrusions a pixel off in most of the
50 render tests that fail there, as they do with mln-rs:
`--compare tools/parity/testdata/rust/render-android-opengl.json` passes when every
test ends as mln-rs's did.

In the C ABI suite the cases fail that need a cache database, and with OpenGL the six
that draw to a surface of the suite's graphics fixture, which makes Android windows
only with Vulkan.

## Browsers

`mise run wasm <package>` builds a program for `js_wasm64p32` into
`target/debug/<name>.wasm`. In JavaScript, `start` of `sys/web/module.js`
instantiates it with the imports of `engine/web.js` and
`backends/webgpu/webgpu.js`, in a page or a Web Worker:

```js
import { webgpuImports } from "./backends/webgpu/webgpu.js";
import { engineImports } from "./engine/web.js";
import { start } from "./sys/web/module.js";

const module = await start(fetch("app.wasm"), {
  imports: [engineImports, webgpuImports],
});
```

With `--webgl2` it builds `<name>-webgl2.wasm`, which draws with WebGL2 instead and
takes the `webgl2Imports` of `backends/gl/webgl2.js`, so a browser loads the code and
the shaders of one of the two.

The program's `main` calls `mln_engine.web_start`, which sends the log to the
console. The module has one thread. A context's pool and its requests run on
that thread's event loop, in slices of some milliseconds
(`engine/web_pump_js.odin`). Its memory isn't shared, so the page needs no
cross-origin isolation.

The browser's services take the place of the system's (`engine/web_services.js`,
`style/web.js`): `fetch` and its HTTP cache for requests, `createImageBitmap` for
images, a canvas for the glyphs of the device's fonts, `Intl` for collation and
number formats, and the page's `online` and `offline` events. With
`(module) => engineImports(module, { preloaded })` the engine takes responses that
the page fetched ahead. Node.js has `fetch` and `Intl` alone.

A map draws into a canvas (`mln_engine.device_surface_web_canvas`) or the app's own
`GPUTexture`s (`mln_engine.borrowed_ring_webgpu`) or `WebGLTexture`s
(`mln_engine.borrowed_ring_gl`), which JavaScript passes as an index of
`module.objects`. The browser gives a WebGPU device only on a later turn of the event
loop, and restores a lost WebGL2 context on one: `mln_engine.map_set_target_async`
waits for it, and the app's animation frames then call `mln_engine.map_render`.

Tile workers lay out a map's tiles in Web Workers, each with an instance of the
module and its own memory, so that the map's thread goes on drawing. The app has the
map's module start them, before the map gets its target:

```js
import { configureTileWorkers } from "./engine/web_tile_workers.js";

configureTileWorkers(module, {
  spawn: () => new Worker(new URL("tile-worker.js", import.meta.url), { type: "module" }),
});
```

Such a Web Worker's script calls `serveTileWorkers`, and the module exports a
procedure for it that calls `mln_engine.web_tile_worker_serve` with the registry that
its maps have. By default there is one fewer than the browser's logical processors, at
most four. One that panics or stops answering is replaced, and its tiles are laid out
again. Without them, the map's thread lays the tiles out between its frames.

There is no offline database there.

`examples/web` is a map in a page, with the gestures of `mln_engine`'s recognizer
and a picker for the styles of the catalog. `mise run web --release` puts the page
into `target/release/web`, static files that any server can serve:

```sh
python3 -m http.server --directory target/release/web
```

Its URL takes `style=<a key of styles.json, or a style's URL>`, `backend=webgpu` or
`webgl2`, `debug` to show how long the frames take, `workers=<n>` for another number of
tile workers, and the camera, `#zoom/latitude/longitude[/bearing/pitch]`. It draws with
WebGL2 where the browser has no WebGPU, or loses its device twice within a minute. The
module runs on the page's own thread, where its frames keep the display's pace and follow
the input at once, and starts the tile workers. Browsers offer WebGPU only to pages over
HTTPS or from `localhost`.
`.github/workflows/pages.yml` deploys the page to
[GitHub Pages](https://code.sargunv.dev/mln-odin/).

`mise run web-check` checks that page in a headless Chrome (`examples/web/check`). It
loads views of the render suite without a network, reads each frame back in the page, and
has the suite's runner compare it with its own render: on a Mac, Chrome's WebGPU with this
library's Metal. Two of the views drag and pinch the map first. Chrome draws with
SwiftShader, its software renderer, whose edges and shadows differ in a few pixels; with
`--gpu` it draws on the machine's GPU. The page draws every view with WebGPU and then with
WebGL2, or with `--backend` with one of them. The check also has the module panic, which
the page must show, and with WebGPU Chrome's GPU process crash, after which the page must
load again, and after a second crash draw with WebGL2. In a browser without a WebGPU
adapter it must draw with WebGL2 by itself.

## The C library

`mise run build dylib` builds `ffi/c` into
`target/debug/libmaplibre_native_c.dylib`, and `lib` into the `.a` beside it;
with `--release` both are under `target/release`. On Linux it is a `.so`, and on
Windows `maplibre_native_c.dll` with its import library beside it. It implements the headers in `upstream/ffi/c/include`, the ones that the Rust crate
implements, so a host can be linked with either. The library exports the
functions of the headers and no other symbol: `ffi/c/exports_generated.txt`
lists them, and a build whose symbols differ from the list fails.

The headers are the contract, and stay as mln-rs has them. When a newer copy
declares another function, run `mise run gen` and define it in the file of the
header's name, as the comment at the top of `ffi/c/lib.odin` describes. Until
then its export returns `MLN_STATUS_UNSUPPORTED`. `upstream/ffi/c/README.md` has
the API's own rules.

## Sprites from plugins

A sprite plugin makes the images of a sprite collection when a layer uses them, and can
animate them (`plugin_sdk/sprite.odin`). An app registers it with
`mln_engine.registry_builder_add_sprite_plugin`, and a style names its type:

```json
{
  "sprite": [{
    "id": "status",
    "org.maplibre.mlnrs:type": "pulse",
    "org.maplibre.mlnrs:assets": { "live": { "period-ms": 1200 } }
  }]
}
```

`"icon-image": "status:live"` is then one image, with one phase of its animation, however
many features show it. An asset with a `url` gets that file, and a collection's own `url`
with `{name}` in it serves the names that it doesn't list. The collection's
`org.maplibre.mlnrs:options`, an object, goes to the provider for those names, and for the
assets beneath what each sets itself. An image that the app adds under
the same name hides the plugin's. `prepare` runs on a worker and returns pixels, or a recipe
from which the renderer's instance draws each frame. A library adds one over the plugin ABI
with `mln_plugin_c.plugin_registrar_register_sprite`; the draws and resources that a frame
gets are valid only during its call. mln-rs's `docs/sprite-providers.md` has the rules for
all of them.

`plugins/vector_sprites` has the type `svg`, for SVG documents as `url` or `inline`. Register
it with `mln_vector_sprites.register(&builder.plugin_registrar)`, or load
`ffi/plugin_c/examples/vector_sprites` as a library. A document has at most 1 MiB and loads
nothing else. It is drawn at the density that is asked for, up to 8 pixels for each of its
own and 1024 a side. With `"size": 36`, its longer side has 36 logical pixels, and the
document can have any size of its own.

The type `font` is built in, and takes no plugin: each of its images is a line of text in one
of the style's `font-faces`, so that an icon font or a route shield needs no sprite sheet. It
is an experimental style extension (`mln_engine.registry_builder_enable_experimental_style`):

```json
{
  "font-faces": { "Signs": "https://example.org/signs.woff2" },
  "sprite": [{
    "id": "routes",
    "org.maplibre.mlnrs:type": "font",
    "org.maplibre.mlnrs:font": "Signs",
    "org.maplibre.mlnrs:assets": { "express": "A12" }
  }]
}
```

Without the assets, the name that a layer asks for is the text. A text of one color takes the
icon's color and halo.

## Logging from an Odin app

The library logs events: a level, a target such as `mln_engine::database`, a
message and named fields. `support.log_event` sends each to one receiver:

- An event that the app's own thread logs goes to its `context.logger`, as a
  line of text. `support.subscriber_logger` makes a logger that gets the event
  itself.
- Where `context.logger` isn't set, it goes to the subscriber that
  `support.log_set_global` installed, if there is one. The library's threads and
  the C API have a context of their own, so all their events go there: an app
  that wants every event installs one.

## Generated files

Files named `*_generated.*` and `*_derived.odin` are checked in and written by
`mise run gen`, as are the packs of Vulkan modules (`*.br`, `*.spv`). Change
what they are made from:

| Generator              | Reads                                                          | Writes                                                               |
| ---------------------- | -------------------------------------------------------------- | -------------------------------------------------------------------- |
| `tools/c_abi_gen`      | `upstream/ffi/c/include`, through clang                        | The C API's types, exports and stubs, and the plugin ABI's raw types |
| `tools/style_codegen`  | `upstream/tools/style-codegen/v8.json`, the style spec         | The properties of the layer types in `style`                         |
| `tools/unicode_tables` | the Unicode Character Database, downloaded when it's missing   | The text tables of the engine, `support` and the Unicode packages    |
| `tools/derive_gen`     | the `// derive(...)` and `// impl(...)` comments in the source | Encodings, equality, formatting and property access of those types   |
| `tools/spirv`          | the GLSL of the programs, and the layouts that they declare    | The Vulkan modules of the programs, a pack for each                  |

`tools/spirv` runs the Vulkan SDK's `glslc`, `spirv-opt` and `spirv-val`, and
packs what they make with the Brotli encoder of macOS. It needs them only for a
program whose GLSL has changed. `mise run gen --check` needs none of them: each
pack has the fingerprint of the GLSL that it was compiled from.

The Unicode files are kept in `target/ucd`. `MLN_UCD_DIR` names another
directory with them, for a run without the network;
`tools/unicode_tables/fetch_ucd.sh <dir>` fills one.

## How it is compared with Rust

Rust here is mln-rs at the commit that
[`upstream/README.md`](upstream/README.md) names. To take a later change to one
of its files, change the Odin file that `rust_files.tsv` gives for it, and take
the change's tests as well. Three kinds of checks compare the two:

- The suites run Rust's data. `build.sh gate` compares each render, query,
  expression and C ABI test with the outcome recorded from Rust, so a test that
  Rust fails must fail here as well.
- `build.sh parity` compares the unit and integration tests by name. A Rust test
  that is missing, an extra one, and one that ends differently each fail it.
  [`names.tsv`](names.tsv) says which package and file has each test, and which
  are left out and why. A new Rust test needs a row there.
- `port__*` tests compare what no Rust test pins. Most replay golden files in a
  `testdata/` directory: inputs with what the Rust code, or a crate it depends
  on, answered. The README beside them has the format and the versions. A small
  Rust program wrote each set; the READMEs call it the oracle. It ran on macOS
  on arm64, and another C library rounds some last bits the other way, so on
  other systems floats need only be close, and hashes of them aren't compared
  (`support/testkit/golden.odin`).

  Where mln-rs changed a result and the program didn't run again, the changed
  lines are edited, or are what this tree answers, checked against mln-rs's diff.
  Those are most of all the digests of the shaders, the recorded calls of the
  plugins, the plugin ABI and the conformance cases, and some hashes in the
  engine's tests. They only guard against later changes here. The texts of the 74
  built-in shader programs were compared with mln-rs's directly, and are equal in
  each language, but for comments, spaces and the spelling of the macros that read
  a draw's uniforms.

The outcomes of Rust's tests are in `tools/parity/testdata/rust`, whose README
says how to record them again.

`mise run gate` runs all of it. It prints a line for each step, leaves each
step's output in `target/gate/logs`, and fails if a file changes while it runs.
`MLN_ODIN_GATE_LOCK` names a file to lock during each step, for a machine that
others build on.

## Where it differs from Rust

These are deliberate:

- **Bugs abort.** Odin can't unwind, so nothing catches a panic at the C API. A
  failed assertion or an index out of bounds logs a crash record and ends the
  process, as Rust built with `panic = "abort"` does. Release builds leave out
  assertions and keep bounds checks. Bad input is an error, not a bug: packages
  return one where a Rust dependency would panic on outside data.
- **The system decodes more.** On macOS, WebP is decoded by ImageIO, Brotli by
  libcompression, and the offline database is the system's SQLite; JPEG and
  inflate are `core:image/jpeg` and `core:compress`. A corrupt WebP or JPEG may
  decode here and fail in Rust, or the other way round.
- **On Linux and Windows the system's libraries do more.** HTTP is libcurl's or
  WinHTTP's, which has no SOCKS proxies, and locale data is that of the system's
  ICU, not of ICU4X, so `number-format` has every unit and a text may differ with
  ICU's version.
- **SQLite is the system's.** Android's isn't open to apps, so it has no cache
  database there.
- **Regular expressions have one engine.** `third_party/regex` has only the Pike
  VM of the crate's engines. It finds the same matches, more slowly, and may
  judge a pattern near the size limit differently.
- **The desktop example has another toolkit.** It draws its controls with
  `vendor:microui` in an AppKit, X11 or Win32 window, not with egui in winit. A
  comment in `examples/desktop/ui.odin` lists what its widgets leave out.
- **Objective-C classes have names of their own**, so that one process can load
  this library and Rust's.
- **`plugins/vector_sprites` draws less of SVG.** It has a renderer of its own in place of
  resvg: shapes, paths, strokes, gradients, groups, `use`, clip paths, masks and simple style
  sheets, but no text, images, patterns, markers, filters or blend modes. It leaves out an
  element that it doesn't know, and the pixels at edges differ a little from resvg's.
- **Some of `third_party` is partial.** A package leaves out what mln-rs doesn't
  reach, and is not a replacement for the crate.
