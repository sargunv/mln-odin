# mln-odin

An experimental port of [MapLibre](https://maplibre.org) to the
[Odin](https://odin-lang.org) language, made for fun. It is
[mln-rs](https://github.com/maplibre/mln-rs), MapLibre's map renderer in Rust,
translated to Odin with the same architecture and the same C API. It isn't
maintained, though the owner may update it from time to time, and it isn't an
official MapLibre project.

**[Try it in your browser](https://sargunv.github.io/mln-odin/)**: a map with a
choice of styles, drawn by this code as a WebAssembly module of about 3 MB
compressed, with WebGPU or WebGL2.

AI coding agents (Claude) wrote the port under the owner's direction, and it is
checked against mln-rs's own test suites.

## Status

- **Caught up to mln-rs
  [`79a30771c`](https://github.com/maplibre/mln-rs/commit/79a30771c740e5fb99fbc477f9f482293e55d75d).**
- **Tests.** On macOS with Metal, every test that both run ends as it does in
  Rust: 4,125 unit and integration tests, 2,506 render and query tests, 659
  expression tests and 505 C ABI tests.
- **Performance.** By mln-rs's benchmarks on a Mac, the port runs 1.2 times the
  instructions of the Rust code and makes 0.6 times its allocations, as geometric
  means of 128 scenarios.
- **Dependencies.** Odin's own packages and the system's libraries; the Rust
  crates that mln-rs uses are ported in `third_party`.

| System          | Backends, the default first | The render suite has run on           |
| --------------- | --------------------------- | ------------------------------------- |
| macOS, arm64    | Metal, Vulkan               | Apple's GPU                           |
| Linux, x86-64   | Vulkan, OpenGL ES           | Mesa's software drivers, Intel, AMD   |
| Windows, x86-64 | Vulkan, Direct3D 12         | WARP, AMD                             |
| iOS             | Metal                       | the simulator, never an iPhone        |
| Android         | Vulkan, OpenGL ES           | the emulator, never a phone           |
| Browsers        | WebGPU, WebGL2              | Chrome on macOS, 19 views of the page |

[REFERENCE.md](REFERENCE.md) has the counts for each row and what is missing
from mln-rs, and the [issues](https://github.com/sargunv/mln-odin/issues) the
known faults.

## Build and run

With [mise](https://mise.jdx.dev) and Xcode's command line tools, on a Mac with
Apple silicon, this builds the desktop example and opens a map from OpenFreeMap
in a window. The first `mise run` also downloads 165 MB of test data, and the
optimized build takes some minutes.

```sh
mise install
mise run build exe examples/desktop --release
target/release/desktop
```

`mise run build dylib` builds the C library, `mise run test style` tests one
package, `mise run gate` runs every check, and `mise tasks` lists all tasks.
[REFERENCE.md](REFERENCE.md) has the other systems, the packages and every
command, and [CONTRIBUTING.md](CONTRIBUTING.md) the conventions of the code.

## License

BSD 2-Clause, as mln-rs: [LICENSE.md](LICENSE.md). The code and data from other
projects are listed with their terms in [THIRD_PARTY.md](THIRD_PARTY.md).
