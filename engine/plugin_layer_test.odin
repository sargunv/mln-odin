#+test
#+private file
package mln_engine

import "core:math"
import "core:math/linalg"
import "core:reflect"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import mln_gfx "mln:gfx"
import mln_plugin "mln:plugin_sdk"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"

@(test)
plugin__layer__layer_test__tile_ids_that_are_not_tiles_are_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		name:          string,
		tile:          mln_plugin.Tile_Id,
		overscaled_ok: bool,
		unwrapped_ok:  bool,
	}
	cases := [?]Case {
		{
			"overscaled_z below canonical_z",
			{overscaled_z = 1, wrap = 0, canonical_z = 2, canonical_x = 0, canonical_y = 0},
			false,
			true,
		},
		{
			"canonical_x outside the zoom",
			{overscaled_z = 1, wrap = 0, canonical_z = 1, canonical_x = 2, canonical_y = 0},
			false,
			false,
		},
		{
			"canonical_y outside the zoom",
			{overscaled_z = 1, wrap = 0, canonical_z = 1, canonical_x = 0, canonical_y = 2},
			false,
			false,
		},
		{
			"canonical_z above 32",
			{overscaled_z = 33, wrap = 0, canonical_z = 33, canonical_x = 0, canonical_y = 0},
			false,
			false,
		},
	}
	for c_ in cases {
		_, overscaled_err := overscaled_tile_id(c_.tile)
		testing.expectf(t, (overscaled_err == nil) == c_.overscaled_ok, "overscaled: %s", c_.name)
		_, unwrapped_err := unwrapped_tile_id(c_.tile)
		testing.expectf(t, (unwrapped_err == nil) == c_.unwrapped_ok, "unwrapped: %s", c_.name)
	}
}

@(test)
plugin__layer__layer_test__tile_ids_that_are_tiles_are_accepted :: proc(t: ^testing.T) {
	testkit.begin(t)
	overscaled := mln_plugin.Tile_Id {
		overscaled_z = 3,
		wrap         = 0,
		canonical_z  = 2,
		canonical_x  = 3,
		canonical_y  = 0,
	}
	overscaled_id, overscaled_err := overscaled_tile_id(overscaled)
	testing.expect(t, overscaled_err == nil)
	testing.expect_value(t, overscaled_id, overscaled_tile_id_with_zxy(3, 0, 2, 3, 0))
	unwrapped := mln_plugin.Tile_Id {
		overscaled_z = 2,
		wrap         = -1,
		canonical_z  = 2,
		canonical_x  = 3,
		canonical_y  = 0,
	}
	unwrapped_id, unwrapped_err := unwrapped_tile_id(unwrapped)
	testing.expect(t, unwrapped_err == nil)
	testing.expect_value(t, unwrapped_id, Unwrapped_Tile_ID{-1, mln_style.canonical_tile_id_make(2, 3, 0)})
}

// Whether `validate_layer_desc` rejects the layer "test" of `input` with the
// one property `property`.
is_rejected :: proc(input: mln_plugin.Layer_Input, property: mln_plugin.Property_Desc) -> bool {
	properties := [1]mln_plugin.Property_Desc{property}
	desc := mln_plugin.Layer_Desc {
		name  = "test",
		input = input,
	}
	desc.properties = properties[:]
	validated, err := validate_layer_desc(&desc)
	defer validated_layer_desc_destroy(&validated)
	return err != nil
}

@(test)
plugin__layer__layer_test__validate_layer_desc_rejects_invalid_resource_properties :: proc(t: ^testing.T) {
	testkit.begin(t)
	resource_default :: proc(usage: mln_plugin.Resource_Use) -> mln_plugin.Property_Default {
		return mln_plugin.Property_Default_Resource{default_url = "https://example.invalid/a", usage = usage, kind = 0}
	}

	paint_layout_use := mln_plugin.property_desc_paint("res", resource_default({.Layout}))
	paint_layout_use.transitions = false
	testing.expect(t, is_rejected(.Geometry_Tiles, paint_layout_use))

	paint_data_driven := mln_plugin.property_desc_paint("res", resource_default({.Draw}))
	paint_data_driven.data_driven = true
	paint_data_driven.transitions = false
	testing.expect(t, is_rejected(.Geometry_Tiles, paint_data_driven))

	layout_non_geometry := mln_plugin.property_desc_layout("res", resource_default({.Layout}))
	layout_non_geometry.transitions = false
	testing.expect(t, is_rejected(.Frame, layout_non_geometry))

	paint_lays_out := mln_plugin.property_desc_paint("res", resource_default({.Draw}))
	paint_lays_out.paint_lays_out = true
	paint_lays_out.transitions = false
	testing.expect(t, is_rejected(.Geometry_Tiles, paint_lays_out))

	paint_transitions := mln_plugin.property_desc_paint("res", resource_default({.Draw}))
	paint_transitions.transitions = true
	testing.expect(t, is_rejected(.Geometry_Tiles, paint_transitions))
}

@(test)
plugin__layer__layer_test__validate_layer_desc_rejects_invalid_map_properties :: proc(t: ^testing.T) {
	testkit.begin(t)
	float_default := mln_plugin.Property_Default(mln_plugin.Property_Default_Float(1.0))
	map_default := mln_plugin.Property_Default(&float_default)
	nested_default := mln_plugin.Property_Default(&map_default)
	res_default := mln_plugin.Property_Default(
		mln_plugin.Property_Default_Resource{default_url = "", usage = {.Draw}, kind = 0},
	)
	res_map_default := mln_plugin.Property_Default(&res_default)

	layout_map := mln_plugin.property_desc_layout("m", map_default)
	testing.expect(t, is_rejected(.Geometry_Tiles, layout_map))

	paint_lays_out_map := mln_plugin.property_desc_paint("m", map_default)
	paint_lays_out_map.paint_lays_out = true
	testing.expect(t, is_rejected(.Geometry_Tiles, paint_lays_out_map))

	nested_map := mln_plugin.property_desc_paint("m", nested_default)
	testing.expect(t, is_rejected(.Geometry_Tiles, nested_map))

	res_map := mln_plugin.property_desc_paint("m", res_map_default)
	testing.expect(t, is_rejected(.Geometry_Tiles, res_map))
}

@(test)
plugin__layer__layer_test__validate_layer_desc_rejects_paint_flags_on_layout_properties :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The error of a layer with the one property `property`, "" for none. In temp
	// memory.
	error :: proc(property: mln_plugin.Property_Desc) -> string {
		properties := [1]mln_plugin.Property_Desc{property}
		desc := mln_plugin.Layer_Desc {
			name       = "test",
			input      = .Geometry_Tiles,
			properties = properties[:],
		}
		validated, err := validate_layer_desc(&desc)
		defer validated_layer_desc_destroy(&validated)
		return error_message(err)
	}
	size := mln_plugin.property_desc_layout("size", mln_plugin.Property_Default_Float(1.0))
	transitions := size
	transitions.transitions = true
	lays_out := size
	lays_out.paint_lays_out = true

	testing.expect_value(t, error(size), "")
	testing.expect_value(t, error(transitions), "property 'size': layout properties do not support transitions")
	testing.expect_value(t, error(lays_out), "property 'size': layout properties cannot set paint_lays_out")
}

// "" for nil. Borrowed from `err`.
error_message :: proc(err: mln_plugin.Error) -> string {
	return err.message if err != nil else ""
}

@(test)
port__plugin__layer__query__only_a_geojson_feature_becomes_a_hit :: proc(t: ^testing.T) {
	testkit.begin(t)
	hits := make([dynamic]Tile_Feature)
	defer {
		support.destroy_list(&hits, tile_feature_destroy)
	}
	backend := engine_frame_query_cx_rw_make(&hits)
	rw := &backend.frame_query_cx_backend

	err := rw->push_feature_json(
		`{"type": "Feature", "id": "a", "properties": {"name": "b"}, "geometry": {"type": "Point", "coordinates": [1.5, 2]}}`,
	)
	testing.expect(t, err == nil)
	err = rw->push_point_feature({latitude = 3.0, longitude = 4.0})
	testing.expect(t, err == nil)
	if testing.expect_value(t, len(hits), 2) {
		id, is_string := hits[0].id.(string)
		testing.expect(t, is_string && id == "a")
		testing.expect_value(t, mln_style.sorted_map_len(&hits[0].properties), 1)
		testing.expect(t, hits[0].geometry != nil && hits[1].geometry != nil)
	}

	err = push_geojson_feature(&hits, `{"type": "Point", "coordinates": [1, 2]}`)
	testing.expect_value(t, error_message(err), "geojson_feature must be a GeoJSON Feature object")
	err = push_geojson_feature(&hits, `{"type": "Feature"`)
	testing.expect(t, strings.has_prefix(error_message(err), "invalid GeoJSON: "))
	err = rw->push_point_feature({latitude = 0.0, longitude = math.inf_f64(1)})
	testing.expect(t, err != nil)
	testing.expect_value(t, len(hits), 2)
}

@(test)
port__plugin__layer__resources__a_weak_resource_is_alive_while_the_layer_holds_its_file :: proc(t: ^testing.T) {
	testkit.begin(t)
	resource := support.arc_create(layer_resource_make({}, 0, strings.clone("https://a")), layer_resource_destroy)
	testing.expect(t, loaded_resource_of(nil) == nil)
	testing.expect(t, loaded_resource_of(resource) == nil)

	buffers := make([dynamic]Decoded_Buffer)
	append(&buffers, Decoded_Buffer{bytes = slice.clone_to_dynamic([]u8{1, 2})}, Decoded_Buffer{})
	images := make([dynamic]Decoded_Image)
	append(
		&images,
		Decoded_Image{width = 1, height = 1, premultiplied = true, pixels = slice.clone_to_dynamic([]u8{1, 2, 3, 4})},
	)
	resource.state = Resource_State_Loaded {
		id     = 7,
		value  = support.arc_create(Decoded_Resource{buffers = buffers, images = images}, decoded_resource_destroy),
		layout = support.arc_create(Layout_Resource{id = 7}, layout_resource_destroy),
	}

	loaded := loaded_resource_of(resource)
	testing.expect(t, loaded != nil)
	testing.expect_value(t, mln_plugin.loaded_resource_id(loaded), mln_plugin.Resource_Id(7))
	testing.expect_value(t, mln_plugin.loaded_resource_buffer_count(loaded), 2)
	testing.expect(t, slice.equal(mln_plugin.loaded_resource_buffer(loaded, 0), []u8{1, 2}))
	empty := mln_plugin.loaded_resource_buffer(loaded, 1)
	testing.expect(t, raw_data(empty) != nil && len(empty) == 0)
	testing.expect(t, raw_data(mln_plugin.loaded_resource_buffer(loaded, 2)) == nil)
	testing.expect_value(t, mln_plugin.loaded_resource_image_count(loaded), 1)
	image, has_image := mln_plugin.loaded_resource_image(loaded, 0)
	testing.expect(t, has_image && image.alpha == .Premultiplied && len(image.pixels) == 4)
	testing.expect(t, testkit.maybe(mln_plugin.loaded_resource_image(loaded, 1)) == nil)

	weak, err := mln_plugin.loaded_resource_downgrade(loaded)
	defer mln_plugin.weak_resource_destroy(&weak)
	testing.expect(t, err == nil)
	mln_plugin.loaded_resource_destroy(loaded)
	testing.expect(t, mln_plugin.weak_resource_is_alive(&weak))
	support.arc_release(resource)
	testing.expect(t, !mln_plugin.weak_resource_is_alive(&weak))
}

@(test)
port__plugin__layer__build__a_builder_fills_the_bucket_that_the_geometry_reads :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := engine_tile_geometry_builder_make()
	defer engine_tile_geometry_builder_destroy(&builder)
	backend := &builder.tile_geometry_builder_backend

	vertices, err := backend->add_vertices([]u8{1, 2, 3, 4, 5, 6, 7, 8}, 2, 4)
	testing.expect(t, err == nil && u32(vertices) == 0)
	_, err = backend->add_vertices([]u8{1, 2, 3}, 2, 4)
	testing.expect(t, err != nil)
	indexes: mln_plugin.Index_Stream_Id
	indexes, err = backend->add_indexes([]u16{0, 1, 0})
	testing.expect(t, err == nil && u32(indexes) == 0)
	range := mln_plugin.Draw_Range {
		index_count    = 3,
		instance_count = 1,
	}
	testing.expect(t, backend->add_draw_range(range) == nil)
	testing.expect(t, backend->set_metadata([]u8{9}) == nil)
	testing.expect(t, backend->set_metadata([]u8{8, 7}) == nil)
	testing.expect(t, backend->set_max_elevation(2.5) == nil)
	item := mln_plugin.Collision_Item {
		anchor         = {1, 2},
		cross_tile_key = 3,
		feature_index  = 4,
	}
	testing.expect(t, backend->add_collision_item(item) == nil)
	if testing.expect_value(t, len(builder.bucket.collision_items), 1) {
		made := builder.bucket.collision_items[0]
		testing.expect(t, made.anchor == {1, 2} && made.cross_tile_key == 3 && made.feature_index == 4)
	}

	geometry := engine_tile_geometry_make(&builder.bucket)
	read := &geometry.tile_geometry_backend
	testing.expect_value(t, read->vertex_stream_count(), 1)
	testing.expect_value(t, read->vertex_count(vertices), 2)
	testing.expect_value(t, read->vertex_stride(vertices), 4)
	other := mln_plugin.Vertex_Stream_Id(max(u32))
	testing.expect_value(t, read->vertex_count(other), 0)
	testing.expect_value(t, read->index_stream_count(), 1)
	testing.expect_value(t, read->index_count(indexes), 3)
	ranges := read->draw_ranges()
	testing.expect(t, len(ranges) == 1 && ranges[0] == range)
	testing.expect(t, slice.equal(read->metadata(), []u8{8, 7}))
	testing.expect_value(t, read->max_elevation(), 2.5)
	testing.expect_value(t, read->binder_interpolation_factor("a", 0, 1.0), 0)
	testing.expect(t, testkit.maybe(read->binder_statistics_max_f32("a", 1 << 16)) == nil)
}

