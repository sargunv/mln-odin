// Port of crates/core/builtins/src/layers/segments.rs's SegmentBase and of
// symbol/bucket.rs's Triangles: derive_gen's fixture of `derive(Wire)` with `with`.
package mln_builtins

// Only the `with` tag names it.
@(require) import mln_wire "../wire"

// A range of a mesh's vertices and indexes that one draw call draws, within the 16-bit
// indexes of one segment, and its instances.
// derive(Wire)
Segment_Base :: struct {
	vertex_offset:  int,
	index_offset:   int,
	vertex_length:  int,
	index_length:   int,
	base_instance:  int,
	instance_count: int,
	sort_key:       f32,
}

// Triangles over a buffer's vertices, and the segments that draw them. Package-private, as
// Rust's `pub(crate)`: so are its procs.
// derive(Wire)
@(private)
Triangles :: struct {
	// Three indices per triangle.
	indexes:  [dynamic]u16 `wire:"with=mln_wire.pod"`, // Owned.
	segments: [dynamic]Segment_Base, // Owned.
}

@(private)
triangles_destroy :: proc(t: ^Triangles) {
	delete(t.indexes)
	delete(t.segments)
}
