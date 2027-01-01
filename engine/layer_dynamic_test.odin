#+test
#+private file
package mln_engine

import "base:runtime"
import "core:math"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import mln_wire "mln:wire"

Stub_Feature :: struct {
	geometry_tile_feature: mln_style.Geometry_Tile_Feature,
	id:                    mln_style.Identifier, // Owned.
	props:                 mln_style.Property_Map, // Owned.
}

stub_feature_destroy :: proc(self: ^Stub_Feature) {
	mln_style.identifier_destroy(&self.id)
	mln_style.sorted_map_destroy(&self.props)
	self^ = {}
}

@(rodata)
stub_feature_vtable := mln_style.Geometry_Tile_Feature_VTable {
	feature_type = stub_feature_feature_type,
	value_ref    = stub_feature_value_ref,
	properties   = stub_feature_properties,
	id           = stub_feature_id,
}

stub_feature_feature_type :: proc(f: ^mln_style.Geometry_Tile_Feature) -> mln_style.Feature_Type {
	return .Point
}

stub_feature_value_ref :: proc(
	f: ^mln_style.Geometry_Tile_Feature,
	key: string,
) -> (
	value: mln_style.Value_Ref,
	ok: bool,
) {
	self := container_of(f, Stub_Feature, "geometry_tile_feature")
	found := mln_style.sorted_map_get(&self.props, key) or_return
	return mln_style.value_ref_from_value(found), true
}

stub_feature_properties :: proc(f: ^mln_style.Geometry_Tile_Feature) -> ^mln_style.Property_Map {
	return &container_of(f, Stub_Feature, "geometry_tile_feature").props
}

stub_feature_id :: proc(f: ^mln_style.Geometry_Tile_Feature, allocator: runtime.Allocator) -> mln_style.Identifier {
	return mln_style.identifier_clone(&container_of(f, Stub_Feature, "geometry_tile_feature").id, allocator)
}

// An entry of `value_object`.
Object_Entry :: struct {
	key:   string,
	value: mln_style.Feature_Value,
}

// A map of `entries`: a feature's properties or state, or a global state.
// Copies the keys and takes ownership of the values. Free it with
// `mln_style.sorted_map_destroy`.
value_object :: proc(entries: []Object_Entry) -> mln_style.Property_Map {
	object := mln_style.sorted_map_make(string, mln_style.Feature_Value, proc(key: ^string) {
		delete(key^)
	}, proc(value: ^mln_style.Feature_Value) {
		mln_style.feature_value_destroy(value)
	})
	for entry in entries {
		mln_style.sorted_map_insert(&object, strings.clone(entry.key), entry.value)
	}
	return object
}

property_map_clone :: proc(object: ^mln_style.Property_Map) -> mln_style.Property_Map {
	return mln_style.sorted_map_clone(object, proc(key: ^string, allocator: runtime.Allocator) -> string {
		return strings.clone(key^, allocator)
	}, proc(value: ^mln_style.Feature_Value, allocator: runtime.Allocator) -> mln_style.Feature_Value {
		return mln_style.feature_value_clone(value, allocator)
	})
}

// The states of one feature, `id`: `state`, whose ownership it takes.
feature_states :: proc(id: string, state: mln_style.Feature_State) -> Feature_States {
	states := make(Feature_States)
	states[strings.clone(id)] = state
	return states
}

feature_states_destroy_all :: proc(states: ^Feature_States) {
	for id, &state in states {
		delete(id)
		mln_style.sorted_map_destroy(&state)
	}
	delete(states^)
	states^ = nil
}

// The style half of a geometry layer type `name`. Takes ownership of
// `properties`' names and defaults. Release the result with
// `support.arc_release`.
style_type_of :: proc(
	t: ^testing.T,
	name: string,
	properties: []mln_style.Dynamic_Property_Desc,
) -> ^mln_style.Dynamic_Style_Layer_Type {
	style_type, err := mln_style.dynamic_style_layer_type_create(
		mln_style.Dynamic_Layer_Desc {
			info = mln_style.Layer_Type_Info{name = name, source = .Geometry, from_json = true},
			properties = slice.clone_to_dynamic(properties),
			reports_content_elevation = false,
		},
	)
	if err != nil {
		testing.fail_now(t, "DynamicStyleLayerType::new failed")
	}
	return style_type
}

binder_style_type :: proc(t: ^testing.T) -> ^mln_style.Dynamic_Style_Layer_Type {
	return style_type_of(
		t,
		"test:binder",
		{
			{
				name = strings.clone("radius"),
				scope = .Paint,
				data_driven = true,
				default = f32(5.0),
				attribute = "a_radius",
				paint_lays_out = false,
				resource = nil,
				transitions = true,
			},
			{
				name = strings.clone("tint"),
				scope = .Paint,
				data_driven = true,
				default = mln_style.COLOR_WHITE,
				attribute = "a_tint",
				paint_lays_out = false,
				resource = nil,
				transitions = true,
			},
			{
				name = strings.clone("opacity"),
				scope = .Paint,
				data_driven = false,
				default = f32(1.0),
				attribute = nil,
				paint_lays_out = false,
				resource = nil,
				transitions = true,
			},
		},
	)
}

// A registry of `style_type` and the built-in functions. Release it with
// `support.arc_release`.
style_registry_with :: proc(style_type: ^mln_style.Dynamic_Style_Layer_Type) -> ^mln_style.Style_Registry {
	types := [1]^mln_style.Erased_Style_Layer_Type {
		mln_style.erased_style_layer_type_retain(&style_type.erased_style_layer_type),
	}
	return support.arc_create(
		mln_style.style_registry_make(mln_style.functions_with_builtins(), types[:], {}, {}, {}),
		mln_style.style_registry_destroy,
	)
}

// The style of `json_`; fails the test if it doesn't parse. Free it with
// `mln_style.style_destroy`.
expect_style_from_json :: proc(t: ^testing.T, registry: ^mln_style.Style_Registry, json_: string) -> mln_style.Style {
	parsed, err := mln_style.style_from_json(registry, json_)
	if err != nil {
		testing.fail_now(t, err.message)
	}
	return parsed
}

// The dynamic layer `id` of the style. A strong reference; release it with
// `support.arc_release`.
recover_layer :: proc(t: ^testing.T, from: ^mln_style.Style, id: string) -> ^mln_style.Dynamic_Layer_Style {
	found := mln_style.style_layer(from, id)
	if found == nil {
		testing.fail_now(t, "no such layer")
	}
	dyn_style := mln_style.dynamic_layer_style_recover(found.style)
	if dyn_style == nil {
		testing.fail_now(t, "not a dynamic layer")
	}
	return dyn_style
}

// The paint values of `dyn_style`, untransitioned, evaluated at zoom 4 against
// the type's defaults. Free it with
// `mln_style.dynamic_evaluated_paint_destroy`.
evaluate_at_zoom_4 :: proc(
	style_type: ^mln_style.Dynamic_Style_Layer_Type,
	dyn_style: ^mln_style.Dynamic_Layer_Style,
) -> mln_style.Dynamic_Evaluated_Paint {
	uneval := mln_style.dynamic_layer_style_untransitioned_paint(dyn_style)
	defer mln_style.dynamic_transitioning_paint_destroy(&uneval)
	default_eval := mln_style.dynamic_style_layer_type_default_evaluated_paint(style_type)
	defer mln_style.dynamic_evaluated_paint_destroy(&default_eval)
	parameters := mln_style.property_evaluation_parameters_make(4.0)
	defer mln_style.property_evaluation_parameters_destroy(&parameters)
	return mln_style.dynamic_transitioning_paint_evaluate_with_previous(
		&uneval,
		style_type,
		&parameters,
		&default_eval,
	)
}

// A tile's data of a point at (0, 0) with `props`, whose ownership it takes,
// and the id `id`. Free it with `tile_tile_data_destroy`.
point_tile_data :: proc(props: mln_style.Property_Map, id: u64) -> Tile_Tile_Data {
	geo_feature := Geo_Json_Feature {
		geometry   = geo_types.Geometry(i16)(geo_types.point_make(i16(0), 0)),
		properties = mln_style.shared_property_map_create(props),
		id         = id,
		destroy_p  = mln_style.shared_property_map_release,
	}
	return Tile_Tile_Data(shared_geo_json_features_create(slice.clone_to_dynamic([]Geo_Json_Feature{geo_feature})))
}

// The layer "pts". Free it with `tile_layer_destroy`.
points_layer :: proc(t: ^testing.T, data: ^Tile_Tile_Data) -> Tile_Layer {
	points, ok, err := tile_tile_data_layer(data, "pts")
	if err != nil || !ok {
		testing.fail_now(t, "no layer pts")
	}
	return points
}

// What `w` wrote; fails the test if the writer did. Free the bytes with
// `delete`.
expect_finish :: proc(t: ^testing.T, w: mln_wire.Writer) -> []u8 {
	bytes_, err := mln_wire.writer_finish(w)
	if message, failed := err.?; failed {
		testing.fail_now(t, message)
	}
	return bytes_[:]
}

@(test)
layer__dynamic__tests__dynamic_paint_binders_populate_paint_feature_state_and_wire_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	style_type := binder_style_type(t)
	defer support.arc_release(style_type)
	registry_ := style_registry_with(style_type)
	defer support.arc_release(registry_)
	parsed := expect_style_from_json(
		t,
		registry_,
		`{
                "version": 8,
                "sources": {},
                "layers": [{
                    "id": "b",
                    "type": "test:binder",
                    "source": "s",
                    "paint": {
                        "radius": ["case", ["boolean", ["feature-state", "active"], false], 20, ["get", "r"]],
                        "tint": "#ff0000"
                    }
                }]
            }`,
	)
	defer mln_style.style_destroy(&parsed)
	dyn_style := recover_layer(t, &parsed, "b")
	defer support.arc_release(dyn_style)
	evaluated := evaluate_at_zoom_4(style_type, dyn_style)
	defer mln_style.dynamic_evaluated_paint_destroy(&evaluated)

	binders := dynamic_paint_binders_make_for_type(style_type, &evaluated, 4.0)
	defer dynamic_paint_binders_destroy(&binders)
	testing.expect(t, dynamic_paint_binders_depends_on_feature_state(&binders))
	testing.expect_value(t, dynamic_paint_binders_interpolation_factor(&binders, 0, 4.0), 0.0)

	props := value_object({{"r", f64(12.0)}})
	defer mln_style.sorted_map_destroy(&props)
	feature := Stub_Feature {
		geometry_tile_feature = {vtable = &stub_feature_vtable},
		id = u64(7),
		props = property_map_clone(&props),
	}
	defer stub_feature_destroy(&feature)
	canonical := mln_style.canonical_tile_id_make(4, 0, 0)
	world := mln_style.style_world(&parsed)
	defer mln_style.world_mapping_destroy(&world)
	positions: Image_Positions
	no_section: mln_style.Expression_Value = mln_style.Expression_Value_Null{}
	dynamic_paint_binders_populate(
		&binders,
		&Populate_Context {
			feature = &feature.geometry_tile_feature,
			length = 3,
			index = 0,
			pattern_positions = &positions,
			pattern_dependencies = nil,
			canonical = &canonical,
			world = &world,
			formatted_section = &no_section,
		},
	)
	testing.expect_value(t, dynamic_paint_binders_statistics_max_f32(&binders, 0), Maybe(f32)(12.0))

	// Feature state update rewrites the vertex buffer for feature id 7.
	tile_data := point_tile_data(props, 7)
	props = {}
	defer tile_tile_data_destroy(&tile_data)
	tile_layer := points_layer(t, &tile_data)
	defer tile_layer_destroy(&tile_layer)
	states := feature_states("7", value_object({{"active", true}}))
	defer feature_states_destroy_all(&states)
	dynamic_paint_binders_feature_state(&binders, &states, &tile_layer)
	testing.expect_value(t, dynamic_paint_binders_statistics_max_f32(&binders, 0), Maybe(f32)(20.0))

	// Wire roundtrip of Dynamic_Paint_Binders and Dynamic_Bucket.
	layers := make([dynamic]Layer_Binders_Layer(Dynamic_Paint_Binders))
	append(&layers, Layer_Binders_Layer(Dynamic_Paint_Binders){id = strings.clone("b"), binders = binders})
	binders = {}
	bucket := dynamic_bucket_default()
	defer dynamic_bucket_destroy(&bucket)
	layer_binders_destroy(&bucket.binders)
	bucket.binders = Layer_Binders(Dynamic_Paint_Binders) {
		layers    = layers,
		destroy_p = dynamic_paint_binders_destroy,
	}
	append(&bucket.ranges, draw_range_indexes(0))
	append(&bucket.metadata, 9, 8, 7)
	bucket.max_elevation = 1.5
	dynamic_bucket_add_vertices(&bucket, slice.clone_to_dynamic([]u8{0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1}), 3, 4)
	dynamic_bucket_add_indexes(&bucket, slice.clone_to_dynamic([]u16{0, 1, 2}))
	dynamic_bucket_add_draw_resource(&bucket, 0, "https://example.com/car.glb", .Tile_Data)
	w := mln_wire.writer_make()
	dynamic_bucket_write(&bucket, &w)
	bytes_ := expect_finish(t, w)
	defer delete(bytes_, context.allocator)
	functions := mln_style.functions_with_builtins()
	defer support.arc_release(functions)
	parts := [?]any{functions^}
	r := mln_wire.Reader {
		bytes    = bytes_,
		context_ = parts[:],
	}
	decoded, decoded_ok := dynamic_bucket_read(&r)
	if !decoded_ok {
		testing.fail_now(t, "DynamicBucket::read failed")
	}
	defer dynamic_bucket_destroy(&decoded)
	testing.expect_value(t, len(decoded.vertices), 1)
	testing.expect_value(t, decoded.vertices[0].vertex_count, 3)
	testing.expectf(t, slice.equal(decoded.metadata[:], []u8{9, 8, 7}), "got %v", decoded.metadata)
	testing.expect_value(t, decoded.max_elevation, 1.5)
	expected_resource := Draw_Resource_Ref {
		kind   = 0,
		url    = "https://example.com/car.glb",
		origin = .Tile_Data,
	}
	testing.expectf(
		t,
		len(decoded.draw_resources) == 1 && draw_resource_ref_equal(&decoded.draw_resources[0], &expected_resource),
		"got %v",
		decoded.draw_resources,
	)
	decoded_b := layer_binders_get(&decoded.binders, "b")
	if decoded_b == nil {
		testing.fail_now(t, "no binders of layer b")
	}
	testing.expect_value(t, dynamic_paint_binders_statistics_max_f32(decoded_b, 0), Maybe(f32)(20.0))

	// paint() emits attribute buffer for data-driven `radius` and marks constant `tint` as uniform.
	Captures :: struct {
		decoded:    ^Dynamic_Bucket,
		style_type: ^mln_style.Dynamic_Style_Layer_Type,
		evaluated:  ^mln_style.Dynamic_Evaluated_Paint,
	}
	captures := Captures{&decoded, style_type, &evaluated}
	with_context(t, proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context, env: ^Captures) {
			geometry := bucket_geometry_default()
			defer bucket_geometry_destroy(&geometry)
			res := Resources {
				gpu      = gpu,
				context_ = context_,
			}
			up := upload_geometry(&geometry, &res)
			dynamic_bucket_upload(env.decoded, &up)
			decoded_binder := layer_binders_get(&env.decoded.binders, "b")
			if decoded_binder == nil {
				testing.fail_now(t, "no binders of layer b")
			}
			verts, has_verts := paint_vertices(
				&res,
				&geometry,
				&decoded_binder.interleaved_vertex_buffer,
				dynamic_paint_binders_depends_on_feature_state(decoded_binder),
			)
			defer vertex_buffer_destroy(&verts)
			paint := dynamic_paint_binders_paint(
				decoded_binder,
				env.style_type,
				env.evaluated,
				&verts if has_verts else nil,
			)
			defer paint_attributes_destroy(&paint)
			reads_radius := false
			if binding, has_binding := &paint.vertices.?; has_binding {
				for attribute in vertex_binding_attributes(binding) {
					reads_radius ||= attribute.name == "a_radius"
				}
			}
			testing.expect(t, reads_radius)
			testing.expect(t, uniforms_contains(&paint.uniforms, "a_tint"))
			testing.expect(t, !uniforms_contains(&paint.uniforms, "a_radius"))
		}, &captures)
}