@(test)
port__plugin__layer__resources__a_mesh_takes_what_its_descriptor_binds :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, mesh_body)
}

mesh_body :: proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
	inner := Resources{gpu, context_}
	backend := engine_resources_make(&inner)
	res := &backend.resources_backend

	program_attributes := [1]mln_plugin.Attribute_Desc{{name = "pos", format = .Short2}}
	program_textures := [1]mln_plugin.Texture_Desc{{name = "image", read = .Filtered, stages = .Fragment}}
	program_desc := mln_plugin.Program_Desc {
		name = "port_mesh_program",
		attributes = program_attributes[:],
		textures = program_textures[:],
		msl = mln_plugin.Msl_Source{vertex_main_function = "vs", fragment_main_function = "fs", source = "kernel"},
	}
	program, program_err := mln_plugin.resources_create_program(res, &program_desc)
	defer mln_plugin.program_destroy(program)
	testing.expectf(t, program_err == nil, "%s", error_message(program_err))
	slot, slot_err := mln_plugin.program_texture_slot(program, "image")
	testing.expect(t, slot_err == nil)

	bytes_ := [8]u8{}
	vertices, vertices_err := mln_plugin.resources_create_vertices(res, bytes_[:], 2, 4)
	defer mln_plugin.vertex_buffer_destroy(vertices)
	testing.expect(t, vertices_err == nil)
	_, bad_err := mln_plugin.resources_create_vertices(res, bytes_[:], 3, 4)
	testing.expect(t, bad_err != nil)
	dynamic_vertices, dynamic_err := mln_plugin.resources_create_dynamic_vertices(res, bytes_[:], 2, 4)
	defer mln_plugin.vertex_buffer_destroy(dynamic_vertices)
	testing.expect(t, dynamic_err == nil && mln_plugin.resources_update_vertices(res, dynamic_vertices, bytes_[:]))
	static_, _ := downcast_vertex_buffer(vertices)
	updated, _ := downcast_vertex_buffer(dynamic_vertices)
	testing.expect(
		t,
		reflect.union_variant_typeid(draw_context_vertices(context_, static_).data) !=
		reflect.union_variant_typeid(draw_context_vertices(context_, updated).data),
	)
	indexes, indexes_err := mln_plugin.resources_create_indexes(res, []u16{0, 1, 0})
	defer mln_plugin.index_buffer_destroy(indexes)
	testing.expect(t, indexes_err == nil)
	quads, quads_err := mln_plugin.resources_quad_indexes(res)
	defer mln_plugin.index_buffer_destroy(quads)
	testing.expect(t, quads_err == nil)
	sampler := mln_plugin.SAMPLER_STATE_DEFAULT
	texture, texture_err := mln_plugin.resources_create_texture(res, .Rgba8_Unorm, sampler)
	defer mln_plugin.texture_destroy(texture)
	testing.expect(t, texture_err == nil)
	pixel := [4]u8{}
	testing.expect(t, mln_plugin.resources_write_texture(res, texture, pixel[:], 1, 1) == nil)
	target, target_err := mln_plugin.resources_create_target(res, 4, 4, .Unsigned_Byte, {0.1, 0.2, 0.3, 0.4})
	defer mln_plugin.target_destroy(target)
	testing.expect(t, target_err == nil)

	attributes := [1]mln_plugin.Vertex_Attribute{{name = "pos", format = .Short2, offset = 0}}
	bindings := [1]mln_plugin.Vertex_Binding{{buffer = vertices, stride = 4, attributes = attributes[:]}}
	textures := [2]mln_plugin.Mesh_Desc_Texture{{slot, texture}, {slot, texture}}
	ranges := [1]mln_plugin.Draw_Range{{index_count = 3, instance_count = 1}}
	desc := mln_plugin.Mesh_Desc {
		program         = program,
		vertex_bindings = bindings[:],
		vertex_count    = 2,
		indexes         = indexes,
		ranges          = ranges[:],
		textures        = textures[:],
	}
	_, mesh_err := mln_plugin.resources_create_mesh(res, &desc)
	testing.expect_value(t, error_message(mesh_err), "mesh_desc.textures binds slot 0 twice")
	desc.textures = textures[:1]
	desc.extra_defines = {"A=1", "", "A=2"}
	_, mesh_err = mln_plugin.resources_create_mesh(res, &desc)
	testing.expect(t, strings.has_prefix(error_message(mesh_err), "mesh_desc.extra_defines: invalid define \"A\": "))
	desc.extra_defines = {"A=1", "", "B"}
	desc.vertex_bindings, desc.instance_bindings = nil, bindings[:]
	mesh: ^mln_plugin.Mesh
	mesh, mesh_err = mln_plugin.resources_create_mesh(res, &desc)
	testing.expectf(t, mesh_err == nil, "%s", error_message(mesh_err))
	mln_plugin.mesh_destroy(mesh)
	desc.vertex_bindings, desc.instance_bindings = bindings[:], nil
	desc.projection_variant, desc.color_mode = .Globe, .Additive
	desc.cull_face_mode = {
		enabled = true,
		side    = .Front,
		winding = .Cw,
	}
	desc.draw_mode = mln_plugin.Draw_Mode_Triangle_Strip{}
	mesh, mesh_err = mln_plugin.resources_create_mesh(res, &desc)
	defer mln_plugin.mesh_destroy(mesh)
	testing.expectf(t, mesh_err == nil, "%s", error_message(mesh_err))
	if mesh_err != nil {
		return
	}

	mesh_, _ := downcast_mesh(mesh)
	texture_, _ := downcast_texture(texture)
	objects := draw_context_mesh(context_, mesh_)
	if !testing.expect(t, objects != nil) {
		return
	}
	testing.expect_value(t, objects.vertex_count, 2)
	testing.expect_value(t, objects.color_mode, mln_gfx.COLOR_MODE_ADDITIVE)
	testing.expect_value(t, objects.cull_face_mode, to_cull_face_mode(desc.cull_face_mode))
	testing.expect_value(t, objects.mode, mln_gfx.DRAW_MODE_TRIANGLE_STRIP)
	testing.expect(t, len(objects.ranges) == 1 && objects.ranges[0] == to_draw_range(ranges[0]))
	reads_vertices :: proc(objects: ^Draw_Objects, vertices: ^mln_plugin.Vertex_Buffer) -> bool {
		of, _ := downcast_vertex_buffer(vertices)
		slot, bound := vertex_attribute_array_slot_of(&objects.vertex_attributes, "pos")
		source := vertex_attribute_array_at(&objects.vertex_attributes, slot) if bound else nil
		shared, is_shared := &source.(Shared_Attribute)
		return is_shared && shared.vertices == of^
	}
	testing.expect(t, reads_vertices(objects, vertices))
	program_, _ := downcast_program(program)
	key := resources_shader_key(&inner, program_, {}, .Globe)
	for define in ([2][2]string{{"A", "1"}, {"B", ""}}) {
		key, _ = mln_gfx.shader_key_with_named_define(key, define[0], define[1])
	}
	defer mln_gfx.shader_key_destroy(&key)
	testing.expect(t, mln_gfx.shader_key_equal(&objects.shader, &key))
	bound_texture := draw_objects_texture(objects, mln_gfx.Texture_Slot(0))
	testing.expect(t, bound_texture != nil && store_shared_equal(bound_texture, texture_))

	testing.expect(t, res->mesh_set_texture(mesh, slot, nil) == nil)
	testing.expect(t, draw_objects_texture(objects, mln_gfx.Texture_Slot(0)) == nil)
	testing.expect(t, res->mesh_set_texture(mesh, slot, texture) == nil)
	testing.expect(t, draw_objects_texture(objects, mln_gfx.Texture_Slot(0)) != nil)
	testing.expect(t, res->mesh_set_sampler(mesh, slot, sampler) == nil)
	testing.expect_value(t, objects.samplers[0], Maybe(mln_gfx.Sampler_State)(to_sampler(sampler)))
	bindings[0].buffer = dynamic_vertices
	testing.expect(t, res->mesh_bind_vertices(mesh, &bindings[0]) == nil)
	testing.expect(t, reads_vertices(objects, dynamic_vertices))
	testing.expect(t, mln_plugin.resources_write_texture_region(res, texture, pixel[:], 0, 0, 1, 1) == nil)
	outside := mln_plugin.resources_write_texture_region(res, texture, pixel[:], 1, 0, 1, 1)
	testing.expect(t, strings.has_prefix(error_message(outside), "write_texture_region failed: "))
	testing.expect(t, res->target_set_size(target, 6, 5) == nil)
	target_, _ := downcast_target(target)
	target_objects := draw_context_target(context_, target_)
	testing.expect(t, target_objects != nil && target_objects.size == {6, 5})
	testing.expect_value(t, target_objects.clear, {0.1, 0.2, 0.3, 0.4})
	testing.expect(t, !res->target_holds(target))
	draw_context_target(context_, target_).holds = true
	testing.expect(t, res->target_holds(target))

	draws := draws_default()
	defer draws_destroy(&draws)
	draws_backend := engine_draws_make(&draws)
	api := &draws_backend.draws_backend
	group := mln_plugin.draws_main(api)
	options: mln_plugin.Draw_Options
	testing.expect(t, mln_plugin.draw_group_push(group, mesh, options, nil) == nil)
	options.clip = true
	testing.expect(t, mln_plugin.draw_group_push(group, mesh, options, nil) != nil)
	options.clip = false
	ubo: mln_plugin.Projection_Ubo
	bad_tile := mln_plugin.Tile_Id {
		canonical_x = 1,
	}
	testing.expect(
		t,
		mln_plugin.draw_group_push_at(group, mesh, mln_plugin.Draw_Tile_Id(bad_tile), &ubo, options, nil) != nil,
	)
	testing.expect(t, mln_plugin.draw_group_push_at(group, mesh, {}, &ubo, options, nil) == nil)
	testing.expect(t, mln_plugin.draw_group_set_composite(group, {opacity = 0.5}) == nil)
	composite, composites := draws.main.composite.?
	testing.expect(t, composites && composite.opacity == 0.5)
	err := mln_plugin.draw_group_set_block(group, program, "nope", nil)
	testing.expect(t, err != nil)
	into_target := mln_plugin.draws_target(api, target)
	testing.expect(t, mln_plugin.draw_group_push(into_target, mesh, options, nil) == nil)

	stranger_vtable: mln_plugin.Target_VTable
	stranger := mln_plugin.Target {
		vtable = &stranger_vtable,
	}
	other_target := &stranger
	refused := mln_plugin.draws_target(api, other_target)
	err = mln_plugin.draw_group_push(refused, mesh, options, nil)
	testing.expect_value(t, error_message(err), "target was not created by the mln_engine host")
	err = mln_plugin.draws_lend(api, {})
	testing.expect_value(t, error_message(err), "raw GPU lending requires the C Plugin ABI host")
}

// What the hosted plugin of the next tests is to do, and what it saw.
Host_Log :: struct {
	t:         ^testing.T,
	// The plugins, instances and tile resources that went.
	dropped:   [3]int,
	// Whether `create_instance`, `build_tile_geometry`, `decode_resource` and
	// `create_tile_resources` fail.
	fails:     bool,
	// Whether `build_tile_geometry` adds nothing.
	bare:      bool,
	fade_ns:   u64,
	answer:    mln_plugin.Hit,
	builds:    int,
	hits:      int,
	prepares:  int,
	queries:   int,
	// The number of the last tile resources made, and of those before them.
	made:      int,
	previous:  int,
	view:      ^View, // Borrowed: valid until the test ends.
	frame:     ^Layer_Frame, // Borrowed: valid until the test ends.
	program:   ^mln_plugin.Program, // Borrowed: valid until the test ends.
	elevation: ^Terrain_Elevation, // Borrowed: valid until the test ends.
}

Host_Plugin :: struct {
	log: ^Host_Log, // Borrowed: valid until the test ends.
}

Host_Instance :: struct {
	log: ^Host_Log, // Borrowed: valid until the test ends.
}

Host_Tile :: struct {
	log:    ^Host_Log, // Borrowed: valid until the test ends.
	number: int,
}

HOST_PLUGIN_TYPE := mln_plugin.Layer_Plugin_Type(Host_Plugin, Host_Instance, Host_Tile) {
	instance_type = &HOST_INSTANCE_TYPE,
	desc = proc(plugin: ^Host_Plugin) -> mln_plugin.Layer_Desc {
		desc := mln_plugin.Layer_Desc {
			name  = "test:host",
			input = .Geometry_Tiles,
		}
		desc.properties = HOST_PROPERTIES[:]
		desc.reads_style_images = true
		return desc
	},
	create_instance = proc(
		plugin: ^Host_Plugin,
		evaluated: ^mln_plugin.Evaluated_Layer,
	) -> (
		instance: Host_Instance,
		err: mln_plugin.Error,
	) {
		testing.expect_value(plugin.log.t, mln_plugin.evaluated_layer_id(evaluated), "l")
		if plugin.log.fails {
			return {}, mln_plugin.error_invalid_state("no instance")
		}
		return {plugin.log}, nil
	},
	tile_fade_ns = proc(plugin: ^Host_Plugin, evaluated: ^mln_plugin.Evaluated_Layer) -> u64 {
		testing.expect_value(plugin.log.t, mln_plugin.evaluated_layer_id(evaluated), "l")
		return plugin.log.fade_ns
	},
	build_tile_geometry = host_plugin_build,
	decode_resource = host_plugin_decode,
	query_radius = proc(
		plugin: ^Host_Plugin,
		geometry: ^mln_plugin.Tile_Geometry,
		evaluated: ^mln_plugin.Evaluated_Layer,
	) -> f32 {
		metadata := mln_plugin.tile_geometry_metadata(geometry)
		return f32(len(metadata) * 10 + len(mln_plugin.evaluated_layer_id(evaluated)))
	},
	destroy = proc(plugin: ^Host_Plugin) {plugin.log.dropped[0] += 1},
}

