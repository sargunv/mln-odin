#+test
#+private file
package mln_plugins_gltf

import "core:math"
import "core:mem"
import "core:slice"
import "core:testing"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import "mln:support/testkit"

@(test)
wire__tests__tile_metadata_round_trips :: proc(t: ^testing.T) {
	testkit.begin(t)
	groups := []Resource_Group {
		{resource_idx = 0, first_instance = 0, instance_count = 2},
		{resource_idx = 3, first_instance = 2, instance_count = 1},
	}
	anchors := [][2]i16{{100, 200}, {-50, 4096}, {8191, 0}}
	encoded := encode_tile_metadata(groups, anchors)
	defer delete(encoded, context.allocator)
	dec_groups, dec_anchors := decode_tile_metadata(encoded)
	defer delete(dec_groups)
	defer delete(dec_anchors)
	testing.expectf(t, slice.equal(dec_groups[:], groups), "%v != %v", dec_groups, groups)
	testing.expectf(t, slice.equal(dec_anchors[:], anchors), "%v != %v", dec_anchors, anchors)
}

// Whether `decode_tile_metadata` reads nothing from `bytes_`.
decodes_no_metadata :: proc(bytes_: []u8) -> bool {
	groups, anchors := decode_tile_metadata(bytes_)
	defer delete(groups)
	defer delete(anchors)
	return len(groups) == 0 && len(anchors) == 0
}

// How many groups `decode_tile_groups` yields from `bytes_`.
tile_group_count :: proc(bytes_: []u8) -> (count: int) {
	it := decode_tile_groups(bytes_)
	for _ in decode_tile_groups_next(&it) {
		count += 1
	}
	return count
}

@(test)
wire__tests__truncated_metadata_returns_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, decodes_no_metadata({}))
	testing.expect(t, decodes_no_metadata({1, 0, 0, 0, 1, 2}))
	testing.expect_value(t, tile_group_count({}), 0)
	testing.expect_value(t, tile_group_count({1, 0, 0, 0, 1, 2}), 0)
}

@(test)
wire__tests__model_bounds_compute_and_round_trip :: proc(t: ^testing.T) {
	testkit.begin(t)
	verts := []Model_Vertex {
		model_vertex_make({3.0, -4.0, 0.0}, {0.0, 1.0, 0.0}, {0.0, 0.0}, 255),
		model_vertex_make({0.0, 120.0, 5.0}, {0.0, 1.0, 0.0}, {0.0, 0.0}, 255),
	}
	bounds := model_bounds_from_vertices(verts)
	testing.expect_value(t, bounds.min_y, -4.0)
	testing.expect_value(t, bounds.max_y, 120.0)
	testing.expect(t, abs(bounds.max_radius - support.hypot(f32(120.0), 5.0)) < 1e-4)
	decoded, ok := decode_bounds(mem.ptr_to_bytes(&bounds))
	testing.expect(t, ok)
	testing.expect_value(t, decoded, bounds)
	_, short := decode_bounds({0, 0, 0, 0})
	testing.expect(t, !short)
	testing.expect_value(t, model_bounds_from_vertices(nil), Model_Bounds{})
}

@(test)
wire__tests__primitive_struct_layout_and_sampler_flags :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, size_of(Model_Vertex), 36)
	testing.expect_value(t, size_of(Decoded_Primitive), 64)
	prim := Decoded_Primitive {
		base_color_factor   = {1.0, 0.5, 0.25, 1.0},
		emissive_factor     = 0.0,
		alpha_cutoff        = 0.5,
		first_vertex        = 0,
		vertex_count        = 3,
		first_index         = 0,
		index_count         = 3,
		image_index         = 0,
		sampler_flags       = {.Nearest, .Clamp_U},
		alpha_mode          = ALPHA_MODE_MASK,
		double_sided        = 1,
		unlit               = 0,
		pad                 = 0,
		material_name_index = NO_MATERIAL_NAME,
	}
	sampler := decoded_primitive_sampler_state(&prim)
	testing.expect_value(t, sampler.filter, mln_plugin.Texture_Filter.Nearest)
	testing.expect_value(t, sampler.wrap_u, mln_plugin.Texture_Wrap.Clamp)
	testing.expect_value(t, sampler.wrap_v, mln_plugin.Texture_Wrap.Repeat)
	bytes_ := mem.ptr_to_bytes(&prim)
	decoded := decode_primitives(bytes_)
	defer delete(decoded)
	testing.expectf(t, slice.equal(decoded[:], []Decoded_Primitive{prim}), "%v != [%v]", decoded, prim)
}

