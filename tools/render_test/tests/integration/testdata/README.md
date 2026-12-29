# Goldens of the render-test runner's integration tests

`layers.tsv`: what the layers of every style of the render and query suites (`tools/render-test/manifests/linux-wgpu.json`)
encode and serialize to in Rust. A line for each style, by path, with these tab-separated columns:

1. the path of the style in `tools/render-test`;
2. the number of its layers that parse;
3. the FNV-1a of what each layer's style data encodes to (`Crossing`), in order;
4. the FNV-1a of the `Debug` text of what each layer serializes to, in order.

Both hashes start from `cbf29ce484222325` and take the length of each item, a little-endian `u64`, before its bytes.

A Rust program wrote the file.