HOST_INSTANCE_TYPE := mln_plugin.Layer_Instance_Type(Host_Instance, Host_Tile) {
	evaluate = proc(instance: ^Host_Instance, cx: ^mln_plugin.Evaluate_Cx) -> mln_plugin.Evaluation {
		layer := mln_plugin.evaluate_cx_evaluated(cx)
		testing.expect_value(instance.log.t, mln_plugin.evaluated_layer_id(layer), "l")
		evaluation := mln_plugin.Evaluation {
			passes = {.Translucent},
		}
		if ns, ok := mln_plugin.evaluate_cx_time_point_ns(cx); ok {
			testing.expect_value(instance.log.t, ns, mln_style.instant_to_ns(time.Tick{1000}))
			evaluation.repaint_after_ns = 50
		}
		return evaluation
	},
	update = host_instance_update,
	create_tile_resources = host_instance_create_tile_resources,
	prepare = host_instance_prepare,
	hit = host_instance_hit,
	hit_frame = host_instance_hit_frame,
	destroy = proc(instance: ^Host_Instance) {instance.log.dropped[1] += 1},
	destroy_tile_resources = proc(tile: ^Host_Tile) {tile.log.dropped[2] += 1},
}

HOST_SIDES := [?]string{"left", "middle", "right"}

// Thirteen layout properties, then eight paint properties, whose slots count from 0
// in each scope.
HOST_PROPERTIES := [?]mln_plugin.Property_Desc {
	{name = "l-scale", scope = .Layout, data_driven = true, default = mln_plugin.Property_Default_Float(1.0)},
	{name = "l-flag", scope = .Layout, data_driven = true, default = false},
	{name = "l-tint", scope = .Layout, data_driven = true, default = mln_plugin.Color{0, 0, 0, 1}},
	{name = "l-shift", scope = .Layout, data_driven = true, default = [2]f32{0, 0}},
	{name = "l-at", scope = .Layout, data_driven = true, default = mln_plugin.Lat_Lng{0, 0}},
	{name = "l-turn", scope = .Layout, data_driven = true, default = mln_plugin.Property_Default_Rotation_Degrees(0)},
	{name = "l-label", scope = .Layout, data_driven = true, default = "none"},
	{
		name = "l-side",
		scope = .Layout,
		data_driven = true,
		default = mln_plugin.Property_Default_Enum{variants = HOST_SIDES[:], default_index = 1},
	},
	{
		name = "l-model",
		scope = .Layout,
		data_driven = true,
		default = mln_plugin.Property_Default_Resource{usage = {.Draw}, kind = 3},
	},
	{
		name = "l-mesh",
		scope = .Layout,
		data_driven = true,
		default = mln_plugin.Property_Default_Resource{usage = {.Layout}, kind = 4},
	},
	{name = "l-unset", scope = .Layout, data_driven = true, default = "unset"},
	{
		name = "l-odd",
		scope = .Layout,
		data_driven = true,
		default = mln_plugin.Property_Default_Enum{variants = HOST_SIDES[:], default_index = 1},
	},
	{
		name = "l-bare",
		scope = .Layout,
		data_driven = true,
		default = mln_plugin.Property_Default_Enum{variants = HOST_SIDES[:], default_index = 1},
	},
	{
		name = "p-width",
		scope = .Paint,
		data_driven = true,
		attribute_name = "a_width",
		default = mln_plugin.Property_Default_Float(1.0),
	},
	{name = "p-on", scope = .Paint, data_driven = true, attribute_name = "a_on", default = false},
	{name = "p-ink", scope = .Paint, default = mln_plugin.Color{0, 0, 0, 1}},
	{name = "p-drift", scope = .Paint, default = [2]f32{0, 0}},
	{
		name = "p-cap",
		scope = .Paint,
		default = mln_plugin.Property_Default_Enum{variants = HOST_SIDES[:], default_index = 1},
	},
	{name = "p-spin", scope = .Paint, default = mln_plugin.Property_Default_Rotation_Degrees(0)},
	{name = "p-text", scope = .Paint, default = "none"},
	{
		name = "p-halo",
		scope = .Paint,
		data_driven = true,
		attribute_name = "a_halo",
		default = mln_plugin.Property_Default_Float(1.0),
	},
}

HOST_STYLE :: `{"version": 8, "sources": {}, "layers": [{
	"id": "l", "type": "test:host", "source": "s", "source-layer": "pts", "filter": ["has", "s"],
	"layout": {
		"l-scale": ["interpolate", ["linear"], ["zoom"], 0, 1, 10, ["get", "n"]],
		"l-flag": ["has", "n"],
		"l-tint": "#00ff00",
		"l-shift": [3, 4],
		"l-at": [-122, 45],
		"l-turn": 90,
		"l-label": ["get", "s"],
		"l-side": ["get", "side"],
		"l-model": ["get", "u"],
		"l-mesh": ["get", "u"],
		"l-odd": ["get", "s"]
	},
	"paint": {
		"p-width": ["interpolate", ["linear"], ["zoom"], 0, ["get", "n"], 10, 100],
		"p-on": ["boolean", ["feature-state", "hover"], false],
		"p-ink": "#0000ff",
		"p-drift": [5, 6],
		"p-cap": "right",
		"p-spin": 45,
		"p-text": "words",
		"p-halo": 2
	}
}]}`

HOST_TILE :: mln_plugin.Tile_Id {
	overscaled_z = 5,
	wrap         = 0,
	canonical_z  = 4,
	canonical_x  = 3,
	canonical_y  = 2,
}

expect_error :: proc(t: ^testing.T, err: mln_plugin.Error, want: string, loc := #caller_location) {
	testing.expect_value(t, error_message(err), want, loc = loc)
}

// What the context of `Host`'s tile gives a plugin.
host_plugin_build :: proc(
	plugin: ^Host_Plugin,
	cx: ^mln_plugin.Tile_Build_Cx,
	out: ^mln_plugin.Tile_Geometry_Builder,
) -> (
	err: mln_plugin.Error,
) {
	t := plugin.log.t
	plugin.log.builds += 1
	testing.expect_value(t, mln_plugin.tile_build_cx_tile_id(cx), HOST_TILE)
	testing.expect_value(t, mln_plugin.tile_build_cx_zoom(cx), 5.0)
	testing.expect_value(t, mln_plugin.tile_build_cx_mode(cx), mln_plugin.Map_Mode.Static)
	testing.expect_value(t, mln_plugin.tile_build_cx_pixel_ratio(cx), 1.5)
	testing.expect(t, mln_plugin.tile_build_cx_first_load(cx))
	testing.expect_value(t, mln_plugin.tile_build_cx_layer_count(cx), 1)
	testing.expect_value(t, mln_plugin.tile_build_cx_feature_count(cx), 2)
	layer := mln_plugin.tile_build_cx_layer(cx, 0)
	testing.expect(t, layer != nil && mln_plugin.evaluated_layer_id(layer) == "l")
	testing.expect(t, mln_plugin.tile_build_cx_layer(cx, 1) == nil)
	if plugin.log.bare {
		return nil
	}

	NOT_LOADED :: "no feature loaded; call load_feature first"
	host := container_of(cx, Engine_Tile_Build_Cx, "tile_build_cx_backend")
	testing.expect(t, engine_tile_build_cx_layer_ref(host, 0) != nil && engine_tile_build_cx_layer_ref(host, 1) == nil)
	testing.expect(t, !engine_tile_build_cx_has_loaded_feature(host))
	scale: f32
	scale, err = mln_plugin.tile_build_cx_eval_layout_f32(cx, 0, 0, true)
	expect_error(t, err, NOT_LOADED)
	expect_error(t, mln_plugin.tile_build_cx_populate_binders(cx, 1), NOT_LOADED)
	expect_error(t, mln_plugin.tile_build_cx_index_current_feature(cx), NOT_LOADED)
	testing.expect(t, mln_plugin.tile_build_cx_feature_ring(cx, 0) == nil)
	// Without a feature, the expression has no value: the default.
	scale, err = mln_plugin.tile_build_cx_eval_layout_f32(cx, 0, 0, false)
	testing.expect(t, err == nil && scale == 1.0)
	_, err = mln_plugin.tile_build_cx_eval_layout_resource(cx, 0, 9, false)
	expect_error(t, err, "feature-dependent layout resource requires for_current_feature = true")
	_, err = mln_plugin.tile_build_cx_load_feature(cx, 2)
	expect_error(t, err, "selected_index out of range")

	first, second: mln_plugin.Loaded_Feature_Info
	first, err = mln_plugin.tile_build_cx_load_feature(cx, 0)
	defer mln_plugin.loaded_feature_info_destroy(&first)
	testing.expect(t, err == nil && engine_tile_build_cx_has_loaded_feature(host))
	testing.expect_value(t, first, mln_plugin.Loaded_Feature_Info{1, .Point, 1, nil})
	for slot in ([2]u32{8, 9}) {
		if slot == 8 {
			model: Maybe(u32)
			model, err = mln_plugin.tile_build_cx_eval_draw_resource(cx, 0, slot, true)
			testing.expect(t, err == nil && model == nil, "an empty URL")
		} else {
			mesh: Maybe(mln_plugin.Layout_Resource)
			mesh, err = mln_plugin.tile_build_cx_eval_layout_resource(cx, 0, slot, true)
			testing.expect(t, err == nil && mesh == nil, "an empty URL")
		}
	}
	side: u32
	side, err = mln_plugin.tile_build_cx_eval_layout_enum(cx, 0, 7, true)
	testing.expect(t, err == nil && side == 1, "the default for a value that isn't a variant")
	side, err = mln_plugin.tile_build_cx_eval_layout_enum(cx, 0, 12, true)
	testing.expect(t, err == nil && side == 1, "the default without a value")

	second, err = mln_plugin.tile_build_cx_load_feature(cx, 1)
	defer mln_plugin.loaded_feature_info_destroy(&second)
	testing.expect(t, err == nil)
	testing.expect_value(t, second.feature_index, 2)
	testing.expect_value(t, second.feature_type, mln_plugin.Feature_Type.Line_String)
	testing.expect_value(t, second.ring_count, 1)
	id, has_id := second.id.?
	number, is_number := id.(u64)
	testing.expect(t, has_id && is_number && number == 9)
	ring := mln_plugin.tile_build_cx_feature_ring(cx, 0)
	testing.expectf(t, slice.equal(ring, [][2]i16{{10, 20}, {30, 40}, {50, 60}}), "%v", ring)
	testing.expect(t, mln_plugin.tile_build_cx_feature_ring(cx, 1) == nil)

	// Halfway from 1 to the feature's 3, at the tile's zoom, 5.
	scale, err = mln_plugin.tile_build_cx_eval_layout_f32(cx, 0, 0, true)
	testing.expect(t, err == nil)
	testing.expect_value(t, scale, 2.0)
	flag: bool
	flag, err = mln_plugin.tile_build_cx_eval_layout_bool(cx, 0, 1, true)
	testing.expect(t, err == nil && flag)
	tint: mln_plugin.Color
	tint, err = mln_plugin.tile_build_cx_eval_layout_color(cx, 0, 2, true)
	testing.expect(t, err == nil && tint == {0, 1, 0, 1})
	shift: [2]f32
	shift, err = mln_plugin.tile_build_cx_eval_layout_vec2(cx, 0, 3, true)
	testing.expect(t, err == nil && shift == {3, 4})
	at: mln_plugin.Lat_Lng
	at, err = mln_plugin.tile_build_cx_eval_layout_lat_lng(cx, 0, 4, true)
	testing.expect(t, err == nil && at == {45, -122})
	turn: f32
	turn, err = mln_plugin.tile_build_cx_eval_layout_rotation_degrees(cx, 0, 5, true)
	testing.expect(t, err == nil && turn == 90)
	label: string
	label, err = mln_plugin.tile_build_cx_eval_layout_str(cx, 0, 6, true)
	testing.expect(t, err == nil && label == "text")
	label, err = mln_plugin.tile_build_cx_eval_layout_str(cx, 0, 10, true)
	testing.expect(t, err == nil && label == "unset")
	side, err = mln_plugin.tile_build_cx_eval_layout_enum(cx, 0, 7, true)
	testing.expect(t, err == nil && side == 2)

	// What isn't there, or isn't of the type.
	_, err = mln_plugin.tile_build_cx_eval_layout_bool(cx, 1, 1, true)
	expect_error(t, err, "layer_index 1 out of range")
	_, err = mln_plugin.tile_build_cx_eval_layout_bool(cx, 0, 13, true)
	expect_error(t, err, "layout slot 13 out of range")
	_, err = mln_plugin.tile_build_cx_eval_layout_bool(cx, 0, 0, true)
	expect_error(t, err, "layout slot 0 has mismatched property type")
	_, err = mln_plugin.tile_build_cx_eval_layout_enum(cx, 1, 7, true)
	expect_error(t, err, "layer_index 1 out of range")
	_, err = mln_plugin.tile_build_cx_eval_layout_enum(cx, 0, 13, true)
	expect_error(t, err, "layout slot 13 out of range")
	_, err = mln_plugin.tile_build_cx_eval_layout_enum(cx, 0, 6, true)
	expect_error(t, err, "layout slot 6 is not an enum property")

	// The files that the features name.
	_, err = mln_plugin.tile_build_cx_eval_draw_resource(cx, 0, 13, true)
	expect_error(t, err, "layout slot 13 is not a resource property")
	for slot in ([2]u32{6, 9}) {
		_, err = mln_plugin.tile_build_cx_eval_draw_resource(cx, 0, slot, true)
		testing.expect(t, strings.has_suffix(error_message(err), " is not a draw resource property"))
	}
	for slot in ([2]u32{6, 8}) {
		_, err = mln_plugin.tile_build_cx_eval_layout_resource(cx, 0, slot, true)
		testing.expect(t, strings.has_suffix(error_message(err), " is not a layout resource property"))
	}
	for _ in 0 ..< 2 {
		model: Maybe(u32)
		model, err = mln_plugin.tile_build_cx_eval_draw_resource(cx, 0, 8, true)
		index, named := model.?
		testing.expect(t, err == nil && named && index == 0)
	}
	mesh: Maybe(mln_plugin.Layout_Resource)
	mesh, err = mln_plugin.tile_build_cx_eval_layout_resource(cx, 0, 9, true)
	file, found := mesh.?
	testing.expect(t, err == nil && found && file.id == 7 && slice.equal(file.bytes, []u8{1, 2, 3}))

	frames: []Maybe(mln_plugin.Ground_Frame)
	frames, err = mln_plugin.tile_build_cx_ground_frames(cx, {{0, 0}, {4096, 4096}})
	defer delete(frames, context.allocator)
	raw := engine_tile_build_cx_raw_ground_frames(host, {{0, 0}, {4096, 4096}})
	defer delete(raw, context.allocator)
	if testing.expect(t, err == nil && len(frames) == 2 && len(raw) == 2) {
		for frame, i in frames {
			f, metric := frame.?
			testing.expect(t, metric && f.east.x > 0 && f.north.y < 0)
			g, raw_metric := raw[i].?
			testing.expect(t, raw_metric && g == {f.east.x, f.east.y, f.north.x, f.north.y})
		}
	}

	testing.expect(t, mln_plugin.tile_build_cx_depend_on_image(cx, "icon") == nil)
	_, err = mln_plugin.tile_geometry_builder_add_vertices(out, {1, 2, 3, 4, 5, 6, 7, 8}, 2, 4)
	testing.expect(t, err == nil)
	_, err = mln_plugin.tile_geometry_builder_add_indexes(out, {0, 1, 0})
	testing.expect(t, err == nil)
	testing.expect(t, mln_plugin.tile_geometry_builder_set_metadata(out, {1, 2}) == nil)
	testing.expect(t, mln_plugin.tile_build_cx_populate_binders(cx, 2) == nil)
	testing.expect(t, mln_plugin.tile_build_cx_index_current_feature(cx) == nil)
	return mln_plugin.error_native("no geometry") if plugin.log.fails else nil
}

