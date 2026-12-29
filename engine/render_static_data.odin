package mln_engine

import "core:slice"
import mln_style "mln:style"

// The most quads the indexes of `render_static_data_quads_indices` draw: as
// many as 16-bit indices reach.
@(private = "file")
SEGMENT_QUADS :: int(max(u16)) / 4

// The tile's four corners, as position-only vertices (`a_pos`). Returns
// memory from `allocator`.
@(private, require_results)
render_static_data_tile_vertices :: proc(allocator := context.allocator) -> [][2]i16 {
	extent := i16(mln_style.EXTENT)
	return slice.clone([][2]i16{{0, 0}, {extent, 0}, {0, extent}, {extent, extent}}, allocator)
}

// The two triangles of a quad of four vertices: top left, top right, bottom
// left, bottom right. Returns memory from `allocator`.
@(private, require_results)
render_static_data_quad_triangle_indices :: proc(allocator := context.allocator) -> [dynamic]u16 {
	return slice.clone_to_dynamic([]u16{0, 1, 2, 1, 2, 3}, allocator)
}

// Returns memory from `allocator`.
@(private = "file", require_results)
render_static_data_quad_indices :: proc(allocator := context.allocator) -> []u16 {
	// ┌──────┐
	// │ 0  1 │ Counter-Clockwise winding order.
	// │      │ Triangle 1: 0 => 2 => 1
	// │ 2  3 │ Triangle 2: 1 => 2 => 3
	// └──────┘
	return slice.clone([]u16{0, 2, 1, 1, 2, 3}, allocator)
}

// The triangles of as many quads as 16-bit indices reach, each quad four
// vertices after the last's, as `render_static_data_quad_indices` draws the
// quad. Returns memory from `allocator`.
@(private, require_results)
render_static_data_quads_indices :: proc(allocator := context.allocator) -> [dynamic]u16 {
	quad := render_static_data_quad_indices(allocator)
	defer delete(quad, allocator)
	indices := make([dynamic]u16, 0, SEGMENT_QUADS * len(quad), allocator)
	for wall in 0 ..< u16(SEGMENT_QUADS) {
		for index in quad {
			append(&indices, 4 * wall + index)
		}
	}
	return indices
}
