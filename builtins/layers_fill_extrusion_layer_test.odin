#+test
#+private file
package mln_builtins

import "core:slice"
import "core:testing"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import "mln:support/testkit"

// The pulled walls' shader finds a vertex's paint values where the paint
// attributes read them.
@(test)
layers__fill_extrusion__layer__tests__the_paint_layout_of_pulled_walls_is_the_paint_attributes :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_resources(
		t,
		proc(t: ^testing.T, res: ^mln_engine.Resources) {
			uniform := paint_layout(nil)
			testing.expectf(t, uniform == 0, "every property a uniform: got %v", uniform)

			// A vertex's base, its color's four floats, its height, then its
			// opacity.
			paint := mln_engine.resources_vertices(res, [][7]f32{{}})
			defer mln_engine.vertex_buffer_destroy(&paint)
			attributes := make([dynamic]mln_engine.Vertex_Attribute)
			append(
				&attributes,
				mln_engine.Vertex_Attribute{name = "base", format = .Float, offset = 0},
				mln_engine.Vertex_Attribute{name = "color", format = .Float4, offset = 4},
				mln_engine.Vertex_Attribute{name = "height", format = .Float, offset = 20},
				mln_engine.Vertex_Attribute{name = "opacity", format = .Float, offset = 24},
			)
			binding := mln_engine.vertex_binding_make(&paint, 28, attributes)
			defer mln_engine.vertex_binding_destroy(&binding)
			// Seven words a vertex, six bits each: the base at 0, the height at
			// 5, the color at 1, the opacity at 6.
			layout := u32(7 | 5 << 12 | 1 << 18 | 6 << 24)
			testing.expect_value(t, paint_layout(&binding), layout)
		},
	)
}

// The layer's constant ids and slots are those that its programs have.
@(test)
port__layers__fill_extrusion__layer__const_asserts :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_vertices :: proc(t: ^testing.T, name: string, expected: mln_gfx.Vertices_Binding, loc := #caller_location) {
		id, ok := mln_gfx.program_vertices_binding(&programs_fill_extrusion_pulled, name)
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
	expect_vertices(t, "wallVertices", WALL_VERTICES_ID)
	expect_vertices(t, "wallPaint", WALL_PAINT_ID)
	expect_vertices(t, "wallHeights", WALL_HEIGHTS_ID)

	expect_slot(t, &programs_fill_extrusion_pattern, "image", FILL_EXTRUSION_LAYER_IMAGE_SLOT)
	expect_slot(t, &programs_fill_extrusion, "elevation_colors", ELEVATION_COLORS_SLOT)
	expect_slot(t, &programs_fill_extrusion, "shadow_map", SHADOW_MAP_SLOT)
	expect_slot(t, &programs_fill_extrusion_ground_occlusion, "ground_occlusion", GROUND_OCCLUSION_SLOT)

	// shadow_map texture slot must match across fill-extrusion programs
	expect_slot(t, &programs_fill_extrusion_pattern, "shadow_map", SHADOW_MAP_SLOT)

	// The draws of the walls bind the slots looked up in the roofs' programs,
	// so the walls' programs number their textures alike.
	for program in ([]^mln_gfx.Program{&programs_fill_extrusion_instanced, &programs_fill_extrusion_wall, &programs_fill_extrusion_pulled}) {
		expect_slot(t, program, "elevation_colors", ELEVATION_COLORS_SLOT)
		expect_slot(t, program, "shadow_map", SHADOW_MAP_SLOT)
	}
	for program in ([]^mln_gfx.Program{&programs_fill_extrusion_pattern_instanced, &programs_fill_extrusion_pattern_wall}) {
		expect_slot(t, program, "image", FILL_EXTRUSION_LAYER_IMAGE_SLOT)
		expect_slot(t, program, "shadow_map", SHADOW_MAP_SLOT)
	}
}

// The walls' shader finds each paint value past the start of a vertex, a base
// too, and reads nothing of paint values that hold none of the walls'.
@(test)
port__layers__fill_extrusion__layer__the_paint_layout_of_pulled_walls_places_each_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_resources(
		t,
		proc(t: ^testing.T, res: ^mln_engine.Resources) {
			paint := mln_engine.resources_vertices(res, [][5]f32{{}})
			defer mln_engine.vertex_buffer_destroy(&paint)

			attributes := make([dynamic]mln_engine.Vertex_Attribute)
			append(
				&attributes,
				mln_engine.Vertex_Attribute{name = "roof_color", format = .Float2, offset = 0},
				mln_engine.Vertex_Attribute{name = "height", format = .Float, offset = 8},
				mln_engine.Vertex_Attribute{name = "base", format = .Float, offset = 12},
			)
			binding := mln_engine.vertex_binding_make(&paint, 20, attributes)
			defer mln_engine.vertex_binding_destroy(&binding)
			// Five words a vertex: the base at 3, the height at 2.
			layout := u32(5 | 3 << 6 | 2 << 12)
			testing.expect_value(t, paint_layout(&binding), layout)

			unread := make([dynamic]mln_engine.Vertex_Attribute)
			append(&unread, mln_engine.Vertex_Attribute{name = "roof_color", format = .Float2, offset = 4})
			unread_binding := mln_engine.vertex_binding_make(&paint, 20, unread)
			defer mln_engine.vertex_binding_destroy(&unread_binding)
			testing.expect_value(t, paint_layout(&unread_binding), 0)
		},
	)
}

// Each device but one that rasterizes on the CPU draws its walls as instances.
@(test)
port__layers__fill_extrusion__layer__a_cpu_rasterizer_draws_no_instanced_walls :: proc(t: ^testing.T) {
	testkit.begin(t)
	gpu := mln_gfx.Caps {
		max_line_width = 1,
	}
	testing.expect(t, layer_instanced_walls(&gpu))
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