host_plugin_decode :: proc(
	plugin: ^Host_Plugin,
	cx: ^mln_plugin.Resource_Decode_Cx,
	out: ^mln_plugin.Resource_Builder,
) -> mln_plugin.Error {
	t := plugin.log.t
	testing.expect_value(t, mln_plugin.resource_decode_cx_kind(cx), 3)
	testing.expect_value(t, mln_plugin.resource_decode_cx_url(cx), "https://a/x")
	testing.expect(t, mln_plugin.resource_builder_set_layout(out, mln_plugin.resource_decode_cx_bytes(cx)) == nil)
	for alpha, want in ([2]mln_plugin.Image_Alpha{.Straight, .Premultiplied}) {
		index, err := mln_plugin.resource_builder_add_buffer(out, {u8(want)})
		testing.expect(t, err == nil && index == want)
		index, err = mln_plugin.resource_builder_add_encoded_image(out, {u8(want)}, alpha)
		testing.expect(t, err == nil && index == want)
	}
	return mln_plugin.error_native("bad file") if plugin.log.fails else nil
}

// A layer type of a plugin, a layer of it, and the features of a tile that it
// lays out. Must not move once `host_init` made it.
Host :: struct {
	log:               Host_Log,
	layer_type:        ^Dynamic_Layer_Type, // Strong.
	registry:          ^mln_style.Style_Registry, // Strong.
	parsed:            mln_style.Style, // Owned.
	layer:             ^Render_Layer, // Owned.
	hosted:            ^Dynamic_Hosted, // `layer`'s.
	tile_data:         Tile_Tile_Data, // Owned.
	tile_layers:       Tile_Layers, // Owned.
	bucket_parameters: Bucket_Parameters, // Its world is owned.
	transform:         Transform, // Owned.
}

host_init :: proc(t: ^testing.T, self: ^Host, globe := false) {
	self.log.t = t
	err: mln_plugin.Error
	self.layer_type, err = build_layer_type(Host_Plugin{&self.log}, &HOST_PLUGIN_TYPE)
	if err != nil {
		testing.fail_now(t, error_message(err))
	}
	types := [1]^mln_style.Erased_Style_Layer_Type {
		mln_style.erased_style_layer_type_retain(&self.layer_type.config.style.erased_style_layer_type),
	}
	self.registry = support.arc_create(
		mln_style.style_registry_make(mln_style.functions_with_builtins(), types[:], {}, {}, {}),
		mln_style.style_registry_destroy,
	)
	parse_err: mln_style.Error
	self.parsed, parse_err = mln_style.style_from_json(self.registry, HOST_STYLE)
	if parse_err != nil {
		testing.fail_now(t, parse_err.message)
	}
	self.layer = erased_layer_type_create_render_layer(
		&self.layer_type.erased_layer_type,
		mln_style.style_layer(&self.parsed, "l").style,
	)
	parameters := mln_style.property_evaluation_parameters_make(2.0)
	render_layer_evaluate(self.layer, &parameters)
	self.hosted = container_of(self.layer, Dynamic_Hosted, "render_layer")

	features := make([dynamic]Geo_Json_Feature)
	add :: proc(
		features: ^[dynamic]Geo_Json_Feature,
		geometry: geo_types.Geometry(i16),
		id: mln_style.Identifier,
		n: f64,
		names: ..[2]string,
	) {
		properties := mln_style.value_object_make()
		mln_style.sorted_map_insert(&properties, strings.clone("n"), mln_style.Feature_Value(n))
		for name in names {
			mln_style.sorted_map_insert(
				&properties,
				strings.clone(name[0]),
				mln_style.Feature_Value(strings.clone(name[1])),
			)
		}
		append(
			features,
			Geo_Json_Feature {
				geometry = geometry,
				properties = mln_style.shared_property_map_create(properties),
				id = id,
				destroy_p = mln_style.shared_property_map_release,
			},
		)
	}
	point := geo_types.Geometry(i16)(geo_types.point_make(i16(0), 0))
	line := geo_types.Geometry(i16)(geo_types.line_string_from_iter([][2]i16{{10, 20}, {30, 40}, {50, 60}}))
	add(&features, point, {}, 1.0)
	add(&features, point, {}, 1.0, {"s", "a"}, {"side", "up"}, {"u", ""})
	add(&features, line, u64(9), 3.0, {"s", "text"}, {"side", "right"}, {"u", "https://a/x"})
	self.tile_data = Tile_Tile_Data(shared_geo_json_features_create(features))
	self.tile_layers = tile_layers_make(&self.tile_data)
	self.bucket_parameters = {
		tile_id                 = overscaled_tile_id_make(5, 0, mln_style.canonical_tile_id_make(4, 3, 2)),
		mode                    = .Static,
		pixel_ratio             = 1.5,
		subdivision_granularity = mln_style.SUBDIVISION_GRANULARITY_SETTING_NONE,
		world                   = mln_style.style_world(&self.parsed),
	}
	self.transform = transform_make(.Height_Only)
	testing.expect(t, transform_resize(&self.transform, {64, 32}) == nil)
	if globe {
		transform_set_projection(&self.transform, view_projection_vertical_perspective())
	}
	center, center_err := mln_style.lat_lng_make(77.0, -100.0)
	testing.expect(t, center_err == nil)
	camera := Camera_Options {
		center  = center,
		zoom    = 6.0,
		bearing = 30.0,
		pitch   = 20.0,
	}
	transform_jump_to(&self.transform, &camera)
	self.log.view = &self.transform.state.view
}

// Leaves `log`, which a test reads afterwards.
host_destroy :: proc(self: ^Host) {
	transform_destroy(&self.transform)
	mln_style.world_mapping_destroy(&self.bucket_parameters.world)
	tile_layers_destroy(&self.tile_layers)
	tile_tile_data_destroy(&self.tile_data)
	render_layer_destroy(self.layer)
	mln_style.style_destroy(&self.parsed)
	support.arc_release(self.registry)
	support.arc_release(self.layer_type)
	self.layer_type = nil
}

// What the layer's layout makes of the tile. Free it with `built_destroy`.
host_build :: proc(t: ^testing.T, self: ^Host) -> Built {
	filter_groups := filter_groups_default()
	defer filter_groups_destroy(&filter_groups)
	needed := dependencies_default()
	defer dependencies_destroy(&needed)
	erased := &self.layer_type.erased_layer_type
	group := []^Erased_Evaluated_Layer{&self.hosted.values.evaluated.erased_evaluated_layer}
	layout, err := erased_layer_type_create_layout(
		erased,
		group,
		{
			bucket_parameters = &self.bucket_parameters,
			tile_layers = &self.tile_layers,
			layer_resource_dependencies = &needed.layer_resources,
			filter_groups = &filter_groups,
		},
	)
	if err != nil || layout == nil {
		testing.fail_now(t, "no layout")
	}
	resolved := resolved_default()
	defer resolved_destroy(&resolved)
	mln_style.sorted_map_insert(
		&resolved.layer_resources,
		layout_resource_key_make("test:host", 4, "https://a/x", .Style),
		support.arc_create(
			Layout_Resource{id = 7, bytes = slice.clone_to_dynamic([]u8{1, 2, 3})},
			layout_resource_destroy,
		),
	)
	built := Built {
		buckets            = layout_buckets_with_capacity(1),
		feature_index      = feature_index_builder_make(nil),
		image_dependencies = make(Image_Dependencies),
	}
	available: mln_style.Sorted_Set(string)
	err = erased_layout_build(layout, &resolved, &self.tile_layers, &built, &self.bucket_parameters, &available, true)
	testing.expect(t, err == nil)
	return built
}

// The bucket of `built`, borrowed.
host_bucket :: proc(built: ^Built) -> ^Dynamic_Bucket {
	return erased_bucket_downcast_ref(Dynamic_Bucket, layout_buckets_bucket(&built.buckets, 0))
}

// A plugin reads its layer and the features of a tile through the host's
// contexts, and its geometry becomes the tile's bucket; without geometry, or
// with an error, there is none.
@(test)
port__plugin__layer__a_hosted_plugin_lays_out_a_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	host: Host
	host_init(t, &host)
	{
		logs := log_capture_make()
		defer log_capture_destroy(&logs)
		context.logger = logs.logger
		for outcome in 0 ..< 3 {
			host.log.bare, host.log.fails = outcome == 1, outcome == 2
			built := host_build(t, &host)
			defer built_destroy(&built)
			testing.expect_value(t, host.log.builds, outcome + 1)
			testing.expect_value(t, len(built.buckets.buckets), 1 if outcome == 0 else 0)
			if outcome != 0 {
				continue
			}
			bucket := host_bucket(&built)
			testing.expect_value(t, len(bucket.vertices), 1)
			testing.expect_value(t, len(bucket.indexes), 1)
			testing.expect(t, slice.equal(bucket.metadata[:], []u8{1, 2}))
			testing.expect(t, layer_binders_get(&bucket.binders, "l") != nil)
			if testing.expect_value(t, len(bucket.draw_resources), 1) {
				testing.expect_value(t, bucket.draw_resources[0].url, "https://a/x")
				testing.expect_value(t, bucket.draw_resources[0].kind, 3)
				testing.expect_value(t, bucket.draw_resources[0].origin, mln_style.Url_Origin.Tile_Data)
			}
			if testing.expect_value(t, len(built.feature_index.entries), 1) {
				testing.expect_value(t, built.feature_index.entries[0].index, 2)
			}
			testing.expect(t, "icon" in built.image_dependencies)
			handler := host.layer_type.handler
			radius := dynamic_layer_handler_query_radius(handler, bucket, host.hosted.values.evaluated)
			testing.expect_value(t, radius, 21.0)
		}
		failed := log_capture_count(
			&logs,
			.Error,
			LOG_TARGET_PARSE_TILE,
			"plugin layer tile geometry build failed layer_type=test:host tile_id=4/3/2=>5 error=plugin layer 'test:host' build_tile_geometry failed: NativeError: no geometry",
		)
		testing.expect_value(t, failed, 1)

		handler := host.layer_type.handler
		host.log.fade_ns = 7
		testing.expect_value(t, dynamic_layer_handler_tile_fade(handler, host.hosted.values.evaluated), 7)
		host.log.fade_ns = max(u64)
		longest := dynamic_layer_handler_tile_fade(handler, host.hosted.values.evaluated)
		testing.expect_value(t, longest, max(time.Duration))

		for fails in ([2]bool{false, true}) {
			host.log.fails = fails
			out := Resource_Decode_Builder{}
			defer resource_decode_builder_destroy(&out)
			err := dynamic_layer_handler_decode_resource(handler, 3, "https://a/x", {5, 6}, &out)
			testing.expect_value(
				t,
				err.message if err != nil else "",
				"plugin layer 'test:host' decode_resource failed: NativeError: bad file" if fails else "",
			)
			testing.expect(t, slice.equal(out.layout[:], []u8{5, 6}) && len(out.buffers) == 2)
			if testing.expect_value(t, len(out.pending_images), 2) {
				testing.expect(t, !out.pending_images[0].premultiplied && out.pending_images[1].premultiplied)
			}
		}

		// The plugin that fails to make an instance has one that draws nothing.
		disabled := dynamic_layer_handler_create_instance(handler, &host.hosted.values)
		defer dynamic_layer_instance_destroy(disabled)
		testing.expect_value(t, dynamic_layer_instance_evaluate(disabled, nil), EVALUATION_NONE)
		no_instance := log_capture_count(
			&logs,
			.Error,
			LOG_TARGET_RENDER,
			"plugin layer create_instance failed; disabling layer instance layer_type=test:host error=InvalidState: no instance",
		)
		testing.expect_value(t, no_instance, 1)
	}
	testing.expect_value(t, host.log.dropped, [3]int{})
	host_destroy(&host)
	testing.expect_value(t, host.log.dropped, [3]int{1, 1, 0})
}