Noop_Handler :: struct {
	using arc:             support.Arc,
	dynamic_layer_handler: Dynamic_Layer_Handler,
}

@(rodata)
noop_handler_vtable := Dynamic_Layer_Handler_VTable {
	create_instance = noop_handler_create_instance,
}

noop_handler_create_instance :: proc(
	self: ^Dynamic_Layer_Handler,
	values: ^Dynamic_Layer_Values,
	allocator: runtime.Allocator,
) -> ^Dynamic_Layer_Instance {
	panic("unreachable")
}

noop_handler_create :: proc() -> ^Dynamic_Layer_Handler {
	self := support.arc_create(Noop_Handler{})
	self.dynamic_layer_handler = {
		owner  = &self.arc,
		vtable = &noop_handler_vtable,
	}
	return &self.dynamic_layer_handler
}

@(test)
layer__dynamic__tests__dynamic_build_cx_exposes_global_state_and_parameters :: proc(t: ^testing.T) {
	testkit.begin(t)
	style_type := style_type_of(
		t,
		"test:global-state-layout",
		{
			{
				name = strings.clone("scale"),
				scope = .Layout,
				default = f32(1.0),
				data_driven = false,
				paint_lays_out = false,
				resource = nil,
				attribute = nil,
				transitions = false,
			},
		},
	)
	defer support.arc_release(style_type)
	layer_type := dynamic_layer_type_create(
		Dynamic_Layer_Config{style = support.arc_clone(style_type)},
		noop_handler_create(),
	)
	defer support.arc_release(layer_type)

	registry_ := style_registry_with(style_type)
	defer support.arc_release(registry_)
	parsed := expect_style_from_json(
		t,
		registry_,
		`{
                "version": 8,
                "state": { "scale": { "default": 4.5 } },
                "sources": {},
                "layers": [{
                    "id": "g",
                    "type": "test:global-state-layout",
                    "source": "s",
                    "layout": {
                        "scale": ["number", ["global-state", "scale"], 1.0]
                    }
                }]
            }`,
	)
	defer mln_style.style_destroy(&parsed)

	dyn_style := recover_layer(t, &parsed, "g")
	global_state := support.arc_create(
		mln_style.Shared_Global_State_Map{global_state_map = value_object({{"scale", f64(7.25)}})},
		mln_style.shared_global_state_map_destroy,
	)
	defer support.arc_release(global_state)

	parameters := Bucket_Parameters {
		tile_id                 = overscaled_tile_id_make(5, 0, mln_style.canonical_tile_id_make(5, 0, 0)),
		mode                    = .Continuous,
		pixel_ratio             = 1.0,
		global_state            = support.arc_clone(global_state),
		subdivision_granularity = mln_style.SUBDIVISION_GRANULARITY_SETTING_NONE,
		world                   = mln_style.world_mapping_make(
			support.arc_create(mln_style.crs_identity(), mln_style.crs_destroy),
		),
	}
	defer bucket_parameters_destroy(&parameters)
	evaluated_layer := dynamic_evaluated_layer_create(dyn_style, support.arc_clone(layer_type))
	defer support.arc_release(evaluated_layer)
	layers := [1]^Dynamic_Evaluated_Layer{evaluated_layer}
	tile_data := Tile_Tile_Data(shared_geo_json_features_create(make([dynamic]Geo_Json_Feature)))
	defer tile_tile_data_destroy(&tile_data)
	feature_index := feature_index_builder_make(nil)
	defer feature_index_builder_destroy(&feature_index)
	tile_layers := tile_layers_make(&tile_data)
	defer tile_layers_destroy(&tile_layers)
	cx := Dynamic_Build_Cx {
		layers             = layers[:],
		parameters         = &parameters,
		first_load         = true,
		tile_layers        = &tile_layers,
		selected_features  = {},
		feature_index      = &feature_index,
		available_images   = nil,
		unavailable_images = nil,
		image_dependencies = nil,
		binders            = layer_binders_default(Dynamic_Paint_Binders, dynamic_paint_binders_destroy),
		layer_resources    = nil,
	}
	defer dynamic_build_cx_destroy(&cx)

	testing.expect_value(t, dynamic_build_cx_zoom(&cx), 5.0)
	state := cx.parameters.global_state
	if testing.expect(t, state != nil) {
		scale, has_scale := mln_style.sorted_map_get(&state.global_state_map, "scale")
		expected_scale: mln_style.Feature_Value = f64(7.25)
		testing.expect(t, has_scale && mln_style.feature_value_equal(scale, &expected_scale))
	}
	eval_params := dynamic_build_cx_parameters(&cx)
	defer mln_style.property_evaluation_parameters_destroy(&eval_params)
	evaluated_scale: mln_style.Evaluated(f32)
	defer mln_style.evaluated_destroy(&evaluated_scale)
	#partial switch &value in cx.layers[0].style.layout[0] {
	case mln_style.Dynamic_Value_Float(.Unevaluated):
		evaluated_scale = mln_style.evaluated_plain(&value.style_value, &eval_params, 1.0, nil)
	case:
		testing.fail_now(t, "expected float layout property")
	}
	testing.expect_value(t, mln_style.evaluated_constant(&evaluated_scale) or_else 0, 7.25)
}

// Reads back the raw interleaved vertex floats for vertex 0, in temp memory.
read_floats :: proc(b: ^Dynamic_Paint_Binders) -> []f32 {
	data := geometry_list_data(&b.interleaved_vertex_buffer.shared_vertex_vector)
	stride := b.interleaved_vertex_buffer.stride
	floats := make([]f32, stride / size_of(f32), context.temp_allocator)
	copy(slice.to_bytes(floats), data[:stride])
	return floats
}

@(test)
layer__dynamic__tests__dynamic_paint_binders_support_vec2_rotation_enum_and_bool_with_feature_state_and_wire :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	style_type := style_type_of(
		t,
		"test:extended-binders",
		{
			{
				name = strings.clone("offset"),
				scope = .Paint,
				data_driven = true,
				default = [2]f32{0.0, 0.0},
				attribute = "a_offset",
				paint_lays_out = false,
				resource = nil,
				transitions = true,
			},
			{
				name = strings.clone("heading"),
				scope = .Paint,
				data_driven = true,
				default = mln_style.rotation_make(0.0),
				attribute = "a_heading",
				paint_lays_out = false,
				resource = nil,
				transitions = true,
			},
			{
				name = strings.clone("kind"),
				scope = .Paint,
				data_driven = true,
				default = mln_style.Dynamic_Default_Enum {
					variants = slice.clone_to_dynamic(
						[]string{strings.clone("alpha"), strings.clone("beta"), strings.clone("gamma")},
					),
					default = 0,
				},
				attribute = "a_kind",
				paint_lays_out = false,
				resource = nil,
				transitions = false,
			},
			{
				name = strings.clone("highlighted"),
				scope = .Paint,
				data_driven = true,
				default = false,
				attribute = "a_highlighted",
				paint_lays_out = false,
				resource = nil,
				transitions = false,
			},
		},
	)
	defer support.arc_release(style_type)
	registry_ := style_registry_with(style_type)
	defer support.arc_release(registry_)
	parsed := expect_style_from_json(
		t,
		registry_,
		`{
                "version": 8,
                "sources": {},
                "layers": [{
                    "id": "ext",
                    "type": "test:extended-binders",
                    "source": "s",
                    "paint": {
                        "offset": ["get", "off"],
                        "heading": ["interpolate", ["linear"], ["zoom"], 4, ["get", "a0"], 5, ["get", "a1"]],
                        "kind": ["case", ["boolean", ["feature-state", "promoted"], false], "gamma", ["get", "k"]],
                        "highlighted": ["boolean", ["feature-state", "hl"], false]
                    }
                }]
            }`,
	)
	defer mln_style.style_destroy(&parsed)

	dyn_style := recover_layer(t, &parsed, "ext")
	defer support.arc_release(dyn_style)
	evaluated := evaluate_at_zoom_4(style_type, dyn_style)
	defer mln_style.dynamic_evaluated_paint_destroy(&evaluated)

	binders := dynamic_paint_binders_make_for_type(style_type, &evaluated, 4.0)
	defer dynamic_paint_binders_destroy(&binders)
	testing.expect(t, dynamic_paint_binders_depends_on_feature_state(&binders))
	testing.expect(t, abs(dynamic_paint_binders_interpolation_factor(&binders, 1, 4.5) - 0.5) < 1e-5)

	props := value_object(
		{
			{"off", slice.clone_to_dynamic([]mln_style.Feature_Value{f64(3.0), f64(4.0)})},
			{"a0", f64(350.0)},
			{"a1", f64(10.0)},
			{"k", strings.clone("beta")},
		},
	)
	defer mln_style.sorted_map_destroy(&props)
	feature := Stub_Feature {
		geometry_tile_feature = {vtable = &stub_feature_vtable},
		id = u64(42),
		props = property_map_clone(&props),
	}
	defer stub_feature_destroy(&feature)
	canonical := mln_style.canonical_tile_id_make(4, 0, 0)
	world := mln_style.style_world(&parsed)
	defer mln_style.world_mapping_destroy(&world)
	positions: Image_Positions
	no_section: mln_style.Expression_Value = mln_style.Expression_Value_Null{}
	dynamic_paint_binders_populate(
		&binders,
		&Populate_Context {
			feature = &feature.geometry_tile_feature,
			length = 2,
			index = 0,
			pattern_positions = &positions,
			pattern_dependencies = nil,
			canonical = &canonical,
			world = &world,
			formatted_section = &no_section,
		},
	)

	// Interleaved slots (`Paint_Property_Binder` reserves `2 * DIMENSIONS` floats per binder):
	// - offset (Vec2, 4 floats): [3.0, 4.0, 0.0, 0.0]
	// - heading (Rotation composite, 2 floats): shortest-arc [350.0, 370.0]
	// - kind (Enum source, 1 float): [1.0] ("beta")
	// - highlighted (Bool source, 2 floats): [0.0, 0.0] (false)
	before := read_floats(&binders)
	if !testing.expect_value(t, len(before), 9) {
		return
	}
	testing.expectf(t, slice.equal(before[0:2], []f32{3.0, 4.0}), "got %v", before[0:2])
	testing.expectf(t, abs(before[4] - 350.0) < 1e-4, "expected min stop 350, got %v", before[4])
	testing.expectf(t, abs(before[5] - 370.0) < 1e-4, "expected shortest-arc max stop 370, got %v", before[5])
	testing.expect_value(t, before[6], 1.0)
	testing.expect_value(t, before[7], 0.0)

	// Feature state update flips `kind` to "gamma" (2.0) and `highlighted` to true (1.0).
	tile_data := point_tile_data(props, 42)
	props = {}
	defer tile_tile_data_destroy(&tile_data)
	tile_layer := points_layer(t, &tile_data)
	defer tile_layer_destroy(&tile_layer)
	states := feature_states("42", value_object({{"promoted", true}, {"hl", true}}))
	defer feature_states_destroy_all(&states)
	dynamic_paint_binders_feature_state(&binders, &states, &tile_layer)

	after := read_floats(&binders)
	testing.expect_value(t, after[6], 2.0)
	testing.expect_value(t, after[7], 1.0)

	// Wire roundtrip preserves all 4 binder types.
	w := mln_wire.writer_make()
	dynamic_paint_binders_write(&binders, &w)
	bytes_ := expect_finish(t, w)
	defer delete(bytes_, context.allocator)
	functions := mln_style.functions_with_builtins()
	defer support.arc_release(functions)
	parts := [?]any{functions^}
	r := mln_wire.Reader {
		bytes    = bytes_,
		context_ = parts[:],
	}
	decoded, decoded_ok := dynamic_paint_binders_read(Dynamic_Paint_Binders, &r)
	if !decoded_ok {
		testing.fail_now(t, "DynamicPaintBinders::read failed")
	}
	defer dynamic_paint_binders_destroy(&decoded)
	decoded_floats := read_floats(&decoded)
	testing.expectf(t, slice.equal(decoded_floats, after), "%v != %v", decoded_floats, after)
}

