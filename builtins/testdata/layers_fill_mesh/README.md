# The data of layers_fill_mesh_test.odin

## `polygons.mlt`

What mlt-core 0.26.0, the version mln-rs's `Cargo.lock` pins, writes for the layer that the test
`layers::fill::mesh::tests::mlt_polygons_fill_with_the_triangles_the_tile_carries` of
`crates/core/builtins/src/layers/fill/mesh_test.rs` encodes with its triangles (`tessellated_mlt`).
The Odin test encodes the same layer with mlt_core's port of it;
`port__layers__fill__mesh__the_tests_tile_encodes_as_rust` checks that it reads the bytes Rust's test
reads.

`polygons.mlt` is the row `script mesh`, `native-4g+always+nofastpfor` of
`third_party/mlt_core/testdata/encode.tsv`, as bytes. `encoder05_README.md` there says what that file
holds.

## `generated.txt`

240 generated geometries (boxes, stairs, combs and star-shaped rings with holes, on and off the
tile's clip lines, some with triangles of their own, valid or not) and what `FillBuffers::add_polygons`
of `crates/core/builtins/src/layers/fill/mesh.rs`, with `corners.rs`, makes of each, meshed twice into
the same buffers. A line holds, separated by spaces:

- the case, whether its corners round, whether it is outlined, the granularity, and the tile's z, x and y;
- the number of triangle indices the geometry carries, and those;
- the number of rings, and for each its number of points and their coordinates;
- how many vertices, arcs, triangle indexes and line indexes the mesh has;
- FNV-1a over the vertices, their outline ends, the arcs, theirs, the triangle and the line indexes
  with their segments, each value as eight bytes, least first.

The oracle, the Rust program that wrote these files, compiles mln-rs's own sources, optimized as mln-rs
ships.