QUERY :: [?]mln_style.Geometry_Coordinate{{1, 2}, {300, 400}}
SCREEN :: [?]Screen_Coordinate{{5, 6}, {40, 20}}

host_instance_hit :: proc(instance: ^Host_Instance, cx: ^mln_plugin.Hit_Cx) -> mln_plugin.Hit {
	t, view := instance.log.t, instance.log.view
	instance.log.hits += 1
	testing.expect_value(t, mln_plugin.evaluated_layer_id(mln_plugin.hit_cx_evaluated(cx)), "l")
	testing.expect_value(t, mln_plugin.view_info(mln_plugin.hit_cx_view(cx)).zoom, view_zoom(view))
	info := mln_plugin.hit_cx_info(cx)
	tile := HOST_TILE
	tile.overscaled_z = 4
	testing.expect_value(t, info.tile_id, tile)
	testing.expect_value(t, info.pixels_to_tile_units, 2.0)
	testing.expect(t, info.has_ground)
	testing.expect(t, slice.equal(info.query_geometry, [][2]i16{{1, 2}, {300, 400}}))
	testing.expect(t, slice.equal(info.screen_geometry, []mln_plugin.Screen_Point{{5, 6}, {40, 20}}))
	testing.expect_value(t, info.feature_ring_count, 1)
	ring := mln_plugin.hit_cx_feature_ring(cx, 0)
	testing.expect(t, slice.equal(ring, [][2]i16{{10, 20}, {30, 40}, {50, 60}}))
	testing.expect(t, mln_plugin.hit_cx_feature_ring(cx, 1) == nil)

	// The paint at the view's zoom, 6, from the feature's 3 at 0 to 100 at
	// 10; the layout at the tile's, 5.
	width, err := mln_plugin.hit_cx_eval_paint_f32(cx, 0)
	testing.expect(t, err == nil && abs(width - 61.2) < 1e-4)
	on: bool
	on, err = mln_plugin.hit_cx_eval_paint_bool(cx, 1)
	testing.expect(t, err == nil && on)
	ink: mln_plugin.Color
	ink, err = mln_plugin.hit_cx_eval_paint_color(cx, 2)
	testing.expect(t, err == nil && ink == {0, 0, 1, 1})
	drift: [2]f32
	drift, err = mln_plugin.hit_cx_eval_paint_vec2(cx, 3)
	testing.expect(t, err == nil && drift == {5, 6})
	cap_: u32
	cap_, err = mln_plugin.hit_cx_eval_paint_enum(cx, 4)
	testing.expect(t, err == nil && cap_ == 2)
	spin: f32
	spin, err = mln_plugin.hit_cx_eval_paint_rotation_degrees(cx, 5)
	testing.expect(t, err == nil && spin == 45)
	text: string
	text, err = mln_plugin.hit_cx_eval_paint_string(cx, 6)
	testing.expect(t, err == nil && text == "words")
	delete(text)
	_, err = mln_plugin.hit_cx_eval_paint_f32(cx, 1)
	expect_error(t, err, "paint slot 1 is not a float property")
	_, err = mln_plugin.hit_cx_eval_paint_bool(cx, 8)
	expect_error(t, err, "paint slot 8 is not a bool property")
	_, err = mln_plugin.hit_cx_eval_paint_color(cx, 0)
	expect_error(t, err, "paint slot 0 is not a color property")
	_, err = mln_plugin.hit_cx_eval_paint_vec2(cx, 0)
	expect_error(t, err, "paint slot 0 is not a vec2 property")
	_, err = mln_plugin.hit_cx_eval_paint_rotation_degrees(cx, 0)
	expect_error(t, err, "paint slot 0 is not a rotation property")
	_, err = mln_plugin.hit_cx_eval_paint_string(cx, 0)
	expect_error(t, err, "paint slot 0 is not a string/enum property")
	_, err = mln_plugin.hit_cx_eval_paint_enum(cx, 8)
	expect_error(t, err, "paint slot 8 out of range")
	_, err = mln_plugin.hit_cx_eval_paint_enum(cx, 6)
	expect_error(t, err, "paint slot 6 is not an enum property")

	scale: f32
	scale, err = mln_plugin.hit_cx_eval_layout_f32(cx, 0)
	testing.expect(t, err == nil && scale == 2.0)
	flag: bool
	flag, err = mln_plugin.hit_cx_eval_layout_bool(cx, 1)
	testing.expect(t, err == nil && flag)
	tint: mln_plugin.Color
	tint, err = mln_plugin.hit_cx_eval_layout_color(cx, 2)
	testing.expect(t, err == nil && tint == {0, 1, 0, 1})
	shift: [2]f32
	shift, err = mln_plugin.hit_cx_eval_layout_vec2(cx, 3)
	testing.expect(t, err == nil && shift == {3, 4})
	turn: f32
	turn, err = mln_plugin.hit_cx_eval_layout_rotation_degrees(cx, 5)
	testing.expect(t, err == nil && turn == 90)
	side: u32
	for case_ in ([3][2]u32{{7, 2}, {11, 1}, {12, 1}}) {
		side, err = mln_plugin.hit_cx_eval_layout_enum(cx, case_[0])
		testing.expect_value(t, side, case_[1])
		testing.expect(t, err == nil)
	}
	for slot, i in ([2]u32{6, 10}) {
		text, err = mln_plugin.hit_cx_eval_layout_string(cx, slot)
		testing.expect(t, err == nil && text == ("text" if i == 0 else "unset"))
		delete(text)
	}
	_, err = mln_plugin.hit_cx_eval_layout_f32(cx, 13)
	expect_error(t, err, "layout slot 13 out of range")
	_, err = mln_plugin.hit_cx_eval_layout_f32(cx, 1)
	expect_error(t, err, "layout slot 1 has mismatched property type")
	_, err = mln_plugin.hit_cx_eval_layout_enum(cx, 13)
	expect_error(t, err, "layout slot 13 out of range")
	_, err = mln_plugin.hit_cx_eval_layout_enum(cx, 6)
	expect_error(t, err, "layout slot 6 is not an enum property")

	// The geometry.
	region := container_of(cx, Engine_Hit_Cx, "hit_cx_backend").region
	moved: [][2]i16
	moved, err = mln_plugin.hit_cx_translated_query_geometry(cx, {3, 5}, .Map)
	testing.expect(t, err == nil)
	testing.expectf(t, slice.equal(moved, [][2]i16{{-5, -8}, {294, 390}}), "%v", moved)
	delete(moved, context.allocator)
	moved, err = mln_plugin.hit_cx_translated_query_geometry(cx, {0, 0}, .Viewport)
	testing.expect(t, err == nil && slice.equal(moved, info.query_geometry))
	delete(moved, context.allocator)
	expect_points :: proc(
		t: ^testing.T,
		found: [][2]i16,
		want: mln_style.Geometry_Coordinates,
		loc := #caller_location,
	) {
		if testing.expect_value(t, len(found), len(want), loc = loc) {
			for p, i in want {
				testing.expect_value(t, found[i], p, loc = loc)
			}
		}
		delete(found, context.allocator)
		delete(want)
	}
	// Turned by the map's bearing.
	turned, _ := translate_query_geometry(region.geometry, {30, 50}, .Viewport, f32(-view_bearing_rad(view)), 2.0)
	testing.expectf(t, turned[0] != {1 - 60, 2 - 100}, "%v", turned)
	moved, err = mln_plugin.hit_cx_translated_query_geometry(cx, {30, 50}, .Viewport)
	expect_points(t, moved, turned)
	moved, err = mln_plugin.hit_cx_plane_geometry(cx, 50.0, {1, 2}, .Map)
	expect_points(t, moved, query_region_plane_geometry(region, 50.0, {1, 2}, .Map))
	place, shown := mln_plugin.hit_cx_viewport_point(cx, 100, 200, 30)
	at := query_region_viewport_point(region, {100, 200}, 30)
	testing.expect(t, shown && place == at)
	testing.expect_value(
		t,
		mln_plugin.hit_cx_map_aligned_scale_at(cx, 100, 200),
		tile_projector_map_aligned_scale_at(region.projector, &{100, 200}),
	)
	size := mln_plugin.hit_cx_pitch_scaled_size(cx, 8, {100, 200}, 30, .Viewport, .Map)
	testing.expect(t, size != 8)
	testing.expect_value(t, size, query_region_pitch_scaled_size(region, 8, {100, 200}, 30, .Viewport, .Map))
	testing.expect(t, mln_plugin.hit_cx_shows(cx, 4551, 3840, 3000))
	if view_is_globe(view) {
		// Half the way around the globe, on it and far above it.
		low, high := mln_plugin.hit_cx_shows(cx, 65536, 3840, 0), mln_plugin.hit_cx_shows(cx, 65536, 3840, 1e8)
		testing.expectf(t, !low && high, "%v %v", low, high)
	}
	height := mln_plugin.hit_cx_ground_height(cx, {4096, 10})
	testing.expect(t, height > 0)
	testing.expect_value(t, height, query_region_ground_height(region, {4096, 10}))
	return instance.log.answer
}

host_instance_hit_frame :: proc(instance: ^Host_Instance, cx: ^mln_plugin.Frame_Query_Cx) {
	t, seen_log := instance.log.t, instance.log
	seen_log.queries += 1
	testing.expect_value(t, mln_plugin.evaluated_layer_id(mln_plugin.frame_query_cx_evaluated(cx)), "l")
	testing.expect_value(t, mln_plugin.view_info(mln_plugin.frame_query_cx_view(cx)).zoom, view_zoom(seen_log.view))
	screen := mln_plugin.frame_query_cx_geometry(cx)
	testing.expect(t, slice.equal(screen, []mln_plugin.Screen_Point{{5, 6}, {40, 20}}))
	testing.expect_value(t, mln_plugin.frame_query_cx_has_ground(cx), seen_log.elevation != nil)
	bad := mln_plugin.Tile_Id {
		canonical_x = 1,
	}
	testing.expect_value(t, mln_plugin.frame_query_cx_ground_height(cx, mln_plugin.Draw_Tile_Id(bad), 1, 1), 0)
	testing.expect_value(t, mln_plugin.frame_query_cx_ground_visibility(cx, mln_plugin.Draw_Tile_Id(bad), 1, 1, 0), 1)
	height := mln_plugin.frame_query_cx_ground_height(cx, mln_plugin.Draw_Tile_Id(HOST_TILE), 4096, 10)
	visibility := mln_plugin.frame_query_cx_ground_visibility(
		cx,
		mln_plugin.Draw_Tile_Id(HOST_TILE),
		4551,
		3840,
		-10000,
	)
	if seen_log.elevation == nil {
		testing.expect(t, height == 0 && visibility == 1)
	} else {
		ground := Tile_Ground {
			ground = seen_log.elevation,
			tile   = Unwrapped_Tile_ID{0, mln_style.canonical_tile_id_make(4, 3, 2)},
		}
		testing.expect(t, height > 0)
		testing.expect_value(t, height, tile_ground_height(&ground, {4096, 10}))
		// Nothing drew above it.
		testing.expect_value(t, visibility, 0.5)
	}
	testing.expect(t, mln_plugin.frame_query_cx_push_point_feature(cx, {latitude = 3, longitude = 4}) == nil)
}

// A ground over a DEM of the world, whose heights rise east, and that drew
// nothing. Release it with `support.arc_release`.
host_elevation :: proc() -> ^Terrain_Elevation {
	elevation := terrain_elevation_of_drawn(
		make([dynamic]Drawn_Tile),
		dem_unpack_of(mln_style.Raster_Encoding_Terrarium{}),
		1.0,
		{},
		false,
	)
	texels := make([dynamic]u8, 0, 8 * 8 * 4)
	for i in 0 ..< 8 * 8 {
		append(&texels, 129 + u8(i % 8), 0, 0, 255)
	}
	image := mln_style.Bitmap_Image(mln_style.Premultiplied) {
		size = {8, 8},
		data = texels,
	}
	elevation.clearance[mln_style.canonical_tile_id_make(0, 0, 0)] = {
		mln_style.shared_premultiplied_image_create(image),
		4,
		1,
	}
	append(&elevation.clearance_zooms, 0)
	return elevation
}

// A plugin tests a feature against a query with its values at the view's zoom
// and the tile's, and a query of the frame without tiles.
@(test)
port__plugin__layer__a_hosted_plugin_answers_queries :: proc(t: ^testing.T) {
	testkit.begin(t)
	for globe in ([2]bool{false, true}) {
		answers_queries(t, globe)
	}
}