// A handler whose instances keep every default hook.
Plain_Handler :: struct {
	using arc:             support.Arc,
	dynamic_layer_handler: Dynamic_Layer_Handler,
}

@(rodata)
plain_handler_vtable := Dynamic_Layer_Handler_VTable {
	create_instance = proc(
		self: ^Dynamic_Layer_Handler,
		values: ^Dynamic_Layer_Values,
		allocator: runtime.Allocator,
	) -> ^Dynamic_Layer_Instance {
		instance := new(Plain_Instance, allocator)
		instance^ = {
			dynamic_layer_instance = {vtable = &plain_instance_vtable},
			allocator = allocator,
		}
		return &instance.dynamic_layer_instance
	},
}

Plain_Instance :: struct {
	dynamic_layer_instance: Dynamic_Layer_Instance,
	allocator:              runtime.Allocator, // the box's
}

@(rodata)
plain_instance_vtable := Dynamic_Layer_Instance_VTable {
	destroy = proc(self: ^Dynamic_Layer_Instance) {
		instance := container_of(self, Plain_Instance, "dynamic_layer_instance")
		free(instance, instance.allocator)
	},
}

// A dynamic layer type of `style_type` with a `Plain_Handler`.
plain_layer_type :: proc(style_type: ^mln_style.Dynamic_Style_Layer_Type) -> ^Dynamic_Layer_Type {
	handler := support.arc_create(Plain_Handler{})
	handler.dynamic_layer_handler = {
		owner  = &handler.arc,
		vtable = &plain_handler_vtable,
	}
	return dynamic_layer_type_create(
		Dynamic_Layer_Config{style = support.arc_clone(style_type)},
		&handler.dynamic_layer_handler,
	)
}

// The render layer, the evaluation and the layout of a dynamic layer let go of
// what they replace and free what they keep, on the paths that refuse another
// type's values too.
@(test)
port__layer__dynamic__a_layer_owns_its_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	style_type := binder_style_type(t)
	defer support.arc_release(style_type)
	registry_ := style_registry_with(style_type)
	defer support.arc_release(registry_)
	parsed := expect_style_from_json(
		t,
		registry_,
		`{
			"version": 8,
			"sources": {},
			"layers": [
				{"id": "b", "type": "test:binder", "source": "s", "source-layer": "pts",
					"filter": ["==", ["get", "keep"], true], "paint": {"radius": 7}},
				{"id": "c", "type": "test:binder", "source": "s", "source-layer": "pts",
					"paint": {"radius": ["get", "r"]}}
			]
		}`,
	)
	defer mln_style.style_destroy(&parsed)
	first, second := recover_layer(t, &parsed, "b"), recover_layer(t, &parsed, "c")
	defer support.arc_release(first)
	defer support.arc_release(second)
	layer_type := plain_layer_type(style_type)
	defer support.arc_release(layer_type)
	erased := &layer_type.erased_layer_type
	other_style_type := binder_style_type(t)
	other := plain_layer_type(other_style_type)
	support.arc_release(other_style_type)
	defer support.arc_release(other)
	other_erased := &other.erased_layer_type

	testing.expect(t, erased_layer_type_create_render_layer(other_erased, &first.erased_layer_style) == nil)
	layer := erased_layer_type_create_render_layer(erased, &first.erased_layer_style)
	if layer == nil {
		testing.fail_now(t, "no render layer")
	}
	defer render_layer_destroy(layer)
	base := render_layer_base(layer)
	testing.expect_value(t, render_layer_id(layer), "b")
	fresh := erased_layer_type_create_render_layer(erased, &second.erased_layer_style)
	defer render_layer_destroy(fresh)
	depends_on := render_layer_style_dependencies(fresh)
	testing.expect(t, depends_on != render_layer_style_dependencies(layer), "one reads its features")
	testing.expect(t, render_layer_found(layer) != nil)
	transition := mln_style.Transition_Parameters {
		now        = nil,
		transition = {},
	}
	parameters := mln_style.property_evaluation_parameters_make(4.0)
	render_layer_transition(layer, &transition)
	render_layer_evaluate(layer, &parameters)
	testing.expect_value(t, base.passes, Passes{.Translucent})
	kept := erased_evaluated_layer_retain(base.evaluated_properties)
	defer erased_evaluated_layer_release(kept)
	kept_values := dynamic_evaluated_layer_recover_ref(kept)
	testing.expect_value(t, mln_style.dynamic_evaluated_constant_float(&kept_values.paint.values[0]) or_else 0, 7.0)
	b := strings.builder_make(context.temp_allocator)
	dynamic_evaluated_layer_debug_format(&b, kept_values)
	testing.expect_value(
		t,
		strings.to_string(b),
		`DynamicEvaluatedLayer { type: "test:binder", id: "b", render_passes: Passes(2), .. }`,
	)

	render_layer_restyle(layer, &transition, &second.erased_layer_style)
	render_layer_evaluate(layer, &parameters)
	testing.expect_value(t, render_layer_id(layer), "c")
	testing.expect_value(t, render_layer_style_dependencies(layer), depends_on)
	// `kept` is the only reference to the evaluation that this replaced.
	testing.expect_value(t, support.arc_strong_count(kept.owner), 1)
	testing.expect(t, !erased_evaluated_layer_has_same_constants(kept, base.evaluated_properties))

	w := mln_wire.writer_make()
	erased_evaluated_layer_write(kept, &w)
	bytes_ := expect_finish(t, w)
	defer delete(bytes_, context.allocator)
	parts := mln_style.style_registry_parts(registry_)
	r := mln_wire.Reader {
		bytes    = bytes_,
		context_ = parts[:],
	}
	read, ok := erased_layer_type_read_evaluated(erased, &r)
	if !ok {
		testing.fail_now(t, string(mln_wire.reader_error(&r)))
	}
	defer erased_evaluated_layer_release(read)
	testing.expect(t, erased_evaluated_layer_has_same_constants(kept, read))
	testing.expect_value(t, dynamic_evaluated_layer_recover_ref(read).render_passes, Passes{.Translucent})
	r = {
		bytes    = bytes_,
		context_ = parts[:],
	}
	_, other_ok := erased_layer_type_read_evaluated(other_erased, &r)
	testing.expect(t, !other_ok)
	testing.expect_value(t, mln_wire.reader_error(&r), "evaluated values of another dynamic layer type")
	lacking := dynamic_evaluated_layer_create(support.arc_clone(first), support.arc_clone(layer_type))
	defer support.arc_release(lacking)
	last := pop(&lacking.paint.values)
	mln_style.dynamic_value_destroy(&last)
	w = mln_wire.writer_make()
	erased_evaluated_layer_write(&lacking.erased_evaluated_layer, &w)
	lacking_bytes := expect_finish(t, w)
	defer delete(lacking_bytes, context.allocator)
	r = {
		bytes    = lacking_bytes,
		context_ = parts[:],
	}
	_, lacking_ok := erased_layer_type_read_evaluated(erased, &r)
	testing.expect(t, !lacking_ok)
	testing.expect_value(t, mln_wire.reader_error(&r), "dynamic evaluated paint count mismatch")
	for cut in 0 ..< len(bytes_) {
		r = {
			bytes    = bytes_[:cut],
			context_ = parts[:],
		}
		_, cut_ok := erased_layer_type_read_evaluated(erased, &r)
		testing.expect(t, !cut_ok)
	}
}

// The binders of a keyed map property: one stream for each entry that isn't
// constant, which a copy and the wire keep, and which a draw binds for the key
// it selects.
@(test)
port__layer__dynamic__a_keyed_map_binds_the_selected_entry :: proc(t: ^testing.T) {
	testkit.begin(t)
	inner := new(mln_style.Dynamic_Default)
	inner^ = f32(1.0)
	style_type := style_type_of(
		t,
		"test:keyed",
		{
			{
				name = strings.clone("sizes"),
				scope = .Paint,
				data_driven = true,
				default = inner,
				attribute = "a_size",
				transitions = true,
			},
		},
	)
	defer support.arc_release(style_type)
	registry_ := style_registry_with(style_type)
	defer support.arc_release(registry_)
	parsed := expect_style_from_json(
		t,
		registry_,
		`{
			"version": 8,
			"sources": {},
			"layers": [{"id": "k", "type": "test:keyed", "source": "s",
				"paint": {"sizes": {"flat": 3, "wheel": ["get", "r"], "door": ["get", "d"]}}}]
		}`,
	)
	defer mln_style.style_destroy(&parsed)
	dyn_style := recover_layer(t, &parsed, "k")
	defer support.arc_release(dyn_style)
	evaluated := evaluate_at_zoom_4(style_type, dyn_style)
	defer mln_style.dynamic_evaluated_paint_destroy(&evaluated)

	binders := dynamic_paint_binders_make_for_type(style_type, &evaluated, 4.0)
	defer dynamic_paint_binders_destroy(&binders)
	testing.expect_value(t, len(binders.binders), 0)
	testing.expect_value(t, len(binders.map_binders), 2)
	testing.expect(t, !dynamic_paint_binders_depends_on_feature_state(&binders))
	feature := Stub_Feature {
		geometry_tile_feature = {vtable = &stub_feature_vtable},
		id = u64(1),
		props = value_object({{"r", f64(12.0)}, {"d", f64(5.0)}}),
	}
	defer stub_feature_destroy(&feature)
	canonical := mln_style.canonical_tile_id_make(4, 0, 0)
	world := mln_style.style_world(&parsed)
	defer mln_style.world_mapping_destroy(&world)
	positions: Image_Positions
	no_section: mln_style.Expression_Value = mln_style.Expression_Value_Null{}
	cx := Populate_Context {
		feature           = &feature.geometry_tile_feature,
		length            = 2,
		pattern_positions = &positions,
		canonical         = &canonical,
		world             = &world,
		formatted_section = &no_section,
	}
	dynamic_paint_binders_populate(&binders, &cx)

	w := mln_wire.writer_make()
	dynamic_paint_binders_write(&binders, &w)
	bytes_ := expect_finish(t, w)
	defer delete(bytes_, context.allocator)
	functions := mln_style.functions_with_builtins()
	defer support.arc_release(functions)
	parts := [?]any{functions^}
	r := mln_wire.Reader {
		bytes    = bytes_,
		context_ = parts[:],
	}
	decoded, ok := dynamic_paint_binders_read(Dynamic_Paint_Binders, &r)
	if !ok {
		testing.fail_now(t, "DynamicPaintBinders::read failed")
	}
	defer dynamic_paint_binders_destroy(&decoded)
	copy_ := dynamic_paint_binders_clone(&decoded)
	defer dynamic_paint_binders_destroy(&copy_)
	for &entry in copy_.map_binders {
		data := geometry_list_data(&entry.buffer.shared_vertex_vector)
		value: f32
		copy(slice.bytes_from_ptr(&value, size_of(value)), data[entry.buffer.stride:])
		testing.expect_value(t, value, 12.0 if entry.key == "wheel" else 5.0)
	}

	Captures :: struct {
		binders:    ^Dynamic_Paint_Binders,
		style_type: ^mln_style.Dynamic_Style_Layer_Type,
		evaluated:  ^mln_style.Dynamic_Evaluated_Paint,
	}
	captures := Captures{&copy_, style_type, &evaluated}
	with_context(t, proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context, env: ^Captures) {
			res := Resources {
				gpu      = gpu,
				context_ = context_,
			}
			resolve :: proc(
				buffer: ^Interleaved_Vertex_Buffer,
				_: bool,
				res: ^Resources,
			) -> (
				vertices: Vertex_Buffer,
				ok: bool,
			) {
				return resources_vertices(res, geometry_list_data(&buffer.shared_vertex_vector)), true
			}
			selected := dynamic_paint_binders_paint_with_keys(
				env.binders,
				env.style_type,
				env.evaluated,
				{{0, "door"}},
				resolve,
				&res,
			)
			defer paint_attributes_destroy(&selected)
			testing.expect_value(t, len(selected.extra_vertices), 1)
			testing.expect(t, !uniforms_contains(&selected.uniforms, "a_size"))
			for key in ([]string{"flat", "absent"}) {
				uniform := dynamic_paint_binders_paint_with_keys(
					env.binders,
					env.style_type,
					env.evaluated,
					{{0, key}},
					resolve,
					&res,
				)
				defer paint_attributes_destroy(&uniform)
				testing.expect_value(t, len(uniform.extra_vertices), 0)
				testing.expect(t, uniforms_contains(&uniform.uniforms, "a_size"))
			}
		}, &captures)
}

