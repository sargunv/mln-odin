package mln_builtins

import "core:slice"
import mln_engine "mln:engine"
import mln_style "mln:style"

// The fill extrusion layer type, which `fill_extrusion_register` adds to a
// registry: its programs, the blocks they read, and their text in each language.

// Adds the `fill-extrusion` layer type. Fails when an earlier registration took
// its name. The error lives in temp memory.
fill_extrusion_register :: proc(builder: ^mln_engine.Registry_Builder) -> (err: mln_style.Register_Error) {
	return mln_engine.registry_builder_add_layer_type(builder, &render_fill_extrusion_layer_type)
}

// Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
fill_extrusion_vertices :: proc(allocator := context.allocator) -> []Fill_Extrusion_Static_Vertex {
	return slice.clone([]Fill_Extrusion_Static_Vertex{{1, 0}, {1, 1}, {0, 0}, {0, 1}}, allocator)
}

// Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
fill_extrusion_strip_indices :: proc(allocator := context.allocator) -> []u16 {
	// ┌──────┐
	// │ 0  1 │ Counter-Clockwise winding order.
	// │      │ Triangle 1: 0 => 2 => 1
	// │ 2  3 │ Triangle 2: 1 => 2 => 3
	// └──────┘
	return slice.clone([]u16{0, 2, 1, 3}, allocator)
}

// A segment that draws `instance_count` fill-extrusion walls as a
// triangle strip.
@(private, require_results)
fill_extrusion_segment :: proc(instance_count: int) -> Segment_Base {
	segment := segment_base_with_lengths(0, 0, 4, 4)
	segment.instance_count = instance_count
	return segment
}