answers_queries :: proc(t: ^testing.T, globe: bool) {
	host: Host
	host_init(t, &host, globe)
	defer host_destroy(&host)
	elevation := host_elevation()
	defer support.arc_release(elevation)
	tile := Unwrapped_Tile_ID{0, mln_style.canonical_tile_id_make(4, 3, 2)}
	projector := tile_projector_make(host.log.view, tile)
	query, screen := QUERY, SCREEN
	region := Query_Region {
		geometry = query[:],
		screen = screen[:],
		ground = Tile_Ground{ground = elevation, tile = tile},
		view = host.log.view,
		projector = &projector,
		tile_id = host.bucket_parameters.tile_id,
		pixels_to_tile_units = 2.0,
	}
	source_layer, ok, err := tile_tile_data_layer(&host.tile_data, "pts")
	testing.expect(t, ok && err == nil)
	defer tile_layer_destroy(&source_layer)
	feature, feature_err := tile_layer_feature(&source_layer, 2)
	testing.expect(t, feature_err == nil)
	defer tile_data_feature_destroy(&feature)
	geometry, geometry_err := tile_data_feature_geometry(&feature)
	testing.expect(t, geometry_err == nil)
	state := mln_style.value_object_make()
	defer mln_style.sorted_map_destroy(&state)
	mln_style.sorted_map_insert(&state, strings.clone("hover"), mln_style.Feature_Value(true))

	answers := [3]mln_plugin.Hit{mln_plugin.Hit_Miss{}, mln_plugin.Hit_In_Place{}, 12.5}
	wants := [3]Hit{Hit_Miss{}, Hit_In_Place{}, 12.5}
	for answer, i in answers {
		host.log.answer = answer
		hit := dynamic_layer_instance_hit(
			host.hosted.instance,
			&host.hosted.values,
			&region,
			&feature.geometry_tile_feature,
			geometry,
			&state,
		)
		testing.expect_value(t, hit, wants[i])
	}
	testing.expect_value(t, host.log.hits, 3)

	hits := make([dynamic]Tile_Feature)
	defer {
		support.destroy_list(&hits, tile_feature_destroy)
	}
	for ground in ([2]^Terrain_Elevation{nil, elevation}) {
		host.log.elevation = ground
		frame_query := Dynamic_Frame_Query{&host.hosted.values, host.log.view, screen[:], ground}
		dynamic_layer_instance_hit_frame(host.hosted.instance, &frame_query, &hits)
	}
	testing.expect_value(t, host.log.queries, 2)
	if testing.expect_value(t, len(hits), 2) {
		point, is_point := hits[0].geometry.?.(geo_types.Point(f64))
		testing.expect(t, is_point && point == geo_types.point_make(f64(4), 3))
	}
}

host_instance_update :: proc(instance: ^Host_Instance, cx: ^mln_plugin.Update_Cx) {
	t := instance.log.t
	testing.expect_value(t, mln_plugin.evaluated_layer_id(mln_plugin.update_cx_evaluated(cx)), "l")
	testing.expect(t, testkit.maybe(mln_plugin.update_cx_source_max_zoom(cx)) == nil)
	testing.expect_value(t, mln_plugin.update_cx_tile_count(cx), 1)
	tile := mln_plugin.update_cx_tile(cx, 0)
	testing.expect(t, tile != nil && mln_plugin.tile_id(tile) == HOST_TILE)
	testing.expect(t, mln_plugin.update_cx_tile(cx, 1) == nil)
	testing.expect(t, mln_plugin.update_cx_pick_tiles(cx, {HOST_TILE}) == nil)
	testing.expect(t, mln_plugin.update_cx_pick_tiles(cx, {{}, {canonical_x = 1}}) != nil)
	testing.expect(t, mln_plugin.update_cx_set_elevation_bounds(cx, -1, 9) == nil)
}

host_instance_create_tile_resources :: proc(
	instance: ^Host_Instance,
	cx: ^mln_plugin.Tile_Cx,
	previous: ^Host_Tile,
) -> (
	resources: Maybe(Host_Tile),
	err: mln_plugin.Error,
) {
	t, seen_log := instance.log.t, instance.log
	testing.expect_value(t, mln_plugin.evaluated_layer_id(cx.evaluated), "l")
	testing.expect_value(t, cx.projection_variant, mln_plugin.Projection_Variant.Mercator_Standing)
	testing.expect_value(t, mln_plugin.frame_info(cx.frame).pixel_ratio, 2.0)
	testing.expect_value(t, mln_plugin.tile_id(cx.tile), HOST_TILE)
	of_tile := mln_plugin.tile_cx_resource(cx, 0)
	testing.expect(t, of_tile != nil && mln_plugin.loaded_resource_id(of_tile) == 70)
	mln_plugin.loaded_resource_destroy(of_tile)
	testing.expect(t, mln_plugin.tile_cx_resource(cx, 1) == nil)
	of_paint := mln_plugin.tile_cx_paint_resource(cx, 2)
	testing.expect(t, of_paint != nil && mln_plugin.loaded_resource_id(of_paint) == 71)
	mln_plugin.loaded_resource_destroy(of_paint)
	testing.expect(t, mln_plugin.tile_cx_paint_resource(cx, 0) == nil)
	res := cx.resources
	indexes := mln_plugin.resources_create_indexes(res, {0, 1, 0}) or_return
	mln_plugin.index_buffer_destroy(indexes)
	seen_log.previous = previous.number if previous != nil else 0
	if seen_log.fails {
		return nil, mln_plugin.error_native("no resources")
	}
	if seen_log.bare {
		return nil, nil
	}
	seen_log.made += 1
	return Host_Tile{seen_log, seen_log.made}, nil
}

ubo_equal :: proc(a, b: mln_plugin.Projection_Ubo) -> bool {
	return(
		a.matrix_ == b.matrix_ &&
		a.fallback_matrix == b.fallback_matrix &&
		a.tile_mercator_coords == b.tile_mercator_coords &&
		a.clipping_plane == b.clipping_plane &&
		a.translate == b.translate &&
		a.depth_offset == b.depth_offset \
	)
}

// What a plugin reads of the frame of `seen_log`.
host_check_frame :: proc(seen_log: ^Host_Log, frame: ^mln_plugin.Frame) {
	t, f, v := seen_log.t, seen_log.frame, seen_log.view
	info := mln_plugin.frame_info(frame)
	testing.expect_value(
		t,
		info,
		mln_plugin.Frame_Info {
			width = 60,
			height = 30,
			pixel_ratio = 2,
			pixel_scale = f.transform_params.pixel_scale,
			pixels_to_gl_units = {3, 4},
			camera_moving = true,
			terrain = false,
			composites_with_frame_depth = true,
			drape_lit = false,
			has_ground = true,
			time_point_ns = mln_style.instant_to_ns(time.Tick{1000}),
			placement_fade = 0.25,
		},
	)

	view := mln_plugin.frame_view(frame)
	seen := mln_plugin.view_info(view)
	testing.expect(t, seen.width == 64 && seen.height == 32 && seen.integer_zoom == 6)
	testing.expect(t, abs(seen.zoom - 6) < 1e-9 && !seen.is_globe && seen.world_wraps)
	testing.expect(t, abs(seen.angle_rad + math.to_radians(f64(30))) < 1e-9, "minus the clockwise bearing")
	testing.expectf(
		t,
		seen.pitch_rad == view_pitch(v) && seen.pitch_rad > 0 && seen.roll_rad == view_roll(v),
		"%v",
		seen,
	)
	testing.expect(t, abs(seen.center.latitude - 77) < 1e-9 && abs(seen.center.longitude + 100) < 1e-9)
	testing.expect_value(t, seen.fov_rad, view_fov(v))
	testing.expect_value(t, seen.camera_to_center_distance, view_camera_to_center_distance(v))
	testing.expect_value(t, mln_plugin.view_eye_world(view), ([3]f64)(view_eye_position(v)))

	// The world is a square of 1 or of the zoom's pixels: the engine's own.
	ll, _ := mln_style.lat_lng_make(20.0, 10.0)
	bad := mln_plugin.Lat_Lng{math.nan_f64(), 0}
	p := mln_style.world_mapping_world_from_lat_lng(view_world(v), &ll)
	x, y, err := mln_plugin.view_world_from_lat_lng(view, {20, 10})
	testing.expect(t, err == nil && x == p.x && y == p.y && x != y)
	_, _, err = mln_plugin.view_world_from_lat_lng(view, bad)
	testing.expect(t, err != nil)
	near: mln_plugin.Lat_Lng
	near, err = mln_plugin.view_lat_lng_near_center(view, {20, 350})
	testing.expect(t, err == nil)
	testing.expect_value(t, near, mln_plugin.Lat_Lng{20, -10})
	_, err = mln_plugin.view_lat_lng_near_center(view, bad)
	testing.expect(t, err != nil)
	meters := mln_plugin.view_ground_meters_per_world_unit_at(view, {20, 10})
	testing.expect(t, meters > 0 && meters == view_ground_meters_per_world_unit_at(v, &ll))
	testing.expect_value(t, mln_plugin.view_ground_meters_per_world_unit_at(view, bad), 0)
	center := view_center(v, .Unwrapped)
	testing.expect_value(
		t,
		mln_plugin.view_height_meters_per_world_unit(view),
		mln_style.world_mapping_height_meters_per_world_unit(view_world(v), &center),
	)
	copies: []i16
	copies, err = mln_plugin.view_world_copies(view)
	testing.expect(t, err == nil && slice.contains(copies, 0))
	delete(copies, context.allocator)

	// What takes a tile, and what an id that is no tile gives.
	no_tile := mln_plugin.Tile_Id {
		canonical_x = 1,
	}
	tile := Unwrapped_Tile_ID{0, mln_style.canonical_tile_id_make(4, 3, 2)}
	projector := tile_projector_make(v, tile)
	point: mln_plugin.Projected_Point
	point, err = mln_plugin.view_project_tile_point(view, mln_plugin.Draw_Tile_Id(HOST_TILE), 100, 200, 30)
	drawn := tile_projector_project_as_drawn(&projector, &{100, 200}, 30)
	testing.expect(t, err == nil && point.clip_x == drawn.point.x && point.clip_y == drawn.point.y)
	testing.expect(t, point.signed_distance_from_camera == drawn.signed_distance_from_camera && !point.occluded)
	_, err = mln_plugin.view_project_tile_point(view, mln_plugin.Draw_Tile_Id(no_tile), 100, 200, 30)
	testing.expect(t, err != nil)
	testing.expect_value(
		t,
		mln_plugin.view_map_aligned_scale_at(view, HOST_TILE, 100, 200),
		tile_projector_map_aligned_scale_at(&projector, &{100, 200}),
	)
	testing.expect_value(t, mln_plugin.view_map_aligned_scale_at(view, no_tile, 100, 200), 1)
	extrude := mln_plugin.view_globe_extrude_scale(view, HOST_TILE)
	testing.expect_value(t, extrude, globe_extrude_scale(v, tile))
	testing.expect_value(t, mln_plugin.view_globe_extrude_scale(view, no_tile), 0)
	moved: [2][2]f32
	for anchor, i in ([2]mln_plugin.Alignment{.Map, .Viewport}) {
		moved[i], err = mln_plugin.view_tile_unit_translation(view, HOST_TILE, {3, 5}, anchor)
		want := render_tile_tile_unit_translation(tile, {3, 5}, .Map if i == 0 else .Viewport, v)
		testing.expect(t, err == nil && moved[i] == want)
	}
	testing.expect(t, moved[0] != moved[1])
	_, err = mln_plugin.view_tile_unit_translation(view, no_tile, {3, 5}, .Map)
	testing.expect(t, err != nil)
	metric: Maybe(mln_plugin.Ground_Frame)
	metric, err = mln_plugin.view_tile_ground_frame(view, HOST_TILE, 100, 200)
	testing.expect(t, err == nil && metric.?.east.x > 0 && metric.?.north.y < 0)
	_, err = mln_plugin.view_tile_ground_frame(view, no_tile, 100, 200)
	testing.expect(t, err != nil)

	light := mln_plugin.frame_light(frame)
	testing.expect_value(t, light.anchor, mln_plugin.Light_Anchor.Viewport)
	testing.expect_value(t, light.intensity, 0.4)
	testing.expect_value(t, light.color, mln_plugin.Color{0, 1, 0, 1})
	position := mln_style.position_make({1.5, 210.0, 30.0})
	testing.expect_value(t, light.position, mln_style.position_cartesian(position))
	testing.expect_value(
		t,
		light.ambient,
		Maybe(mln_plugin.Ambient_Light)(mln_plugin.Ambient_Light{{1, 0, 0, 1}, 0.3}),
	)

	transform := mln_plugin.Tile_Transform {
		translate        = {3, 5},
		translate_anchor = .Viewport,
		matrix_          = .Near_Clipped,
		volume_depth     = true,
		depth_setback    = 0.5,
	}
	engines := Tile_Transform {
		translate = {3, 5},
		anchor    = .Viewport,
		matrix_   = .Near_Clipped,
	}
	ubo: mln_plugin.Projection_Ubo
	ubo, err = mln_plugin.frame_tile_projection(frame, mln_plugin.Draw_Tile_Id(HOST_TILE), transform)
	testing.expect(t, err == nil && ubo.matrix_ != {})
	testing.expect(t, ubo_equal(ubo, from_projection_ubo(tile_projection_ubo_with_depth(tile, f, engines, true, 0.5))))
	_, err = mln_plugin.frame_tile_projection(frame, mln_plugin.Draw_Tile_Id(no_tile), transform)
	testing.expect(t, err != nil)
	testing.expect_value(
		t,
		mln_plugin.frame_camera_relative_projection(frame, {100, 200, 3}, true),
		camera_relative_projection(f, {100, 200, 3}, true),
	)

	ground := frame_ground_tile(f.ground, tile)
	height := mln_plugin.frame_ground_height(frame, mln_plugin.Draw_Tile_Id(HOST_TILE), 4096, 10)
	testing.expect(t, height > 0 && height == tile_ground_height(&ground, {4096, 10}))
	testing.expect_value(t, mln_plugin.frame_ground_height(frame, mln_plugin.Draw_Tile_Id(no_tile), 4096, 10), 0)
	depth := mln_plugin.frame_ground_depth_texture(frame)
	inner, inner_err := downcast_texture(depth)
	testing.expect(t, depth != nil && inner_err == nil && store_shared_equal(inner, frame_ground_depth(f.ground)))
	mln_plugin.texture_destroy(depth)

	shadow, active := mln_plugin.frame_shadow(frame)
	testing.expect(t, active)
	params := shadow.params
	testing.expect_value(t, params, mln_plugin.Shadow_Params{1, 2, 3, 4, 5})
	receiver := shadow.frame_receiver
	testing.expect(t, receiver.flat_z == f.shadow.fit.frame_receiver.flat_z && receiver.flat_z != {})
	map_: ^mln_plugin.Texture
	map_, err = mln_plugin.frame_shadow_map(&shadow)
	inner, inner_err = downcast_texture(map_)
	testing.expect(t, err == nil && inner_err == nil && store_shared_equal(inner, &f.shadow.map_))
	mln_plugin.texture_destroy(map_)
	ubo, err = mln_plugin.frame_shadow_caster_projection(&shadow, mln_plugin.Draw_Tile_Id(HOST_TILE), transform)
	testing.expect(t, err == nil)
	testing.expect(t, ubo_equal(ubo, from_projection_ubo(frame_shadow_caster_projection(f.shadow, tile, engines))))
	_, err = mln_plugin.frame_shadow_caster_projection(&shadow, mln_plugin.Draw_Tile_Id(no_tile), transform)
	testing.expect(t, err != nil)
	of_tile: mln_plugin.Shadow_Tile_Receiver
	of_tile, err = mln_plugin.frame_shadow_tile_receiver(&shadow, mln_plugin.Draw_Tile_Id(HOST_TILE), transform)
	rx := frame_shadow_tile_receiver(f.shadow, tile, engines)
	testing.expect(t, err == nil && of_tile.flat == rx.flat && of_tile.globe == rx.globe)

	shapes := mln_plugin.frame_collision_shapes(frame)
	box, _ := mln_plugin.frame_collision_shapes_next(&shapes)
	circle, _ := mln_plugin.frame_collision_shapes_next(&shapes)
	_, more := mln_plugin.frame_collision_shapes_next(&shapes)
	testing.expect(t, !more && box.placed && !circle.placed)
	testing.expect(t, box.kind.(mln_plugin.Collision_Shape_Kind_Box) == {min = {1, 2}, max = {3, 4}})
	testing.expect(t, circle.kind.(mln_plugin.Collision_Shape_Kind_Circle) == {center = {5, 6}, radius = 7})
}

