package mln_builtins

import "core:slice"
import mln_engine "mln:engine"
import mln_style "mln:style"

// The fill layer type, which `fill_register` adds to a registry: its programs,
// the blocks they read, and their text in each language.

// Adds the `fill` layer type. Fails when an earlier registration took its
// name. The error lives in temp memory.
fill_register :: proc(builder: ^mln_engine.Registry_Builder) -> (err: mln_style.Register_Error) {
	return mln_engine.registry_builder_add_layer_type(builder, &render_fill_layer_type)
}

// The corners of the quad that an instanced fill outline draws a
// segment with: x picks the segment's start (0) or end (1), y its side.
// Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
fill_outline_vertices :: proc(allocator := context.allocator) -> [][2]i16 {
	return slice.clone([][2]i16{{0, 0}, {0, 1}, {1, 0}, {1, 1}}, allocator)
}

// Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
quad_strip_indices :: proc(allocator := context.allocator) -> []u16 {
	return slice.clone([]u16{0, 1, 2, 3}, allocator)
}

// A segment that draws `instance_count` fill outline segments, as
// triangle-strip quads of `fill_outline_vertices` and `quad_strip_indices`.
@(private, require_results)
fill_outline_segment :: proc(instance_count: int) -> Segment_Base {
	segment := segment_base_with_lengths(0, 0, 4, 4)
	segment.instance_count = instance_count
	return segment
}