// Asserts that `decode_material_names(bytes_)` is `expected`.
expect_material_names :: proc(t: ^testing.T, bytes_: []u8, expected: []string, loc := #caller_location) {
	names := decode_material_names(bytes_)
	defer {
		for name in names {
			delete(name)
		}
		delete(names)
	}
	testing.expectf(t, slice.equal(names[:], expected), "%v != %v", names, expected, loc = loc)
}

@(test)
wire__tests__material_names_round_trip_and_reject_malformed :: proc(t: ^testing.T) {
	testkit.begin(t)
	names := []string{"body", "glass", "trim-accent"}
	encoded := encode_material_names(names)
	defer delete(encoded, context.allocator)
	expect_material_names(t, encoded, names)
	none := encode_material_names({})
	defer delete(none, context.allocator)
	expect_material_names(t, none, {})
	expect_material_names(t, {}, {})
	expect_material_names(t, {1, 0, 0, 0, 10, 0, 0, 0, 'a'}, {})
	expect_material_names(t, {1, 0, 0, 0, 2, 0, 0, 0, 0xFF, 0xFE}, {})
}

// The lengths that hold no whole number of records, and records at an
// unaligned address.
@(test)
port__wire__record_lengths :: proc(t: ^testing.T) {
	testkit.begin(t)
	records := [3]Decoded_Primitive{{first_vertex = 1}, {index_count = 2}, {material_name_index = 3}}
	bytes_: [size_of(records) + 1]u8
	copy(bytes_[1:], slice.to_bytes(records[:]))
	for length in 0 ..= size_of(records) {
		decoded := decode_primitives(bytes_[1:][:length])
		defer delete(decoded)
		whole := length / 64 if length % 64 == 0 else 0
		testing.expectf(t, slice.equal(decoded[:], records[:whole]), "%d bytes: %v", length, decoded)
	}
	bounds := Model_Bounds{-1.0, 2.0, 3.0}
	copy(bytes_[1:], mem.ptr_to_bytes(&bounds))
	for length in 0 ..= 24 {
		decoded, ok := decode_bounds(bytes_[1:][:length])
		testing.expectf(t, ok == (length == 12), "%d bytes", length)
		testing.expect_value(t, decoded, bounds if ok else Model_Bounds{})
	}
}

@(test)
port__wire__bounds_skip_vertices_that_are_not_finite :: proc(t: ^testing.T) {
	testkit.begin(t)
	inf, nan := math.INF_F32, math.nan_f32()
	vertex :: proc(pos: [3]f32) -> Model_Vertex {
		// The texture coordinate doesn't count.
		return model_vertex_make(pos, {0.0, 1.0, 0.0}, {math.INF_F32, 0.0}, 255)
	}
	broken := [6]Model_Vertex {
		vertex({inf, 9.0, 0.0}),
		vertex({0.0, -inf, 0.0}),
		vertex({0.0, 9.0, nan}),
		vertex({nan, -9.0, 0.0}),
		vertex({0.0, nan, 0.0}),
		vertex({0.0, -9.0, inf}),
	}
	testing.expect_value(t, model_bounds_from_vertices(broken[:]), Model_Bounds{})
	mixed := make([dynamic]Model_Vertex)
	defer delete(mixed)
	append(&mixed, ..broken[:])
	append(&mixed, vertex({-2.0, 3.0, 6.0}), vertex({1.0, 2.0, 2.0}))
	append(&mixed, ..broken[:])
	testing.expect_value(t, model_bounds_from_vertices(mixed[:]), Model_Bounds{2.0, 3.0, 7.0})
	// A radius past the largest float.
	far := []Model_Vertex{vertex({1e30, 1.0, 0.0})}
	testing.expect_value(t, model_bounds_from_vertices(far), Model_Bounds{1.0, 1.0, inf})
}