host_instance_prepare :: proc(
	instance: ^Host_Instance,
	cx: ^mln_plugin.Prepare_Cx(Host_Tile),
	draws: ^mln_plugin.Draws,
) {
	t, seen_log := instance.log.t, instance.log
	seen_log.prepares += 1
	evaluated := cx.evaluated
	testing.expect_value(t, mln_plugin.evaluated_layer_id(evaluated), "l")
	testing.expect_value(t, cx.projection_variant, mln_plugin.Projection_Variant.Mercator_Standing)
	frame := cx.frame
	host_check_frame(seen_log, frame)
	of_paint := mln_plugin.prepare_cx_paint_resource(cx, 2)
	testing.expect(t, of_paint != nil && mln_plugin.loaded_resource_id(of_paint) == 71)
	mln_plugin.loaded_resource_destroy(of_paint)
	testing.expect_value(
		t,
		mln_plugin.prepare_cx_destination_info(cx),
		mln_plugin.Shared_Target_Info{60, 30, .Unsigned_Byte},
	)
	picked := mln_plugin.prepare_cx_picked_tiles(cx)
	testing.expect(t, slice.equal(picked, []mln_plugin.Tile_Id{HOST_TILE}))
	delete(picked, context.allocator)

	// The tile.
	testing.expect_value(t, mln_plugin.prepare_cx_tile_count(cx), 1)
	testing.expect(t, mln_plugin.prepare_cx_tile(cx, 1) == nil)
	tile := mln_plugin.prepare_cx_tile(cx, 0)
	if !testing.expect(t, tile != nil) {
		return
	}
	testing.expect_value(t, mln_plugin.tile_id(tile), HOST_TILE)
	copy_ := HOST_TILE
	copy_.wrap = 1
	testing.expect_value(t, mln_plugin.tile_draw_id(tile), mln_plugin.Draw_Tile_Id(copy_))
	testing.expect_value(t, mln_plugin.tile_render_passes(tile), mln_plugin.Render_Passes{.Translucent})
	testing.expect(t, mln_plugin.tile_has_data_for_pass(tile, .Translucent))
	testing.expect(t, !mln_plugin.tile_has_data_for_pass(tile, .Opaque))
	testing.expect_value(t, mln_plugin.tile_placement_version(tile), 6)
	states := mln_plugin.tile_placement_states(tile)
	testing.expect(t, slice.equal(states, []mln_plugin.Placement_Item_State{{0.5, true}, {0.25, false}}))
	testing.expect(t, testkit.maybe(mln_plugin.tile_raster_info(tile)) == nil)
	geometry := mln_plugin.tile_geometry(tile)
	testing.expect(t, geometry != nil && mln_plugin.tile_geometry_vertex_stream_count(geometry) == 1)
	stream, index_stream_ := mln_plugin.Vertex_Stream_Id(0), mln_plugin.Index_Stream_Id(0)
	testing.expect(t, mln_plugin.tile_geometry_vertices(tile, mln_plugin.Vertex_Stream_Id(1)) == nil)
	testing.expect(t, mln_plugin.tile_geometry_indexes(tile, mln_plugin.Index_Stream_Id(1)) == nil)
	vertices := mln_plugin.tile_geometry_vertices(tile, stream)
	defer mln_plugin.vertex_buffer_destroy(vertices)
	indexes := mln_plugin.tile_geometry_indexes(tile, index_stream_)
	defer mln_plugin.index_buffer_destroy(indexes)
	testing.expect(t, vertices != nil && indexes != nil)
	testing.expect(t, mln_plugin.tile_geometry_binder_interpolation_factor(geometry, "l", 0, 2) >= 0)
	testing.expect_value(t, mln_plugin.tile_geometry_binder_interpolation_factor(geometry, "m", 0, 2), 0)

	// A mesh of its geometry and its paint, standing on the ground.
	res := mln_plugin.prepare_cx_resources(cx)
	paint := mln_plugin.tile_paint_attributes(tile, res, evaluated)
	defer mln_plugin.paint_attributes_destroy(paint)
	if !testing.expect(t, paint != nil) {
		return
	}
	bound, bound_err := downcast_paint_attributes(paint)
	testing.expect(t, bound_err == nil && bound.vertices != nil)
	again := mln_plugin.tile_paint_attributes(tile, res, evaluated)
	bound_again, _ := downcast_paint_attributes(again)
	testing.expect(
		t,
		bound_again.vertices.?.buffer == bound.vertices.?.buffer,
		"the tile uploads the vertices that read feature state once",
	)
	mln_plugin.paint_attributes_destroy(again)
	by_ref := engine_ref_evaluated_layer_make(
		container_of(cx.ro, Engine_Prepare_Cx_Ro, "prepare_cx_read_backend").tiles[0].inner.data.(Dynamic_Tile_Data_Geometry).layer,
	)
	unowned := &by_ref.evaluated_layer_backend
	testing.expect(t, mln_plugin.tile_paint_attributes(tile, res, unowned) == nil)

	attributes := [1]mln_plugin.Vertex_Attribute{{name = "pos", format = .Short2, offset = 0}}
	bindings := [1]mln_plugin.Vertex_Binding{{buffer = vertices, stride = 4, attributes = attributes[:]}}
	ranges := [1]mln_plugin.Draw_Range{{index_count = 3, instance_count = 1}}
	desc := mln_plugin.Mesh_Desc {
		program          = seen_log.program,
		vertex_bindings  = bindings[:],
		vertex_count     = 2,
		indexes          = indexes,
		ranges           = ranges[:],
		paint_attributes = paint,
	}
	mesh, mesh_err := mln_plugin.resources_create_mesh(res, &desc)
	defer mln_plugin.mesh_destroy(mesh)
	testing.expectf(t, mesh_err == nil, "%s", error_message(mesh_err))
	if mesh_err != nil {
		return
	}
	engine_mesh_, _ := downcast_mesh(mesh)
	engine_program_, _ := downcast_program(seen_log.program)
	resources := container_of(res, Engine_Resources, "resources_backend").inner
	context_ := resources.context_
	// The constant paint value is a uniform's.
	key := resources_shader_key(resources, engine_program_, bound.uniforms, .Mercator)
	defer mln_gfx.shader_key_destroy(&key)
	testing.expect(t, bound.uniforms.len == 1)
	testing.expect(t, mln_gfx.shader_key_equal(&draw_context_mesh(context_, engine_mesh_).shader, &key))
	reads :: proc(context_: ^Draw_Context, mesh: ^Objects_Mesh, name: string) -> bool {
		return(
			testkit.maybe(
				vertex_attribute_array_slot_of(objects_mesh_change_vertex_attributes(mesh, context_), name),
			) !=
			nil \
		)
	}
	testing.expect(t, reads(context_, engine_mesh_, "pos") && reads(context_, engine_mesh_, "a_on"))
	testing.expect(t, !reads(context_, engine_mesh_, "a_height"))
	desc.paint_attributes = nil
	plain, plain_err := mln_plugin.resources_create_mesh(res, &desc)
	defer mln_plugin.mesh_destroy(plain)
	plain_, _ := downcast_mesh(plain)
	testing.expect(t, plain_err == nil && !reads(context_, plain_, "a_on"))
	testing.expect(t, res->mesh_set_paint(plain, paint) == nil)
	testing.expect(t, reads(context_, plain_, "a_on"))
	desc.paint_attributes = paint
	heights, heights_err := mln_plugin.resources_create_ground_heights(res)
	defer mln_plugin.ground_heights_destroy(heights)
	testing.expect(t, heights_err == nil)
	centers := [2][2]i16{{10, 20}, {4096, 40}}
	err := res->apply_ground_heights(heights, mesh, frame, HOST_TILE, "nope", centers[:])
	testing.expect(t, err != nil)
	err = res->apply_ground_heights(heights, mesh, frame, {canonical_x = 1}, "a_height", centers[:])
	testing.expect(t, err != nil && !reads(context_, engine_mesh_, "a_height"))
	err = res->apply_ground_heights(heights, mesh, frame, HOST_TILE, "a_height", centers[:])
	testing.expect(t, err == nil && reads(context_, engine_mesh_, "a_height"))
	standing, _ := downcast_ground_heights(heights)
	unwrapped := Unwrapped_Tile_ID{0, mln_style.canonical_tile_id_make(4, 3, 2)}
	testing.expect(t, ground_heights_is_valid_for(standing, seen_log.frame.ground, unwrapped))
	testing.expect(t, res->apply_ground_heights(heights, mesh, frame, HOST_TILE, "a_height", centers[:]) == nil)

	// A draw of instances reads the paint for each instance.
	desc.vertex_bindings, desc.instance_bindings = nil, bindings[:]
	instanced, instanced_err := mln_plugin.resources_create_mesh(res, &desc)
	defer mln_plugin.mesh_destroy(instanced)
	testing.expectf(t, instanced_err == nil, "%s", error_message(instanced_err))
	if instanced_mesh, downcast_err := downcast_mesh(instanced); downcast_err == nil {
		testing.expect(t, !reads(context_, instanced_mesh, "a_on"))
		of_instances, has_instances := &draw_context_mesh(context_, instanced_mesh).instance_attributes.?
		testing.expect(t, has_instances && testkit.maybe(vertex_attribute_array_slot_of(of_instances, "a_on")) != nil)
	}

	// The layer's values of its tiles.
	held, held_err := mln_plugin.prepare_cx_tile_resources(cx, HOST_TILE)
	testing.expect(t, held_err == nil && held != nil && held.number == 2)
	held, _, held_err = mln_plugin.prepare_cx_tile_resources_and_allocator(cx, HOST_TILE)
	testing.expect(t, held_err == nil && held != nil && held.number == 2)
	for other in ([2]mln_plugin.Tile_Id{{}, {canonical_x = 1}}) {
		held, held_err = mln_plugin.prepare_cx_tile_resources(cx, other)
		testing.expect(t, held_err == nil && held == nil)
		testing.expect_value(t, mln_plugin.prepare_cx_take_tile_changes(cx, other), mln_plugin.Tile_Changes{})
	}
	changes := mln_plugin.prepare_cx_take_tile_changes(cx, HOST_TILE)
	testing.expect_value(t, changes, mln_plugin.Tile_Changes{.Paint, .Sort})
	testing.expect_value(t, mln_plugin.prepare_cx_take_tile_changes(cx, HOST_TILE), mln_plugin.Tile_Changes{})

	// The style's images, and the frame's shared targets.
	testing.expect_value(t, mln_plugin.prepare_cx_style_image_version(cx), 7)
	testing.expect_value(
		t,
		testkit.maybe(mln_plugin.prepare_cx_style_image_info(cx, "icon")),
		Maybe(mln_plugin.Style_Image_Info)(mln_plugin.Style_Image_Info{2, 3, 1.5, false}),
	)
	testing.expect(t, testkit.maybe(mln_plugin.prepare_cx_style_image_info(cx, "none")) == nil)
	testing.expect_value(t, len(mln_plugin.prepare_cx_style_image_pixels(cx, "icon")), 2 * 3 * 4)
	testing.expect(t, mln_plugin.prepare_cx_style_image_pixels(cx, "none") == nil)
	testing.expect(t, mln_plugin.prepare_cx_style_image_texture(cx, "none") == nil)
	image := mln_plugin.prepare_cx_style_image_texture(cx, "icon")
	testing.expect(t, image != nil)
	mln_plugin.texture_destroy(image)
	testing.expect_value(
		t,
		testkit.maybe(mln_plugin.prepare_cx_shared_target_info(cx, "glow")),
		Maybe(mln_plugin.Shared_Target_Info)(mln_plugin.Shared_Target_Info{4, 5, .Half_Float}),
	)
	testing.expect(t, testkit.maybe(mln_plugin.prepare_cx_shared_target_info(cx, "none")) == nil)
	glow := mln_plugin.prepare_cx_read_shared_target(cx, "glow")
	testing.expect(t, glow != nil)
	mln_plugin.texture_destroy(glow)

	evaluation := container_of(cx.rw, Engine_Prepare_Cx_Rw, "prepare_cx_backend").evaluation
	mln_plugin.prepare_cx_request_repaint_after_ns(cx, max(u64))
	testing.expect_value(t, evaluation.repaint, Repaint(Repaint_At{max(i64)}))
	mln_plugin.prepare_cx_request_repaint_after_ns(cx, 30)
	mln_plugin.prepare_cx_request_repaint_after_ns(cx, 50)
	testing.expect_value(t, evaluation.repaint, Repaint(Repaint_At{1030}))
	mln_plugin.prepare_cx_request_repaint_after_ns(cx, 0)
	testing.expect_value(t, evaluation.repaint, Repaint(Repaint_Now{}))
	evaluation.repaint = Repaint_Idle{}
	mln_plugin.prepare_cx_request_repaint(cx)
	testing.expect_value(t, evaluation.repaint, Repaint(Repaint_Now{}))

	main := mln_plugin.draws_main(draws)
	testing.expect(t, mln_plugin.draw_group_push(main, mesh, {}, nil) == nil)
	shadow := mln_plugin.draws_shadow(draws)
	testing.expect(t, mln_plugin.draw_group_set_composite(shadow, {0.5, .Multiply, true}) == nil)
}