// A layout records each file that a resource property names for the
// features that pass its leader's filter, once, and refuses another type's
// layer.
@(test)
port__layer__dynamic__a_layout_records_the_files_its_features_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	resource_type :: proc(t: ^testing.T) -> ^mln_style.Dynamic_Style_Layer_Type {
		resource := mln_style.Resource_Spec {
			usage = {.Layout},
			kind  = 3,
		}
		properties: [2]mln_style.Dynamic_Property_Desc
		for name, i in ([2]string{"model", "texture"}) {
			properties[i] = {
				name        = strings.clone(name),
				scope       = .Layout,
				data_driven = true,
				default     = strings.clone(""),
				resource    = resource,
			}
		}
		return style_type_of(t, "test:files", properties[:])
	}
	style_type := resource_type(t)
	defer support.arc_release(style_type)
	registry_ := style_registry_with(style_type)
	defer support.arc_release(registry_)
	parsed := expect_style_from_json(
		t,
		registry_,
		`{
			"version": 8,
			"sources": {},
			"layers": [{"id": "f", "type": "test:files", "source": "s", "source-layer": "pts",
				"filter": ["has", "url"],
				"layout": {"model": ["get", "url"], "texture": "https://example.com/all.png"}}]
		}`,
	)
	defer mln_style.style_destroy(&parsed)
	layer_type := plain_layer_type(style_type)
	defer support.arc_release(layer_type)
	other_style_type := resource_type(t)
	other := plain_layer_type(other_style_type)
	support.arc_release(other_style_type)
	defer support.arc_release(other)
	layer := dynamic_evaluated_layer_create(recover_layer(t, &parsed, "f"), support.arc_clone(layer_type))
	defer support.arc_release(layer)

	features := make([dynamic]Geo_Json_Feature)
	NONE :: "no property"
	urls := []string{"https://example.com/a.glb", NONE, "https://example.com/a.glb", "file:///b.glb", ""}
	for url in urls {
		props := value_object({})
		if url != NONE {
			mln_style.sorted_map_insert(&props, strings.clone("url"), mln_style.Feature_Value(strings.clone(url)))
		}
		append(
			&features,
			Geo_Json_Feature {
				geometry = geo_types.Geometry(i16)(geo_types.point_make(i16(0), 0)),
				properties = mln_style.shared_property_map_create(props),
				id = u64(1),
				destroy_p = mln_style.shared_property_map_release,
			},
		)
	}
	tile_data := Tile_Tile_Data(shared_geo_json_features_create(features))
	defer tile_tile_data_destroy(&tile_data)
	tile_layers := tile_layers_make(&tile_data)
	defer tile_layers_destroy(&tile_layers)
	bucket_parameters := Bucket_Parameters {
		tile_id                 = overscaled_tile_id_make(5, 0, mln_style.canonical_tile_id_make(5, 0, 0)),
		mode                    = .Continuous,
		pixel_ratio             = 1.0,
		subdivision_granularity = mln_style.SUBDIVISION_GRANULARITY_SETTING_NONE,
		world                   = mln_style.style_world(&parsed),
	}
	defer mln_style.world_mapping_destroy(&bucket_parameters.world)
	filter_groups := filter_groups_default()
	defer filter_groups_destroy(&filter_groups)
	needed := dependencies_default()
	defer dependencies_destroy(&needed)
	dependencies := &needed.layer_resources
	parameters := Layout_Parameters {
		bucket_parameters           = &bucket_parameters,
		tile_layers                 = &tile_layers,
		layer_resource_dependencies = dependencies,
		filter_groups               = &filter_groups,
	}
	group := []^Erased_Evaluated_Layer{&layer.erased_evaluated_layer}

	refused, refused_err := erased_layer_type_create_layout(&other.erased_layer_type, group, parameters)
	testing.expect(t, refused == nil && refused_err != nil)
	if refused_err != nil {
		testing.expect_value(t, refused_err.message, "a test:files layer in a group of test:files layers")
	}
	testing.expect_value(t, mln_style.sorted_set_len(dependencies), 0)

	layout, err := erased_layer_type_create_layout(&layer_type.erased_layer_type, group, parameters)
	testing.expect(t, err == nil && layout != nil)
	defer erased_layout_destroy(layout)
	testing.expect(t, erased_layout_needs_resources(layout))
	expected := []Layout_Resource_Key {
		{layer_type = "test:files", kind = 3, url = "file:///b.glb", refused = true},
		{layer_type = "test:files", kind = 3, url = "https://example.com/a.glb"},
		{layer_type = "test:files", kind = 3, url = "https://example.com/all.png"},
	}
	recorded := mln_style.sorted_set_iter(dependencies)
	if testing.expect_value(t, len(recorded), len(expected)) {
		for &key, i in expected {
			testing.expectf(t, layout_resource_key_equal(&recorded[i], &key), "got %v", recorded[i])
		}
	}
}

// A visit of a tile uploads each stream that depends on feature state once,
// whatever draws bind it; a stream without vertices, or whose upload gives
// nothing, has no buffer.
@(test)
port__layer__dynamic__a_visit_uploads_each_stream_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		Uploads :: struct {
			res:   Resources,
			gives: bool,
			count: int,
			bytes: int,
			seen:  [2]int,
		}
		uploads := Uploads {
			res = Resources{gpu = gpu, context_ = context_},
		}
		upload :: proc(
			data: []u8,
			vertex_count: int,
			stride: u32,
			self: ^Uploads,
		) -> (
			vertices: Vertex_Buffer,
			ok: bool,
		) {
			self.count += 1
			self.bytes = len(data)
			self.seen = {vertex_count, int(stride)}
			if !self.gives {
				return
			}
			return resources_vertices(&self.res, data), true
		}
		stream :: proc(vertex_count: int) -> Interleaved_Vertex_Buffer {
			buffer := interleaved_vertex_buffer_default()
			buffer.stride, buffer.vertex_count = 4, vertex_count
			resize(geometry_list_values(&buffer.shared_vertex_vector), 4 * vertex_count)
			return buffer
		}
		first, second, empty := stream(3), stream(2), interleaved_vertex_buffer_default()
		defer interleaved_vertex_buffer_destroy(&first)
		defer interleaved_vertex_buffer_destroy(&second)
		defer interleaved_vertex_buffer_destroy(&empty)
		geometry := bucket_geometry_default()
		defer bucket_geometry_destroy(&geometry)
		cache: Paint_Vertex_Cache
		defer paint_vertex_cache_destroy(&cache)

		_, ok := paint_vertex_cache_resolve(&cache, &geometry, &first, true, upload, &uploads)
		testing.expect(t, !ok)
		testing.expect_value(t, uploads.count, 1)
		testing.expect_value(t, uploads.bytes, 12)
		testing.expect_value(t, uploads.seen, [2]int{3, 4})
		uploads.gives = true
		made, again, other: Vertex_Buffer
		defer vertex_buffer_destroy(&made)
		defer vertex_buffer_destroy(&again)
		defer vertex_buffer_destroy(&other)
		made, ok = paint_vertex_cache_resolve(&cache, &geometry, &first, true, upload, &uploads)
		testing.expect(t, ok)
		again, ok = paint_vertex_cache_resolve(&cache, &geometry, &first, true, upload, &uploads)
		testing.expect(t, ok && again == made)
		testing.expect_value(t, uploads.count, 2)
		other, ok = paint_vertex_cache_resolve(&cache, &geometry, &second, true, upload, &uploads)
		testing.expect(t, ok && other != made)
		testing.expect_value(t, uploads.count, 3)
		_, ok = paint_vertex_cache_resolve(&cache, &geometry, &empty, true, upload, &uploads)
		testing.expect(t, !ok)
		testing.expect_value(t, uploads.count, 3)
	})
}

// An update's picked tiles replace those before, sorted and each once, and its
// elevation bounds are the finite ones it gives, whichever is lower.
@(test)
port__layer__dynamic__an_update_picks_tiles_and_bounds_elevations :: proc(t: ^testing.T) {
	testkit.begin(t)
	id :: proc(z: u8, wrap: i16, x: u32) -> Overscaled_Tile_ID {
		return overscaled_tile_id_make(z, wrap, mln_style.canonical_tile_id_make(z, x, 0))
	}
	picked := make([dynamic]Overscaled_Tile_ID)
	defer delete(picked)
	append(&picked, id(4, 0, 9))
	bounds: [2]f32
	cx := Dynamic_Update_Cx {
		picked           = &picked,
		elevation_bounds = &bounds,
	}
	tiles := []Overscaled_Tile_ID{id(2, 1, 3), id(2, 0, 3), id(1, 0, 1), id(2, 0, 3), id(2, 0, 1)}
	dynamic_update_cx_pick_tiles(&cx, tiles)
	testing.expect(t, slice.equal(picked[:], []Overscaled_Tile_ID{id(4, 0, 9)}), "the type picks no tiles")
	cx.picks_tiles = true
	dynamic_update_cx_pick_tiles(&cx, tiles)
	testing.expectf(
		t,
		slice.equal(picked[:], []Overscaled_Tile_ID{id(1, 0, 1), id(2, 0, 1), id(2, 0, 3), id(2, 1, 3)}),
		"%v",
		picked,
	)
	dynamic_update_cx_pick_tiles(&cx, nil)
	testing.expect_value(t, len(picked), 0)

	dynamic_update_cx_set_elevation_bounds(&cx, 5.0, -2.0)
	testing.expect_value(t, bounds, [2]f32{-2.0, 5.0})
	for value in ([]f32{math.nan_f32(), math.INF_F32, -math.INF_F32}) {
		dynamic_update_cx_set_elevation_bounds(&cx, value, 1.0)
		dynamic_update_cx_set_elevation_bounds(&cx, 1.0, value)
	}
	testing.expect_value(t, bounds, [2]f32{-2.0, 5.0})
	dynamic_update_cx_set_elevation_bounds(&cx, 1.0, 3.0)
	testing.expect_value(t, bounds, [2]f32{1.0, 3.0})
}

// Of the delays a layer asks a repaint after, the first due counts, none in a
// still mode, and one that no tick can count is not dropped.
@(test)
port__layer__dynamic__the_first_repaint_due_counts :: proc(t: ^testing.T) {
	testkit.begin(t)
	base: Render_Layer_Base
	still: Layer_Frame
	clocked := Layer_Frame {
		time_point = time.Tick{1000},
	}
	cx := Dynamic_Prepare_Cx {
		base  = &base,
		frame = &still,
	}
	dynamic_prepare_cx_request_repaint_after(&cx, 5)
	testing.expect_value(t, base.evaluation.repaint, Repaint(Repaint_Idle{}))
	cx.frame = &clocked
	dynamic_prepare_cx_request_repaint_after(&cx, max(time.Duration))
	testing.expect_value(t, base.evaluation.repaint, Repaint(Repaint_At{max(i64)}))
	dynamic_prepare_cx_request_repaint_after(&cx, 30)
	dynamic_prepare_cx_request_repaint_after(&cx, 50)
	testing.expect_value(t, base.evaluation.repaint, Repaint(Repaint_At{1030}))
	dynamic_prepare_cx_request_repaint_after(&cx, 7)
	testing.expect_value(t, base.evaluation.repaint, Repaint(Repaint_At{1007}))
	dynamic_prepare_cx_request_repaint_after(&cx, 0)
	testing.expect_value(t, base.evaluation.repaint, Repaint(Repaint_Now{}))
	dynamic_prepare_cx_request_repaint_after(&cx, 7)
	testing.expect_value(t, base.evaluation.repaint, Repaint(Repaint_Now{}))

	// The main draws' destination, without shared targets.
	clocked.renderable_size = {30, 20}
	base.route = 1
	size, kind := dynamic_prepare_cx_destination_info(&cx)
	testing.expect_value(t, size, mln_gfx.Size{30, 20})
	testing.expect_value(t, kind, mln_gfx.Texture_Channel_Data_Type.Unsigned_Byte)
	_, _, ok := dynamic_prepare_cx_target_info(&cx, "t")
	testing.expect(t, !ok)
}

