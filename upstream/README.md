# Files of mln-rs

Files copied unchanged from
[maplibre/mln-rs](https://github.com/maplibre/mln-rs), the Rust renderer, at
commit `79a30771c740e5fb99fbc477f9f482293e55d75d`, each at the path that it has
there. They are under mln-rs's BSD 2-Clause license, [LICENSE.md](LICENSE.md),
but for those that a `LICENSE-*` file or a README beside them says come from
elsewhere, under terms of their own.

Only what a build, a test, a suite, a generator, the linter or a benchmark of
this repository reads is here:

- `ffi/c/include` is the C API. Its headers are the contract that this
  repository's C library implements, and `tools/c_abi_gen` generates the
  library's types and exports from them. `ffi/c/README.md` has the rules that
  they follow.
- `tools/style-codegen/v8.json` is the style spec, which `tools/style_codegen`
  generates the layers' properties from.
- `tools/render-test`, `tools/expression-test` and `tools/c-abi-test` have the
  data of the suites of those names: manifests, tests, expected images and
  results, and the C ABI suite's sources.
- `testdata`, `crates/core/*/testdata`, `crates/core/engine/tests/fixtures` and
  `crates/plugins/*/render-tests` are what the unit, integration and plugin
  tests read.
- `examples` has the styles and images of the example apps,
  `tools/bench/fixtures.json` names the benchmarks' map data, and
  `crates/plugins/space/src` has shaders.
- Each `.rs` file either loads a file that this repository loads too, which the
  linter compares, or, as the `Cargo.toml` files do, holds a table or a text
  that a test compares.
- The few `.json` files of editors, tools and the web example, such as
  `.vscode/settings.json`, are here because the tests of the JSON readers read
  every JSON file that mln-rs has.

`files.txt` isn't a file of mln-rs: it lists the paths of all of its files at
that commit, which the linter checks `rust_files.tsv` against.

Git ignores two directories, `testdata/style-spec` in `tools/render-test` and in
`tools/expression-test`: the style spec's tests, which mln-rs doesn't have in
its repository either. `mise run deps:style-spec` downloads them.

Don't edit these files. To take those of a later commit, run

```sh
sh tools/sync_upstream.sh <checkout of mln-rs> <commit>
```

which copies the same files again and names those that are gone. To add one that
something new reads, give its path in mln-rs after the commit.