// A plugin sees each part of the frame, of its tiles and of its own values
// through the host's contexts, and what it answers reaches the engine.
@(test)
port__plugin__layer__a_hosted_plugin_prepares_a_frame :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, host_frame)
}

host_frame :: proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
	host: Host
	host_init(t, &host)
	defer host_destroy(&host)
	res := Resources {
		gpu      = gpu,
		context_ = context_,
	}
	values, instance := &host.hosted.values, host.hosted.instance

	// `evaluate` at a time, and in a still mode.
	for now in ([2]Maybe(time.Tick){nil, time.Tick{1000}}) {
		evaluation_parameters := mln_style.property_evaluation_parameters_make(2.0)
		evaluation_parameters.now = now
		evaluate_cx := Dynamic_Evaluate_Cx{values, &evaluation_parameters, values.evaluated}
		evaluation := dynamic_layer_instance_evaluate(instance, &evaluate_cx)
		testing.expect(t, evaluation.draws && !evaluation.opaque)
		want := Repaint(Repaint_Idle{}) if now == nil else Repaint(Repaint_At{1050})
		testing.expect_value(t, evaluation.repaint, want)
	}

	// The tile, with the files that it and the layer's paint name.
	built := host_build(t, &host)
	defer built_destroy(&built)
	bucket := host_bucket(&built)
	bucket_geometry := bucket_geometry_default()
	defer bucket_geometry_destroy(&bucket_geometry)
	upload := upload_geometry(&bucket_geometry, &res)
	dynamic_bucket_upload(bucket, &upload)
	file :: proc(id: u64) -> ^Layer_Resource {
		resource := support.arc_create(layer_resource_make({}, 0, strings.clone("https://a")), layer_resource_destroy)
		resource.state = Resource_State_Loaded {
			id     = id,
			value  = support.arc_create(Decoded_Resource{}, decoded_resource_destroy),
			layout = support.arc_create(Layout_Resource{id = id}, layout_resource_destroy),
		}
		return resource
	}
	append(&bucket.held, file(70))
	paint_resources: Paint_Resources
	defer paint_resources_destroy(&paint_resources)
	append(&paint_resources.slots, 2)
	append(&paint_resources.paint_held, file(71))
	tile_id := host.bucket_parameters.tile_id
	render_tile := render_tile_of_tile_id(overscaled_tile_id_to_unwrapped(tile_id), tile_id, false)
	defer render_tile_destroy(&render_tile)
	placed := [2]Dynamic_Placement_State{{0.5, true}, {0.25, false}}
	tiles := [1]Dynamic_Frame_Tile {
		{
			tile = &render_tile,
			wrap = 1,
			data = Dynamic_Tile_Data_Geometry {
				bucket = bucket,
				geometry = &bucket_geometry,
				layer = values.evaluated,
				render_passes = {.Translucent},
			},
			placement_version = 6,
			placement_states = placed[:],
		},
	}

	picked: [dynamic]Overscaled_Tile_ID
	defer delete(picked)
	bounds: [2]f32
	update_parameters: Layer_Update_Parameters
	update_cx := Dynamic_Update_Cx{values, &update_parameters, &picked, true, &bounds}
	dynamic_layer_instance_update(instance, &update_cx, tiles[:])
	testing.expect(t, slice.equal(picked[:], []Overscaled_Tile_ID{tile_id}))
	testing.expect_value(t, bounds, [2]f32{-1, 9})

	// The frame.
	render_frame := render_frame_make(host.log.view, true, nil)
	defer render_frame_destroy(&render_frame)
	light := &render_frame.light
	light.anchor, light.position = .Viewport, mln_style.position_make({1.5, 210.0, 30.0})
	light.color, light.intensity = mln_style.color_rgba(0, 1, 0, 1), 0.4
	light.ambient_color, light.ambient_intensity = mln_style.color_rgba(1, 0, 0, 1), 0.3
	sampler := to_sampler(mln_plugin.SAMPLER_STATE_DEFAULT)
	ground := support.arc_create(
		Frame_Ground{elevation = host_elevation(), depth = resources_texture(&res, .Rgba8_Unorm, sampler)},
		frame_ground_destroy,
	)
	defer support.arc_release(ground)
	identity := linalg.MATRIX4F64_IDENTITY
	shadow := support.arc_create(
		Frame_Shadow {
			map_ = resources_texture(&res, .Rgba8_Unorm, sampler),
			fit = {
				params = {1, 2, 3, 4, 5},
				frame_receiver = {flat_z = 7},
				flat_caster_matrix = identity,
				flat_receiver_matrix = identity,
				globe_caster_matrix = identity,
				globe_receiver_matrix = identity,
			},
			view = view_clone(host.log.view),
		},
		frame_shadow_destroy,
	)
	defer support.arc_release(shadow)
	shapes := [2]Tested_Shape {
		{Grid_Aabb{min = {1, 2}, max = {3, 4}}, true},
		{Shape_Circle{center = {5, 6}, radius = 7}, false},
	}
	frame := Layer_Frame {
		view                        = host.log.view,
		transform_params            = &render_frame.transform,
		camera_moving               = true,
		light                       = &render_frame.light,
		pixel_ratio                 = 2.0,
		renderable_size             = {60, 30},
		pixels_to_gl_units          = {3, 4},
		composites_with_frame_depth = true,
		ground                      = ground,
		shadow                      = shadow,
		time_point                  = time.Tick{1000},
		placement_fade              = 0.25,
		collision_shapes            = shapes[:],
		clip_depth                  = .Negative_One_To_One, // `volume_depth` matters only here.
	}
	host.log.frame = &frame
	base := &host.hosted.base
	base.projection_variant = .Terrain

	// The tile's value, which takes the one before; none with an error.
	logs := log_capture_make()
	defer log_capture_destroy(&logs)
	context.logger = logs.logger
	tile_cx := Dynamic_Tile_Cx{base, values, res, &frame, &paint_resources}
	held := dynamic_layer_instance_tile(instance, &tile_cx, &tiles[0], {})
	testing.expect(t, held.ptr != nil && host.log.made == 1 && host.log.previous == 0)
	host.log.bare = true
	held = dynamic_layer_instance_tile(instance, &tile_cx, &tiles[0], held)
	testing.expect(t, held.ptr == nil && host.log.previous == 1 && host.log.dropped[2] == 1)
	host.log.bare, host.log.fails = false, true
	held = dynamic_layer_instance_tile(instance, &tile_cx, &tiles[0], held)
	testing.expect(t, held.ptr == nil && host.log.previous == 0)
	host.log.fails = false
	failed := log_capture_count(
		&logs,
		.Error,
		LOG_TARGET_RENDER,
		"plugin layer create_tile_resources failed error=NativeError: no resources",
	)
	testing.expect_value(t, failed, 1)
	held = dynamic_layer_instance_tile(instance, &tile_cx, &tiles[0], {})
	tile_map_set_tiles(&host.hosted.tiles, {tile_id})
	entry, entered := tile_map_entry(&host.hosted.tiles, tile_id)
	testing.expect(t, entered)
	entry.value^ = held
	entry.state.changes = {
		paint = true,
		sort  = true,
	}

	program_attributes := [?]mln_plugin.Attribute_Desc {
		{name = "pos", format = .Short2},
		{name = "a_height", format = .Float},
		{name = "a_width", format = .Float2},
		{name = "a_on", format = .Float},
		{name = "a_halo", format = .Float},
	}
	program_properties := [?]string{"a_width", "a_on", "a_halo"}
	program_desc := mln_plugin.Program_Desc {
		name = "port_host_program",
		attributes = program_attributes[:],
		properties = program_properties[:],
		msl = mln_plugin.Msl_Source{vertex_main_function = "vs", fragment_main_function = "fs", source = "kernel"},
	}
	program, program_err := create_program(&program_desc)
	defer mln_plugin.program_destroy(program)
	testing.expectf(t, program_err == nil, "%s", error_message(program_err))
	host.log.program = program

	images := image_store_default()
	defer image_store_destroy(&images)
	pixels := mln_style.bitmap_image_make(mln_style.Premultiplied, {2, 3})
	image, image_err := mln_style.style_image_make(strings.clone("icon"), pixels, 1.5, false, {}, {}, nil, nil, nil)
	testing.expect(t, image_err == nil)
	image_store_add_image(&images, support.arc_create(image, mln_style.style_image_destroy))
	targets := shared_targets_default()
	defer shared_targets_destroy(&targets)
	glow := mln_gfx.Size{4, 5}
	append(
		&targets.targets,
		Shared_Target_Entry {
			name = support.shared_string_create("glow"),
			kind = .Half_Float,
			size = glow,
			target = target_make(context_, glow, .Half_Float, mln_gfx.RGBA_TRANSPARENT),
		},
	)
	targets.active = true
	shared_targets_begin_layer(&targets, 0, nil)
	draws := draws_default()
	defer draws_destroy(&draws)
	prepare_cx := Dynamic_Prepare_Cx {
		base                = base,
		values              = values,
		tiles               = &host.hosted.tiles,
		picked              = picked[:],
		res                 = res,
		frame               = &frame,
		images              = &images,
		targets             = &targets,
		paint_resources     = &paint_resources,
		style_image_version = 7,
	}
	dynamic_layer_instance_prepare(instance, &prepare_cx, tiles[:], &draws)
	testing.expect_value(t, host.log.prepares, 1)
	testing.expect(t, draws.main.composite == nil)
	testing.expect_value(
		t,
		draws_shadow(&draws).composite,
		Maybe(Composite)(Composite{opacity = 0.5, blend = to_layer_blend(.Multiply), frame_depth = true}),
	)
}

// A raster tile lends its texels by the hash of its image's id, and no
// geometry.
@(test)
port__plugin__layer__frame__a_raster_tile_lends_its_texels :: proc(t: ^testing.T) {
	testkit.begin(t)
	image := mln_style.bitmap_image_make(mln_style.Premultiplied, {2, 3})
	contents := raster_contents_make(mln_style.shared_premultiplied_image_create(image))
	defer raster_contents_destroy(&contents)
	contents.id = 1
	tile := engine_tile_make({data = Raster_Tile(&contents)})
	defer engine_tile_destroy(&tile)
	lent := &tile.tile_backend
	info, ok := mln_plugin.tile_raster_info(lent)
	testing.expect(t, ok && info.width == 2 && info.height == 3 && len(info.pixels) == 24)
	// SipHash-1-3, with a zero key, of the 8 bytes of the id.
	testing.expect_value(t, info.image_id, u64(2206609067086327257))
	testing.expect(t, mln_plugin.tile_geometry(lent) == nil)
	testing.expect(t, mln_plugin.tile_geometry_vertices(lent, mln_plugin.Vertex_Stream_Id(0)) == nil)
	testing.expect(t, mln_plugin.tile_geometry_indexes(lent, mln_plugin.Index_Stream_Id(0)) == nil)
	testing.expect(t, mln_plugin.tile_resource(lent, 0) == nil)
	testing.expect_value(t, len(mln_plugin.tile_placement_states(lent)), 0)
}