// A build finds the resolved resource of its kind, URL and trust, and depends
// on each image once, however another layer's layout uses it.
@(test)
port__layer__dynamic__a_build_reads_its_resources_and_images :: proc(t: ^testing.T) {
	testkit.begin(t)
	style_type := binder_style_type(t)
	defer support.arc_release(style_type)
	registry_ := style_registry_with(style_type)
	defer support.arc_release(registry_)
	parsed := expect_style_from_json(
		t,
		registry_,
		`{"version": 8, "sources": {}, "layers": [{"id": "b", "type": "test:binder", "source": "s"}]}`,
	)
	defer mln_style.style_destroy(&parsed)
	layer_type := plain_layer_type(style_type)
	defer support.arc_release(layer_type)
	layer := dynamic_evaluated_layer_create(recover_layer(t, &parsed, "b"), support.arc_clone(layer_type))
	defer support.arc_release(layer)

	resolved := resolved_default()
	defer resolved_destroy(&resolved)
	add :: proc(resolved: ^Resolved, kind: u32, url: string, origin: mln_style.Url_Origin, id: u64) {
		resource: ^Layout_Resource
		if id != 0 {
			resource = support.arc_create(Layout_Resource{id = id}, layout_resource_destroy)
		}
		mln_style.sorted_map_insert(
			&resolved.layer_resources,
			layout_resource_key_make("test:binder", kind, url, origin),
			resource,
		)
	}
	add(&resolved, 1, "https://a/x", .Style, 7)
	add(&resolved, 2, "https://a/x", .Style, 8)
	add(&resolved, 1, "https://a/failed", .Style, 0)
	add(&resolved, 1, "file:///x", .Tile_Data, 9)
	images := make(Image_Dependencies)
	defer image_dependencies_destroy(&images)
	images[strings.clone("shared")] = image_request(.Pattern)
	cx := Dynamic_Build_Cx {
		layers             = {layer},
		image_dependencies = &images,
		layer_resources    = &resolved.layer_resources,
	}
	found :: proc(cx: ^Dynamic_Build_Cx, kind: u32, url: string, origin: mln_style.Url_Origin) -> u64 {
		resource := dynamic_build_cx_layer_resource(cx, kind, url, origin)
		return resource.id if resource != nil else 0
	}
	testing.expect_value(t, found(&cx, 1, "https://a/x", .Style), 7)
	testing.expect_value(t, found(&cx, 1, "https://a/x", .Tile_Data), 7)
	testing.expect_value(t, found(&cx, 2, "https://a/x", .Style), 8)
	testing.expect_value(t, found(&cx, 3, "https://a/x", .Style), 0)
	testing.expect_value(t, found(&cx, 1, "https://a/failed", .Style), 0)
	testing.expect_value(t, found(&cx, 1, "file:///x", .Tile_Data), 9)
	testing.expect_value(t, found(&cx, 1, "file:///x", .Style), 0)
	cx.layer_resources = nil
	testing.expect_value(t, found(&cx, 1, "https://a/x", .Style), 0)
	cx.layer_resources, cx.layers = &resolved.layer_resources, nil
	testing.expect_value(t, found(&cx, 1, "https://a/x", .Style), 0)

	for name in ([]string{"icon", "shared", "icon"}) {
		dynamic_build_cx_depend_on_image(&cx, name)
	}
	testing.expect_value(t, len(images), 2)
	testing.expect_value(t, images["icon"], image_request(.Icon))
	testing.expect_value(t, images["shared"], image_request(.Pattern))
}

// The wire keeps every field of a bucket but its held resources, and a message
// cut anywhere is refused without a leak.
@(test)
port__layer__dynamic__a_bucket_crosses_the_wire_whole :: proc(t: ^testing.T) {
	testkit.begin(t)
	bucket := dynamic_bucket_default()
	defer dynamic_bucket_destroy(&bucket)
	testing.expect(t, dynamic_bucket_is_empty(&bucket))
	testing.expect_value(t, dynamic_bucket_add_indexes(&bucket, slice.clone_to_dynamic([]u16{0, 1, 2})), 0)
	testing.expect_value(t, dynamic_bucket_add_indexes(&bucket, slice.clone_to_dynamic([]u16{2, 65535})), 1)
	testing.expect(t, dynamic_bucket_is_empty(&bucket), "indexes alone draw nothing")
	append(&bucket.collision_items, Dynamic_Collision_Item{{1, 2}, 3, {4, 5, 6, 7}, 8, max(u64), 10})
	testing.expect(t, !dynamic_bucket_is_empty(&bucket))
	append(&bucket.collision_items, Dynamic_Collision_Item{feature_index = max(u32)})
	testing.expect_value(t, dynamic_bucket_add_vertices(&bucket, slice.clone_to_dynamic([]u8{1, 2, 3, 4}), 2, 2), 0)
	for origin, index in ([]mln_style.Url_Origin{.Style, .Tile_Data, .Style}) {
		added := dynamic_bucket_add_draw_resource(&bucket, 4, "https://a/x", origin)
		testing.expect_value(t, added, index % 2)
	}
	testing.expect_value(t, dynamic_bucket_add_draw_resource(&bucket, 5, "https://a/x", .Style), 2)
	bucket.max_elevation = -1.5
	bucket.bucket_leader_id = strings.clone("leader")

	w := mln_wire.writer_make()
	dynamic_bucket_write(&bucket, &w)
	bytes_ := expect_finish(t, w)
	defer delete(bytes_, context.allocator)
	for cut in 0 ..< len(bytes_) {
		r := mln_wire.Reader {
			bytes = bytes_[:cut],
		}
		_, cut_ok := dynamic_bucket_read(&r)
		testing.expectf(t, !cut_ok, "cut at %d", cut)
	}
	r := mln_wire.Reader {
		bytes = bytes_,
	}
	read, ok := dynamic_bucket_read(&r)
	if !testing.expect(t, ok) {
		return
	}
	copy_ := dynamic_bucket_clone(&read)
	dynamic_bucket_destroy(&read)
	defer dynamic_bucket_destroy(&copy_)
	testing.expect(t, slice.equal(copy_.collision_items[:], bucket.collision_items[:]))
	testing.expect_value(t, copy_.max_elevation, -1.5)
	testing.expect_value(t, copy_.bucket_leader_id, "leader")
	testing.expect_value(t, len(copy_.draw_resources), 3)
	for &resource, index in copy_.draw_resources {
		testing.expect(t, draw_resource_ref_equal(&resource, &bucket.draw_resources[index]))
	}
	if testing.expect_value(t, len(copy_.indexes), 2) {
		testing.expect(t, slice.equal(geometry_list_data(&copy_.indexes[1]), []u16{2, 65535}))
	}
	if testing.expect_value(t, len(copy_.vertices), 1) {
		testing.expect(t, slice.equal(geometry_list_data(&copy_.vertices[0].bytes), []u8{1, 2, 3, 4}))
		testing.expect_value(t, copy_.vertices[0].stride, 2)
	}
}

// What the instances of a `Tile_Handler` were asked.
Tile_Log :: struct {
	// The tiles that needed a value, and the number of the value before of each,
	// 0 for none.
	made:     [dynamic]Unwrapped_Tile_ID,
	previous: [dynamic]int,
	// The number of the last value made, which numbers from 1, and how many went.
	last:     int,
	dropped:  int,
	// Whether an instance keeps the values it has.
	drops:    bool,
	// What the last `prepare` had: its tiles, its picked tiles, the tiles with a
	// value, and whether it has the frame's targets.
	tiles:    [dynamic]Unwrapped_Tile_ID,
	picked:   [dynamic]Overscaled_Tile_ID,
	valued:   int,
	targets:  bool,
	prepares: int,
	// How many queries of a frame came, and how many of them with a ground.
	queries:  int,
	grounded: int,
	// The tiles an instance picks, and the bounds it reports, in each update; nil
	// for no bounds.
	picks:    []Overscaled_Tile_ID,
	bounds:   Maybe([2]f32),
	// Whether `prepare` makes a value of each picked tile that has none.
	fills:    bool,
	// How the handler builds a tile's bucket, and what it saw of the tile.
	builds:   Build_Outcome,
	layers:   [dynamic]string,
	selected: [dynamic]int,
	reads:    bool,
}

Build_Outcome :: enum {
	Bucket,
	Nothing,
	Error,
}

tile_log_destroy :: proc(self: ^Tile_Log) {
	delete(self.made)
	delete(self.previous)
	delete(self.tiles)
	delete(self.picked)
	for id in self.layers {
		delete(id)
	}
	delete(self.layers)
	delete(self.selected)
}

// A value of a tile, which counts its drop.
Tile_Value :: struct {
	number: int,
	log:    ^Tile_Log, // Borrowed: valid until the test ends.
}

tile_value_make :: proc(tile_log: ^Tile_Log) -> support.Erased {
	return support.erased_make(Tile_Value{tile_log.last, tile_log}, proc(value: ^Tile_Value) {value.log.dropped += 1})
}

Tile_Handler :: struct {
	using arc:             support.Arc,
	dynamic_layer_handler: Dynamic_Layer_Handler,
	log:                   ^Tile_Log, // Borrowed: valid until the test ends.
}

Tile_Instance :: struct {
	dynamic_layer_instance: Dynamic_Layer_Instance,
	log:                    ^Tile_Log, // Borrowed: valid until the test ends.
	allocator:              runtime.Allocator, // the box's
}

@(rodata)
tile_handler_vtable := Dynamic_Layer_Handler_VTable {
	create_instance = proc(
		self: ^Dynamic_Layer_Handler,
		values: ^Dynamic_Layer_Values,
		allocator: runtime.Allocator,
	) -> ^Dynamic_Layer_Instance {
		handler := container_of(self, Tile_Handler, "dynamic_layer_handler")
		instance := new(Tile_Instance, allocator)
		instance^ = {{vtable = &tile_instance_vtable}, handler.log, allocator}
		return &instance.dynamic_layer_instance
	},
	tile_fade = proc(self: ^Dynamic_Layer_Handler, layer: ^Dynamic_Evaluated_Layer) -> time.Duration {
		return time.Duration(len(layer.style.id))
	},
	build_bucket = proc(
		self: ^Dynamic_Layer_Handler,
		cx: ^Dynamic_Build_Cx,
	) -> (
		bucket: Dynamic_Bucket,
		ok: bool,
		err: mln_style.Error,
	) {
		tile_log := container_of(self, Tile_Handler, "dynamic_layer_handler").log
		for layer in cx.layers {
			append(&tile_log.layers, strings.clone(layer.style.id))
		}
		append(&tile_log.selected, ..cx.selected_features)
		tile_log.reads = cx.available_images != nil
		assert(tile_log.reads == (cx.unavailable_images != nil) && tile_log.reads == (cx.image_dependencies != nil))
		switch tile_log.builds {
		case .Nothing:
		case .Error:
			err = mln_style.error_failed("broken tile")
		case .Bucket:
			bucket = dynamic_bucket_default()
			append(&bucket.metadata, 1, 2, 3)
			layer_binders_destroy(&bucket.binders)
			bucket.binders = dynamic_build_cx_take_binders(cx)
			bucket.bucket_leader_id = strings.clone("the handler's")
			ok = true
		}
		return bucket, ok, err
	},
	query_radius = proc(
		self: ^Dynamic_Layer_Handler,
		bucket: ^Dynamic_Bucket,
		layer: ^Dynamic_Evaluated_Layer,
	) -> f32 {
		return f32(len(bucket.metadata) * 10 + len(layer.style.id))
	},
}

tile_instance_log :: proc(self: ^Dynamic_Layer_Instance) -> ^Tile_Log {
	return container_of(self, Tile_Instance, "dynamic_layer_instance").log
}

@(rodata)
tile_instance_vtable := Dynamic_Layer_Instance_VTable {
	keeps = proc(self: ^Dynamic_Layer_Instance, values: ^Dynamic_Layer_Values, tile_state: any) -> bool {
		value, ok := &tile_state.(Tile_Value)
		assert(ok && value.number > 0)
		return !tile_instance_log(self).drops
	},
	tile = proc(
		self: ^Dynamic_Layer_Instance,
		cx: ^Dynamic_Tile_Cx,
		tile: ^Dynamic_Frame_Tile,
		previous: support.Erased,
	) -> support.Erased {
		tile_log := tile_instance_log(self)
		previous := previous
		defer support.erased_destroy(&previous)
		before, had := support.erased_get(previous, Tile_Value)
		append(&tile_log.made, tile.tile.id)
		append(&tile_log.previous, before.number if had else 0)
		tile_log.last += 1
		return tile_value_make(tile_log)
	},
	prepare = proc(self: ^Dynamic_Layer_Instance, cx: ^Dynamic_Prepare_Cx, tiles: []Dynamic_Frame_Tile, out: ^Draws) {
		tile_log := tile_instance_log(self)
		tile_log.prepares += 1
		clear(&tile_log.tiles)
		clear(&tile_log.picked)
		tile_log.valued = 0
		for &tile in tiles {
			id := overscaled_tile_id_to_unwrapped(dynamic_frame_tile_draw_id(&tile))
			append(&tile_log.tiles, id)
			state := dynamic_prepare_cx_tile_state(cx, dynamic_frame_tile_id(&tile))
			tile_log.valued += int(state != nil)
		}
		append(&tile_log.picked, ..cx.picked)
		for id in cx.picked {
			entry := tile_map_entry(cx.tiles, id) or_continue
			if tile_log.fills && entry.value^ == nil {
				tile_log.last += 1
				entry.value^ = tile_value_make(tile_log)
			}
		}
		tile_log.targets = cx.targets != nil
	},
	update = proc(self: ^Dynamic_Layer_Instance, cx: ^Dynamic_Update_Cx, tiles: []Dynamic_Frame_Tile) {
		tile_log := tile_instance_log(self)
		dynamic_update_cx_pick_tiles(cx, tile_log.picks)
		if bounds, ok := tile_log.bounds.?; ok {
			dynamic_update_cx_set_elevation_bounds(cx, bounds[0], bounds[1])
		}
	},
	hit_frame = proc(self: ^Dynamic_Layer_Instance, query: ^Dynamic_Frame_Query, hits: ^[dynamic]Tile_Feature) {
		tile_log := tile_instance_log(self)
		tile_log.queries += 1
		tile_log.grounded += int(query.ground != nil)
	},
	destroy = proc(self: ^Dynamic_Layer_Instance) {
		instance := container_of(self, Tile_Instance, "dynamic_layer_instance")
		free(instance, instance.allocator)
	},
}

