#+test
#+private file
package mln_builtins

import "core:slice"
import "core:testing"
import mln_gfx "mln:gfx"
import "mln:support/testkit"

// The layer's constant ids and slots are those that its programs have.
@(test)
port__layers__fill_extrusion__layer__const_asserts :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_vertices :: proc(
		t: ^testing.T,
		program: ^mln_gfx.Program,
		name: string,
		expected: mln_gfx.Vertices_Binding,
		loc := #caller_location,
	) {
		id, ok := mln_gfx.program_vertices_binding(program, name)
		testing.expect(t, ok, name, loc = loc)
		testing.expect_value(t, id, expected, loc)
	}
	expect_slot :: proc(
		t: ^testing.T,
		program: ^mln_gfx.Program,
		name: string,
		expected: mln_gfx.Texture_Slot,
		loc := #caller_location,
	) {
		slot, ok := mln_gfx.program_texture_slot(program, name)
		testing.expect(t, ok, name, loc = loc)
		testing.expect_value(t, slot, expected, loc)
	}
	expect_vertices(t, &programs_fill_extrusion_pulled, "wallVertices", WALL_VERTICES_ID)
	expect_vertices(t, &programs_fill_extrusion_pulled, "featureRows", EXTRUSION_PULLED_ROWS)
	expect_vertices(t, &programs_fill_extrusion_pulled, "wallHeights", WALL_HEIGHTS_ID)

	// The draws bind the rows alike to the roofs' and walls' programs, and to the
	// ground occlusion's.
	for program in ([]^mln_gfx.Program{&programs_fill_extrusion_buffer, &programs_fill_extrusion_instanced_buffer, &programs_fill_extrusion_wall_buffer, &programs_fill_extrusion_pattern_buffer, &programs_fill_extrusion_pattern_instanced_buffer, &programs_fill_extrusion_pattern_wall_buffer, &programs_fill_extrusion_ground_occlusion_buffer}) {
		expect_vertices(t, program, "featureRows", EXTRUSION_ROW_BUFFER)
	}
	for program in ([]^mln_gfx.Program{&programs_fill_extrusion, &programs_fill_extrusion_instanced, &programs_fill_extrusion_wall, &programs_fill_extrusion_unified, &programs_fill_extrusion_pattern, &programs_fill_extrusion_pattern_instanced, &programs_fill_extrusion_pattern_wall, &programs_fill_extrusion_ground_occlusion}) {
		expect_slot(t, program, "feature_rows", EXTRUSION_ROW_TEXTURE)
	}

	expect_slot(t, &programs_fill_extrusion_pattern, "image", FILL_EXTRUSION_LAYER_IMAGE_SLOT)
	expect_slot(t, &programs_fill_extrusion, "elevation_colors", ELEVATION_COLORS_SLOT)
	expect_slot(t, &programs_fill_extrusion, "shadow_map", SHADOW_MAP_SLOT)
	expect_slot(t, &programs_fill_extrusion_ground_occlusion, "ground_occlusion", GROUND_OCCLUSION_SLOT)

	// shadow_map texture slot must match across fill-extrusion programs
	expect_slot(t, &programs_fill_extrusion_pattern, "shadow_map", SHADOW_MAP_SLOT)

	// The draws of the walls, and those of roofs and walls in one mesh, bind the
	// slots looked up in the roofs' programs, so their programs number their
	// textures alike.
	for program in ([]^mln_gfx.Program{&programs_fill_extrusion_instanced, &programs_fill_extrusion_wall, &programs_fill_extrusion_pulled, &programs_fill_extrusion_unified}) {
		expect_slot(t, program, "elevation_colors", ELEVATION_COLORS_SLOT)
		expect_slot(t, program, "shadow_map", SHADOW_MAP_SLOT)
	}
	for program in ([]^mln_gfx.Program{&programs_fill_extrusion_pattern_instanced, &programs_fill_extrusion_pattern_wall}) {
		expect_slot(t, program, "image", FILL_EXTRUSION_LAYER_IMAGE_SLOT)
		expect_slot(t, program, "shadow_map", SHADOW_MAP_SLOT)
	}
}

// A device that reads vertices from storage buffers draws its walls as instances, or pulls
// them, unless it rasterizes on the CPU.
@(test)
port__layers__fill_extrusion__layer__a_cpu_rasterizer_draws_no_instanced_walls :: proc(t: ^testing.T) {
	testkit.begin(t)
	gpu := mln_gfx.Caps {
		max_line_width       = 1,
		binds_vertex_buffers = true,
	}
	testing.expect(t, layer_instanced_walls(&gpu))
	gpu.binds_vertex_buffers = false
	testing.expect(t, !layer_instanced_walls(&gpu))
	cpu := mln_gfx.Caps {
		cpu_rasterizer       = true,
		binds_vertex_buffers = true,
	}
	testing.expect(t, !layer_instanced_walls(&cpu))
}

// The quad an instanced wall draws, wound counter-clockwise.
@(test)
port__layers__fill_extrusion__a_wall_is_an_instance_of_a_strip :: proc(t: ^testing.T) {
	testkit.begin(t)
	vertices := fill_extrusion_vertices()
	defer delete(vertices, context.allocator)
	testing.expectf(
		t,
		slice.equal(vertices, []Fill_Extrusion_Static_Vertex{{1, 0}, {1, 1}, {0, 0}, {0, 1}}),
		"got %v",
		vertices,
	)
	indices := fill_extrusion_strip_indices()
	defer delete(indices, context.allocator)
	testing.expectf(t, slice.equal(indices, []u16{0, 2, 1, 3}), "got %v", indices)
	testing.expect_value(
		t,
		fill_extrusion_segment(7),
		Segment_Base{vertex_length = 4, index_length = 4, instance_count = 7},
	)
}