// What a layer's draws of a frame of 64 by 64 pixels take. Must not move once
// `encode_init` made it.
Encode :: struct {
	frame:           Render_Frame,
	clip_masks:      Clip_Masks,
	layer_composite: Layer_Composite,
	parameters:      Paint_Parameters,
	targets:         Shared_Targets,
	placements:      Placements,
	images:          Image_Store,
}

encode_init :: proc(t: ^testing.T, self: ^Encode, context_: ^Draw_Context) {
	size := mln_gfx.Size{64, 64}
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	testing.expect(t, transform_resize(&transform, {size.width, size.height}) == nil)
	self.frame = render_frame_make(&transform.state.view, false, nil)
	self.images = image_store_default()
	self.clip_masks, self.layer_composite = clip_masks_default(), layer_composite_default()
	target := Paint_Target {
		pixel_ratio     = 1.0,
		renderable_size = size,
		scissor_rect    = mln_gfx.scissor_whole(size),
	}
	self.parameters = paint_parameters_make(context_, &self.clip_masks, &self.layer_composite, &self.frame, target)
}

encode_stores :: proc(self: ^Encode) -> Frame_Stores {
	return {placements = &self.placements, images = &self.images}
}

encode_destroy :: proc(self: ^Encode) {
	paint_parameters_destroy(&self.parameters)
	layer_composite_destroy(&self.layer_composite)
	clip_masks_destroy(&self.clip_masks)
	render_frame_destroy(&self.frame)
	image_store_destroy(&self.images)
}

// A layer of a raster or raster-dem type has the value of a tile until the tile
// shows something else, the instance no longer keeps it, or the frame no longer
// has the layer's tiles; content of another kind gives it none. A drape draws
// the tiles that overlap it, in its own draws.
@(test)
port__layer__dynamic__a_tile_keeps_its_value_while_it_shows_the_same :: proc(t: ^testing.T) {
	testkit.begin(t)
	for source in ([]mln_style.Source_Kind{.Raster, .Raster_Dem}) {
		source := source
		with_context(t, tile_values, source)
	}
}

tile_values :: proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context, kind: mln_style.Source_Kind) {
	style_type, type_err := mln_style.dynamic_style_layer_type_create(
		mln_style.Dynamic_Layer_Desc {
			info = mln_style.Layer_Type_Info{name = "test:tiles", source = kind, from_json = true},
		},
	)
	testing.expect(t, type_err == nil)
	defer support.arc_release(style_type)
	registry_ := style_registry_with(style_type)
	defer support.arc_release(registry_)
	parsed := expect_style_from_json(
		t,
		registry_,
		`{"version": 8, "sources": {}, "layers": [{"id": "t", "type": "test:tiles", "source": "s"}]}`,
	)
	defer mln_style.style_destroy(&parsed)
	style := recover_layer(t, &parsed, "t")
	defer support.arc_release(style)
	tile_log: Tile_Log
	defer tile_log_destroy(&tile_log)
	handler := support.arc_create(Tile_Handler{log = &tile_log})
	handler.dynamic_layer_handler = {
		owner  = &handler.arc,
		vtable = &tile_handler_vtable,
	}
	config := Dynamic_Layer_Config {
		style = support.arc_clone(style_type),
	}
	config.terrain = On_Terrain_Drapes{}
	layer_type := dynamic_layer_type_create(config, &handler.dynamic_layer_handler)
	defer support.arc_release(layer_type)
	layer := erased_layer_type_create_render_layer(&layer_type.erased_layer_type, &style.erased_layer_style)
	if layer == nil {
		testing.fail_now(t, "no render layer")
	}
	defer render_layer_destroy(layer)
	evaluation := mln_style.property_evaluation_parameters_make(3.0)
	render_layer_evaluate(layer, &evaluation)
	render_layer_set_renderable(layer, true)

	// The tile drawn as a drape, its child, its neighbor, and one that shows
	// something the layer's type doesn't draw.
	id :: proc(z: u8, x: u32) -> Unwrapped_Tile_ID {
		return Unwrapped_Tile_ID{0, mln_style.canonical_tile_id_make(z, x, 0)}
	}
	tile_ids := [4]Unwrapped_Tile_ID{id(1, 0), id(2, 1), id(1, 1), id(2, 0)}
	render_tiles: [4]Render_Tile
	ids: [4]Overscaled_Tile_ID
	for tile_id, i in tile_ids {
		render_tiles[i] = render_tile_of_tile_id(
			tile_id,
			unwrapped_tile_id_overscale_to(tile_id, tile_id.canonical.z),
			false,
		)
		ids[i] = render_tile_overscaled_tile_id(&render_tiles[i])
	}
	defer for &render_tile in render_tiles {
		render_tile_destroy(&render_tile)
	}
	shows :: proc(kind: mln_style.Source_Kind) -> Contents {
		return dem_contents_make({}) if kind == .Raster_Dem else raster_contents_make(nil)
	}
	contents := [4]Contents {
		shows(kind),
		shows(kind),
		shows(kind),
		shows(.Raster if kind == .Raster_Dem else .Raster_Dem),
	}
	shown: [4]Maybe(Tile_Content)
	found: [4]Found_Tile
	for &content, i in contents {
		shown[i] = &content
		found[i] = {
			tile = i,
			view = View_Place_Own{},
		}
	}

	f: Encode
	encode_init(t, &f, context_)
	defer encode_destroy(&f)
	parameters, targets, stores := &f.parameters, &f.targets, encode_stores(&f)
	source := Frame_Source_Tiles {
		tiles     = render_tiles[:],
		contents  = shown[:],
		found     = found[:],
		occluders = nil,
	}
	// What the layer's update does with the tiles of its source.
	hosted := container_of(layer, Dynamic_Hosted, "render_layer")
	tile_map_set_tiles(&hosted.tiles, ids[:])
	render_layer_base_set_found(&hosted.base, {0, 4})

	expect_made :: proc(
		t: ^testing.T,
		tile_log: ^Tile_Log,
		made: []Unwrapped_Tile_ID,
		previous: []int,
		dropped: int,
		loc := #caller_location,
	) {
		testing.expectf(t, slice.equal(tile_log.made[:], made), "made %v", tile_log.made, loc = loc)
		testing.expectf(t, slice.equal(tile_log.previous[:], previous), "previous %v", tile_log.previous, loc = loc)
		testing.expect_value(t, tile_log.dropped, dropped, loc = loc)
		testing.expect_value(t, tile_log.valued, 3 if tile_log.targets else 2, loc = loc)
		clear(&tile_log.made)
		clear(&tile_log.previous)
	}
	draw :: render_layer_update_draws
	draw(layer, gpu, parameters, source, targets, stores)
	expect_made(t, &tile_log, tile_ids[:3], {0, 0, 0}, 0)
	testing.expect(t, slice.equal(tile_log.tiles[:], tile_ids[:]) && tile_log.targets)
	testing.expect_value(t, len(tile_log.picked), 0)
	draw(layer, gpu, parameters, source, targets, stores)
	expect_made(t, &tile_log, {}, {}, 0)

	// The second tile shows other contents, then the instance keeps nothing.
	contents[1] = shows(kind)
	draw(layer, gpu, parameters, source, targets, stores)
	expect_made(t, &tile_log, tile_ids[1:2], {2}, 1)
	tile_log.drops = true
	made_from, _ := tile_content_stamp(&contents[0], View_Place_Own{}, &render_tiles[0].mask).?
	changed := changed_buckets_default()
	defer changed_buckets_destroy(&changed)
	changed_buckets_mark(&changed, made_from.id, {paint = true})
	render_layer_mark_changed(layer, &changed)
	draw(layer, gpu, parameters, source, targets, stores)
	expect_made(t, &tile_log, tile_ids[:3], {1, 4, 3}, 4)
	tile_log.drops = false
	// The value was made with the change.
	prepare_cx := Dynamic_Prepare_Cx {
		tiles = &hosted.tiles,
	}
	testing.expect_value(t, dynamic_prepare_cx_take_tile_changes(&prepare_cx, ids[0]), Bucket_Changes{})

	// A drape of the first tile, by its own draws.
	draws := draws_default()
	defer draws_destroy(&draws)
	drape := Drape_Tile {
		tile   = ids[0],
		stores = stores,
	}
	render_layer_update_drape_draws(layer, gpu, parameters, source, drape, &draws)
	expect_made(t, &tile_log, {}, {}, 4)
	testing.expectf(
		t,
		slice.equal(tile_log.tiles[:], []Unwrapped_Tile_ID{tile_ids[0], tile_ids[1], tile_ids[3]}),
		"%v",
		tile_log.tiles,
	)
	testing.expect(t, !tile_log.targets && slice.equal(tile_log.picked[:], ids[:1]))

	// Another revision of the layer's paint resources makes the values again.
	prepares := tile_log.prepares
	hosted.paint_revision[0] += 1
	draw(layer, gpu, parameters, source, targets, stores)
	expect_made(t, &tile_log, tile_ids[:3], {5, 6, 7}, 7)
	testing.expect_value(t, tile_log.prepares, prepares + 1)

	// A query of the frame has the ground, but for a layer that is flat on it.
	// A layer the frame doesn't draw is asked nothing and keeps no value.
	ground: Terrain_Elevation
	hits: [dynamic]Tile_Feature
	render_layer_hit_frame(layer, &f.frame.transform.view, nil, &ground, &hits)
	testing.expect_value(t, [2]int{tile_log.queries, tile_log.grounded}, [2]int{1, 1})
	layer_type.config.terrain = On_Terrain_Flat{}
	render_layer_hit_frame(layer, &f.frame.transform.view, nil, &ground, &hits)
	testing.expect_value(t, [2]int{tile_log.queries, tile_log.grounded}, [2]int{2, 1})
	render_layer_set_renderable(layer, false)
	testing.expect_value(t, tile_log.dropped, 10)
	render_layer_hit_frame(layer, &f.frame.transform.view, nil, &ground, &hits)
	testing.expect_value(t, tile_log.queries, 2)
	render_layer_set_renderable(layer, true)
	tile_map_set_tiles(&hosted.tiles, ids[:])
	draw(layer, gpu, parameters, source, targets, stores)
	expect_made(t, &tile_log, tile_ids[:3], {0, 0, 0}, 10)
	prepares = tile_log.prepares

	// Without render passes, nothing is prepared; without found tiles, the
	// layer's values stay for when they are found again, until the layer drops
	// all that it draws.
	hosted.values.evaluated.render_passes = {}
	draw(layer, gpu, parameters, source, targets, stores)
	testing.expect_value(t, tile_log.prepares, prepares)
	render_layer_base_set_found(&hosted.base, {4, 4})
	draw(layer, gpu, parameters, source, targets, stores)
	testing.expect_value(t, tile_log.dropped, 10)
	draw(layer, gpu, parameters, nil, targets, stores)
	render_layer_remove_all_draws(layer)
	testing.expect_value(t, tile_log.dropped, 13)
	testing.expect_value(t, tile_log.prepares, prepares)
	testing.expect_value(t, resources_device_take_failure(&context_.device), nil)
}

// A tile's bucket is its group leader's, for each layer of the group, whose
// draws, radius and fade are those of the layer's own type; a tile whose build
// gives none, or fails, goes without.
@(test)
port__layer__dynamic__a_bucket_serves_the_layers_of_its_group :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, group_bucket)
}

group_bucket :: proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
	style_type := binder_style_type(t)
	defer support.arc_release(style_type)
	registry_ := style_registry_with(style_type)
	defer support.arc_release(registry_)
	parsed := expect_style_from_json(
		t,
		registry_,
		`{
			"version": 8,
			"sources": {},
			"layers": [
				{"id": "b", "type": "test:binder", "source": "s", "source-layer": "pts",
					"paint": {"radius": ["get", "r"]}},
				{"id": "cc", "type": "test:binder", "source": "s", "source-layer": "pts",
					"filter": ["has", "r"]}
			]
		}`,
	)
	defer mln_style.style_destroy(&parsed)
	tile_log: Tile_Log
	defer tile_log_destroy(&tile_log)
	make_type :: proc(
		style_type: ^mln_style.Dynamic_Style_Layer_Type,
		tile_log: ^Tile_Log,
		reads: bool,
	) -> ^Dynamic_Layer_Type {
		handler := support.arc_create(Tile_Handler{log = tile_log})
		handler.dynamic_layer_handler = {
			owner  = &handler.arc,
			vtable = &tile_handler_vtable,
		}
		config := Dynamic_Layer_Config {
			style = support.arc_clone(style_type),
		}
		config.reads_style_images = reads
		return dynamic_layer_type_create(config, &handler.dynamic_layer_handler)
	}
	layer_type, other := make_type(style_type, &tile_log, true), make_type(style_type, &tile_log, false)
	defer support.arc_release(layer_type)
	defer support.arc_release(other)
	erased := &layer_type.erased_layer_type
	first := dynamic_evaluated_layer_create(recover_layer(t, &parsed, "cc"), support.arc_clone(layer_type))
	defer support.arc_release(first)
	first.render_passes = {.Translucent}
	second := dynamic_evaluated_layer_create(recover_layer(t, &parsed, "b"), support.arc_clone(layer_type))
	defer support.arc_release(second)

	features := make([dynamic]Geo_Json_Feature)
	for name in ([]string{"x", "r", "r"}) {
		append(
			&features,
			Geo_Json_Feature {
				geometry = geo_types.Geometry(i16)(geo_types.point_make(i16(0), 0)),
				properties = mln_style.shared_property_map_create(value_object({{name, f64(1.0)}})),
				id = u64(1),
				destroy_p = mln_style.shared_property_map_release,
			},
		)
	}
	tile_data := Tile_Tile_Data(shared_geo_json_features_create(features))
	defer tile_tile_data_destroy(&tile_data)
	tile_layers := tile_layers_make(&tile_data)
	defer tile_layers_destroy(&tile_layers)
	bucket_parameters := Bucket_Parameters {
		tile_id                 = overscaled_tile_id_make(5, 0, mln_style.canonical_tile_id_make(5, 0, 0)),
		mode                    = .Continuous,
		pixel_ratio             = 1.0,
		subdivision_granularity = mln_style.SUBDIVISION_GRANULARITY_SETTING_NONE,
		world                   = mln_style.style_world(&parsed),
	}
	defer mln_style.world_mapping_destroy(&bucket_parameters.world)
	filter_groups := filter_groups_default()
	defer filter_groups_destroy(&filter_groups)
	needed := dependencies_default()
	defer dependencies_destroy(&needed)
	parameters := Layout_Parameters {
		bucket_parameters           = &bucket_parameters,
		tile_layers                 = &tile_layers,
		layer_resource_dependencies = &needed.layer_resources,
		filter_groups               = &filter_groups,
	}
	group := []^Erased_Evaluated_Layer {
		&first.erased_evaluated_layer,
		&second.erased_evaluated_layer,
		&first.erased_evaluated_layer,
	}
	available: mln_style.Sorted_Set(string)

	// A feature that a transform dropped isn't laid out.
	{
		edits := support.arc_create(
			transformed_features_from_edits(
				slice.clone_to_dynamic([]Transformed_Features_Edit{{1, Feature_Edit_Dropped{}}}),
			),
			transformed_features_destroy,
		)
		edited := tile_layers_with_edits(&tile_layers, edits)
		defer tile_layers_destroy(&edited)
		clear(&tile_log.selected)
		dropped_parameters := parameters
		dropped_parameters.tile_layers = &edited
		layout, err := erased_layer_type_create_layout(erased, group, dropped_parameters)
		if !testing.expect(t, err == nil && layout != nil) {
			return
		}
		tile_log.builds = .Nothing
		built: Built
		defer built_destroy(&built)
		err = erased_layout_build(layout, nil, &edited, &built, &bucket_parameters, &available, true)
		testing.expect(t, err == nil)
		testing.expectf(t, slice.equal(tile_log.selected[:], []int{2}), "%v", tile_log.selected)
	}
	for id in tile_log.layers {
		delete(id)
	}
	clear(&tile_log.layers)

	for outcome in Build_Outcome {
		tile_log.builds = outcome
		clear(&tile_log.selected)
		logs := log_capture_make()
		defer log_capture_destroy(&logs)
		context.logger = logs.logger
		built := Built {
			buckets            = layout_buckets_with_capacity(2),
			feature_index      = feature_index_builder_make(nil),
			image_dependencies = make(Image_Dependencies),
		}
		defer built_destroy(&built)
		layout, err := erased_layer_type_create_layout(erased, group, parameters)
		if !testing.expect(t, err == nil && layout != nil) {
			return
		}
		err = erased_layout_build(layout, nil, &tile_layers, &built, &bucket_parameters, &available, true)
		testing.expect(t, err == nil)
		testing.expectf(t, slice.equal(tile_log.selected[:], []int{1, 2}), "%v", tile_log.selected)
		testing.expect(t, tile_log.reads)
		failed := log_capture_count(
			&logs,
			.Error,
			LOG_TARGET_PARSE_TILE,
			"plugin layer tile geometry build failed layer_type=test:binder tile_id=5/0/0=>5 error=broken tile",
		)
		testing.expect_value(t, failed, 1 if outcome == .Error else 0)
		if outcome != .Bucket {
			testing.expect_value(t, len(built.buckets.buckets), 0)
			continue
		}

		testing.expect(t, slice.equal(tile_log.layers[:], []string{"cc", "b", "cc"}))
		testing.expect_value(t, len(built.buckets.buckets), 1)
		bucket := erased_bucket_downcast_ref(Dynamic_Bucket, layout_buckets_bucket(&built.buckets, 0))
		if !testing.expect(t, bucket != nil) {
			return
		}
		testing.expect_value(t, bucket.bucket_leader_id, "cc")
		testing.expect_value(t, len(bucket.binders.layers), 2)
		testing.expect(t, layer_binders_get(&bucket.binders, "b") != nil)
		testing.expect(t, layer_binders_get(&bucket.binders, "cc") != nil)

		contents := Contents(
			&Geometry_Contents {
				result = {layer_render_data = built.buckets},
				bucket_geometry = bucket_geometry_default(),
			},
		)
		geometry := contents_geometry(&contents)
		defer bucket_geometry_destroy(&geometry.bucket_geometry)
		testing.expect_value(t, erased_layer_type_query_radius(erased, geometry, group[0]), 32.0)
		testing.expect_value(t, erased_layer_type_query_radius(erased, geometry, group[1]), 31.0)
		testing.expect_value(t, erased_layer_type_tile_fade(erased, group[0]), 2)
		testing.expect_value(t, erased_layer_type_query_radius(&other.erased_layer_type, geometry, group[0]), 0.0)

		// A layer of the type draws the bucket, one of another type nothing.
		f: Encode
		encode_init(t, &f, context_)
		defer encode_destroy(&f)
		style := recover_layer(t, &parsed, "cc")
		defer support.arc_release(style)
		id := Unwrapped_Tile_ID{0, mln_style.canonical_tile_id_make(5, 0, 0)}
		tiles := [1]Render_Tile{render_tile_of_tile_id(id, bucket_parameters.tile_id, false)}
		defer render_tile_destroy(&tiles[0])
		index, _ := built.buckets.layers["cc"]
		source := Frame_Source_Tiles {
			tiles     = tiles[:],
			contents  = {&contents},
			found     = {{tile = 0, view = index}},
			occluders = nil,
		}
		types := [2]^Dynamic_Layer_Type{layer_type, other}
		for &type, i in types {
			layer := erased_layer_type_create_render_layer(&type.erased_layer_type, &style.erased_layer_style)
			defer render_layer_destroy(layer)
			evaluation := mln_style.property_evaluation_parameters_make(5.0)
			render_layer_evaluate(layer, &evaluation)
			hosted := container_of(layer, Dynamic_Hosted, "render_layer")
			tile_map_set_tiles(&hosted.tiles, {bucket_parameters.tile_id})
			render_layer_base_set_found(&hosted.base, {0, 1})
			clear(&tile_log.made)
			render_layer_update_draws(layer, gpu, &f.parameters, source, &f.targets, encode_stores(&f))
			testing.expect_value(t, len(tile_log.made), 1 - i)
			testing.expect_value(t, tile_log.valued, 1 - i)
			if i != 0 {
				continue
			}

			// A change of the bucket retires no value, but the instance sees it.
			changed := changed_buckets_default()
			defer changed_buckets_destroy(&changed)
			bucket_id := erased_bucket_id(layout_buckets_bucket(&built.buckets, 0))
			changed_buckets_mark(&changed, bucket_id, {paint = true})
			render_layer_mark_changed(layer, &changed)
			cx := Dynamic_Prepare_Cx {
				tiles = &hosted.tiles,
			}
			testing.expect(t, dynamic_prepare_cx_take_tile_changes(&cx, bucket_parameters.tile_id).paint)
			testing.expect(t, !dynamic_prepare_cx_take_tile_changes(&cx, bucket_parameters.tile_id).paint)
			// The resources held for it make the value again when they change.
			resource := support.arc_create(
				layer_resource_make(support.arc_clone(layer_type), 1, strings.clone("https://a/x")),
				layer_resource_destroy,
			)
			sync.atomic_store_explicit(&resource.revision, 1, .Seq_Cst)
			append(&bucket.held, resource)
			clear(&tile_log.made)
			render_layer_update_draws(layer, gpu, &f.parameters, source, &f.targets, encode_stores(&f))
			testing.expect_value(t, len(tile_log.made), 1)
		}
	}
}

// A layer type without a source draws the tiles its instance picks, whose
// values it keeps by itself, and nothing when it picks none; in a drape, the
// drape's. It stands on terrain only where the frame has ground and its type
// stands there.
@(test)
port__layer__dynamic__a_layer_without_a_source_draws_the_tiles_it_picks :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, picked_tiles)
}

picked_tiles :: proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
	style_type, type_err := mln_style.dynamic_style_layer_type_create(
		mln_style.Dynamic_Layer_Desc {
			info = mln_style.Layer_Type_Info{name = "test:picks", source = .None, from_json = true},
		},
	)
	testing.expect(t, type_err == nil)
	defer support.arc_release(style_type)
	registry_ := style_registry_with(style_type)
	defer support.arc_release(registry_)
	parsed := expect_style_from_json(
		t,
		registry_,
		`{"version": 8, "sources": {}, "layers": [{"id": "p", "type": "test:picks"}]}`,
	)
	defer mln_style.style_destroy(&parsed)
	style := recover_layer(t, &parsed, "p")
	defer support.arc_release(style)
	tile_log := Tile_Log {
		fills = true,
	}
	defer tile_log_destroy(&tile_log)
	handler := support.arc_create(Tile_Handler{log = &tile_log})
	handler.dynamic_layer_handler = {
		owner  = &handler.arc,
		vtable = &tile_handler_vtable,
	}
	config := Dynamic_Layer_Config {
		style = support.arc_clone(style_type),
	}
	config.terrain = On_Terrain_Drapes{}
	config.picks_tiles = true
	layer_type := dynamic_layer_type_create(config, &handler.dynamic_layer_handler)
	defer support.arc_release(layer_type)
	layer := erased_layer_type_create_render_layer(&layer_type.erased_layer_type, &style.erased_layer_style)
	defer render_layer_destroy(layer)
	evaluation := mln_style.property_evaluation_parameters_make(3.0)
	render_layer_evaluate(layer, &evaluation)
	base := render_layer_base(layer)
	f: Encode
	encode_init(t, &f, context_)
	defer encode_destroy(&f)
	found: [dynamic]Found_Tile
	update_parameters := Layer_Update_Parameters {
		placements = &f.placements,
		found      = &found,
	}
	draw :: proc(layer: ^Render_Layer, gpu: ^mln_gfx.Gpu, f: ^Encode) {
		render_layer_update_draws(layer, gpu, &f.parameters, nil, &f.targets, encode_stores(f))
	}

	id :: proc(x: u32) -> Overscaled_Tile_ID {
		return overscaled_tile_id_make(3, 0, mln_style.canonical_tile_id_make(3, x, 0))
	}
	tile_log.picks, tile_log.bounds = {id(2), id(1)}, [2]f32{4.0, 3.0}
	render_layer_update(layer, &update_parameters)
	testing.expect_value(t, base.elevation_bounds, [2]f32{3.0, 4.0})
	testing.expect_value(t, render_layer_found(layer), nil)
	draw(layer, gpu, &f)
	testing.expect(t, slice.equal(tile_log.picked[:], []Overscaled_Tile_ID{id(1), id(2)}))
	testing.expect_value(t, [2]int{tile_log.prepares, tile_log.last}, [2]int{1, 2})
	draw(layer, gpu, &f)
	testing.expect_value(t, [2]int{tile_log.prepares, tile_log.last}, [2]int{2, 2})
	tile_log.drops = true
	draw(layer, gpu, &f)
	testing.expect_value(t, [2]int{tile_log.prepares, tile_log.last}, [2]int{3, 4})
	tile_log.drops = false

	// Neither tiles nor bounds.
	tile_log.picks, tile_log.bounds = nil, nil
	render_layer_update(layer, &update_parameters)
	testing.expect_value(t, base.elevation_bounds, [2]f32{0.0, 0.0})
	draw(layer, gpu, &f)
	testing.expect_value(t, [2]int{tile_log.prepares, tile_log.last}, [2]int{3, 4})
	testing.expect_value(t, tile_log.dropped, 4)

	draws := draws_default()
	defer draws_destroy(&draws)
	drape := Drape_Tile {
		tile   = id(5),
		tiles  = {id(5), id(6)},
		stores = encode_stores(&f),
	}
	render_layer_update_drape_draws(layer, gpu, &f.parameters, nil, drape, &draws)
	testing.expect(t, slice.equal(tile_log.picked[:], []Overscaled_Tile_ID{id(5)}))
	testing.expect_value(t, [2]int{tile_log.prepares, tile_log.last}, [2]int{4, 5})

	// The variant of its draws, which a layer without render passes has too.
	container_of(layer, Dynamic_Hosted, "render_layer").values.evaluated.render_passes = {}
	terrain := &layer_type.config.terrain
	terrain^ = Render_Layer_Ground_Depth.None
	draw(layer, gpu, &f)
	testing.expect_value(t, base.projection_variant, mln_gfx.Projection_Variant.Mercator)
	f.parameters.ground = support.arc_create(Frame_Ground{})
	draw(layer, gpu, &f)
	testing.expect_value(t, base.projection_variant, mln_gfx.Projection_Variant.Terrain)
	terrain^ = On_Terrain_Drapes{}
	render_layer_update_drape_draws(layer, gpu, &f.parameters, nil, drape, &draws)
	testing.expect_value(t, base.projection_variant, mln_gfx.Projection_Variant.Mercator)
	draw(layer, gpu, &f)
	testing.expect_value(t, base.projection_variant, mln_gfx.Projection_Variant.Mercator)
	testing.expect_value(t, len(found), 0)
	testing.expect_value(t, resources_device_take_failure(&context_.device), nil)
}

// A drawn layer holds the files its paint names, each by its slot, and lets go
// of them once it isn't drawn.
@(test)
port__layer__dynamic__a_drawn_layer_holds_the_files_its_paint_names :: proc(t: ^testing.T) {
	testkit.begin(t)
	properties: [4]mln_style.Dynamic_Property_Desc
	for name, i in ([4]string{"plain", "missing", "skin", "sky"}) {
		properties[i] = {
			name = strings.clone(name),
			scope = .Paint,
			default = strings.clone(""),
			resource = mln_style.Resource_Spec{usage = {.Draw}, kind = u32(10 + i)},
		}
	}
	properties[0].resource = nil
	style_type := style_type_of(t, "test:paint-files", properties[:])
	defer support.arc_release(style_type)
	registry_ := style_registry_with(style_type)
	defer support.arc_release(registry_)
	parsed := expect_style_from_json(
		t,
		registry_,
		`{"version": 8, "sources": {}, "layers": [{"id": "f", "type": "test:paint-files", "source": "s",
			"paint": {"plain": "https://a/plain", "skin": "https://a/skin", "sky": "https://a/sky"}}]}`,
	)
	defer mln_style.style_destroy(&parsed)
	style := recover_layer(t, &parsed, "f")
	defer support.arc_release(style)
	layer_type := plain_layer_type(style_type)
	defer support.arc_release(layer_type)
	layer := erased_layer_type_create_render_layer(&layer_type.erased_layer_type, &style.erased_layer_style)
	defer render_layer_destroy(layer)
	evaluation := mln_style.property_evaluation_parameters_make(3.0)
	render_layer_evaluate(layer, &evaluation)

	Held :: struct {
		t:     ^testing.T,
		type:  ^Dynamic_Layer_Type,
		calls: int,
	}
	held := Held{t, layer_type, 0}
	hold := support.Closure(
		proc(env: rawptr, layer_type: ^Dynamic_Layer_Type, resources: []Draw_Resource_Ref) -> Held_Resources,
	) {
		call = proc(env: rawptr, layer_type: ^Dynamic_Layer_Type, resources: []Draw_Resource_Ref) -> Held_Resources {
			self := (^Held)(env)
			self.calls += 1
			testing.expect(self.t, layer_type == self.type)
			expected := []Draw_Resource_Ref {
				{kind = 12, url = "https://a/skin", origin = .Style},
				{kind = 13, url = "https://a/sky", origin = .Style},
			}
			if testing.expect_value(self.t, len(resources), len(expected)) {
				for &resource, i in expected {
					testing.expect(self.t, draw_resource_ref_equal(&resource, &resources[i]))
				}
			}
			loading := support.arc_create(
				layer_resource_make(support.arc_clone(layer_type), 12, strings.clone(resources[0].url)),
				layer_resource_destroy,
			)
			held: Held_Resources
			append(&held, loading)
			return held
		},
		env = &held,
	}
	testing.expect(t, !render_layer_update_paint_resources(layer, true, false, hold), "one still loads")
	hosted := container_of(layer, Dynamic_Hosted, "render_layer")
	testing.expectf(t, slice.equal(hosted.paint_resources.slots[:], []u32{2, 3}), "%v", hosted.paint_resources.slots)
	revision := render_layer_paint_resources_revision(layer)
	testing.expect(t, !render_layer_update_paint_resources(layer, true, false, hold))
	testing.expect_value(t, held.calls, 1)
	testing.expect_value(t, render_layer_paint_resources_revision(layer), revision)
	testing.expect(
		t,
		render_layer_update_paint_resources(layer, false, false, hold),
		"an undrawn layer waits for none",
	)
	testing.expect_value(t, held.calls, 1)
	testing.expect_value(t, len(hosted.paint_resources.slots), 0)
}

// Each entry of a keyed map property has its own stream, which only its feature
// state rewrites, and a draw selects the entry of its property's key.
@(test)
port__layer__dynamic__feature_state_rewrites_only_the_entries_that_read_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	properties: [2]mln_style.Dynamic_Property_Desc
	for name, i in ([2]string{"sizes", "widths"}) {
		inner := new(mln_style.Dynamic_Default)
		inner^ = f32(1.0)
		properties[i] = {
			name        = strings.clone(name),
			scope       = .Paint,
			data_driven = true,
			default     = inner,
			attribute   = "a_size" if i == 0 else "a_width",
			transitions = true,
		}
	}
	style_type := style_type_of(t, "test:maps", properties[:])
	defer support.arc_release(style_type)
	registry_ := style_registry_with(style_type)
	defer support.arc_release(registry_)
	parsed := expect_style_from_json(
		t,
		registry_,
		`{
			"version": 8,
			"sources": {},
			"layers": [{"id": "k", "type": "test:maps", "source": "s", "paint": {
				"sizes": {"door": ["get", "d"],
					"wheel": ["case", ["boolean", ["feature-state", "on"], false], 9, ["get", "d"]]},
				"widths": {"door": ["get", "w"]}
			}}]
		}`,
	)
	defer mln_style.style_destroy(&parsed)
	dyn_style := recover_layer(t, &parsed, "k")
	defer support.arc_release(dyn_style)
	evaluated := evaluate_at_zoom_4(style_type, dyn_style)
	defer mln_style.dynamic_evaluated_paint_destroy(&evaluated)
	binders := dynamic_paint_binders_make_for_type(style_type, &evaluated, 4.0)
	defer dynamic_paint_binders_destroy(&binders)
	testing.expect(t, dynamic_paint_binders_depends_on_feature_state(&binders))

	props := value_object({{"d", f64(5.0)}, {"w", f64(6.0)}})
	feature := Stub_Feature {
		geometry_tile_feature = {vtable = &stub_feature_vtable},
		id = u64(7),
		props = property_map_clone(&props),
	}
	defer stub_feature_destroy(&feature)
	canonical := mln_style.canonical_tile_id_make(4, 0, 0)
	world := mln_style.style_world(&parsed)
	defer mln_style.world_mapping_destroy(&world)
	positions: Image_Positions
	no_section: mln_style.Expression_Value = mln_style.Expression_Value_Null{}
	dynamic_paint_binders_populate(
		&binders,
		&Populate_Context {
			feature = &feature.geometry_tile_feature,
			length = 1,
			pattern_positions = &positions,
			canonical = &canonical,
			world = &world,
			formatted_section = &no_section,
		},
	)
	tile_data := point_tile_data(props, 7)
	defer tile_tile_data_destroy(&tile_data)
	tile_layer := points_layer(t, &tile_data)
	defer tile_layer_destroy(&tile_layer)
	states := feature_states("7", value_object({{"on", true}}))
	defer feature_states_destroy_all(&states)
	dynamic_paint_binders_feature_state(&binders, &states, &tile_layer)

	// The streams: the scalar one, then each entry's, with its first float.
	Visited :: struct {
		depends: [dynamic]bool,
		values:  [dynamic]f32,
	}
	first_float :: proc(buffer: ^Interleaved_Vertex_Buffer) -> (value: f32) {
		data := geometry_list_data(&buffer.shared_vertex_vector)
		copy(slice.bytes_from_ptr(&value, size_of(value)), data)
		return value
	}
	visited := Visited {
		depends = make([dynamic]bool, context.temp_allocator),
		values  = make([dynamic]f32, context.temp_allocator),
	}
	dynamic_paint_binders_visit_vertices(&binders, {
		call = proc(env: rawptr, vertices: ^Interleaved_Vertex_Buffer, depends: bool) {
			self := (^Visited)(env)
			append(&self.depends, depends)
			append(&self.values, first_float(vertices))
		},
		env = &visited,
	})
	testing.expectf(t, slice.equal(visited.depends[:], []bool{false, false, true, false}), "%v", visited.depends)
	testing.expectf(t, slice.equal(visited.values[:], []f32{0.0, 5.0, 9.0, 6.0}), "%v", visited.values)

	// What `resolve_vertices`, which gives nothing, is asked for.
	asked := Visited {
		depends = make([dynamic]bool, context.temp_allocator),
		values  = make([dynamic]f32, context.temp_allocator),
	}
	attributes := dynamic_paint_binders_paint_with_keys(
		&binders,
		style_type,
		&evaluated,
		{{1, "door"}, {0, "wheel"}},
		proc(
			buffer: ^Interleaved_Vertex_Buffer,
			depends_on_feature_state: bool,
			self: ^Visited,
		) -> (
			vertices: Vertex_Buffer,
			ok: bool,
		) {
			append(&self.depends, depends_on_feature_state)
			append(&self.values, first_float(buffer))
			return
		},
		&asked,
	)
	defer paint_attributes_destroy(&attributes)
	testing.expectf(t, slice.equal(asked.depends[:], []bool{true, false}), "%v", asked.depends)
	testing.expectf(t, slice.equal(asked.values[:], []f32{9.0, 6.0}), "%v", asked.values)
	testing.expect_value(t, len(attributes.extra_vertices), 0)
}

// A layer's update finds, of its source's tiles, what its type draws of each,
// in its type's order.
@(test)
port__layer__dynamic__an_update_finds_what_its_type_draws :: proc(t: ^testing.T) {
	testkit.begin(t)
	for kind in ([]mln_style.Source_Kind{.Raster, .Raster_Dem}) {
		style_type, type_err := mln_style.dynamic_style_layer_type_create(
			mln_style.Dynamic_Layer_Desc {
				info = mln_style.Layer_Type_Info{name = "test:finds", source = kind, from_json = true},
			},
		)
		testing.expect(t, type_err == nil)
		defer support.arc_release(style_type)
		registry_ := style_registry_with(style_type)
		defer support.arc_release(registry_)
		parsed := expect_style_from_json(
			t,
			registry_,
			`{"version": 8, "sources": {}, "layers": [{"id": "t", "type": "test:finds", "source": "s"}]}`,
		)
		defer mln_style.style_destroy(&parsed)
		style := recover_layer(t, &parsed, "t")
		defer support.arc_release(style)
		layer_type := plain_layer_type(style_type)
		defer support.arc_release(layer_type)
		layer := erased_layer_type_create_render_layer(&layer_type.erased_layer_type, &style.erased_layer_style)
		defer render_layer_destroy(layer)

		source := Tile_Source{}
		defer {
			support.destroy_list(&source.render_tiles, render_tile_destroy)
			delete(source.order_by_id)
		}
		for x in u32(0) ..< 4 {
			id := Unwrapped_Tile_ID{0, mln_style.canonical_tile_id_make(2, x, 0)}
			append(&source.render_tiles, render_tile_of_tile_id(id, unwrapped_tile_id_overscale_to(id, 2), false))
		}
		append(&source.order_by_id, 3, 0, 2, 1)
		render_source := Render_Source(source)
		contents := [3]Contents{raster_contents_make(nil), dem_contents_make({}), Contents_Empty{}}
		shown := [4]Maybe(Tile_Content){&contents[0], &contents[1], &contents[2], nil}
		placements: Placements
		found := make([dynamic]Found_Tile)
		defer delete(found)
		append(&found, Found_Tile{tile = 9})
		parameters := Layer_Update_Parameters {
			source     = &render_source,
			contents   = shown[:],
			placements = &placements,
			found      = &found,
		}
		render_layer_update(layer, &parameters)
		testing.expect_value(t, render_layer_found(layer), Maybe(support.Range(int))(support.Range(int){1, 5}))
		drawn := 0 if kind == .Raster else 1
		for index, i in ([4]int{3, 0, 2, 1}) {
			testing.expect_value(t, found[1 + i].tile, index)
			testing.expect_value(t, found[1 + i].view != nil, index == drawn)
		}
		hosted := container_of(layer, Dynamic_Hosted, "render_layer")
		for &tile in source.render_tiles {
			_, listed := tile_map_entry(&hosted.tiles, render_tile_overscaled_tile_id(&tile))
			testing.expect(t, listed)
		}
	}
}
