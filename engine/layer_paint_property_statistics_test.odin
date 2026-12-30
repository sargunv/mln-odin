#+test
#+private file
package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

@(test)
layer__paint_property_statistics__tests__tracks_min_and_max_ignoring_nan :: proc(t: ^testing.T) {
	testkit.begin(t)
	stats := Paint_Property_Statistics(f32){}
	testing.expect_value(t, stats.min, nil)
	testing.expect_value(t, stats.max, nil)

	paint_property_statistics_add(&stats, math.nan_f32())
	testing.expect_value(t, stats.min, nil)
	testing.expect_value(t, stats.max, nil)

	paint_property_statistics_add(&stats, -5.0)
	paint_property_statistics_add(&stats, 20.0)
	paint_property_statistics_add(&stats, -30.0)
	paint_property_statistics_add(&stats, math.nan_f32())
	testing.expect_value(t, stats.min, -30.0)
	testing.expect_value(t, stats.max, 20.0)
}

// The binders that keep the statistics.

// A point feature of the id 7 whose one property, "v", is `value`.
Value_Feature :: struct {
	geometry_tile_feature: mln_style.Geometry_Tile_Feature,
	value:                 mln_style.Value_Ref,
}

@(rodata)
value_feature_vtable := mln_style.Geometry_Tile_Feature_VTable {
	feature_type = proc(f: ^mln_style.Geometry_Tile_Feature) -> mln_style.Feature_Type {return .Point},
	value_ref = proc(f: ^mln_style.Geometry_Tile_Feature, key: string) -> (value: mln_style.Value_Ref, ok: bool) {
		return container_of(f, Value_Feature, "geometry_tile_feature").value, key == "v"
	},
	id = proc(f: ^mln_style.Geometry_Tile_Feature, _: runtime.Allocator) -> mln_style.Identifier {return u64(7)},
}

// The property that evaluates the expression `text` for each feature, with
// `default` where it gives no value. Takes ownership of `default`; free the
// result with `mln_style.evaluated_destroy`.
per_feature :: proc($T: typeid, text: string, default: T) -> mln_style.Evaluated(T) {
	json, json_err := serde_json.from_str(text)
	defer serde_json.value_destroy(&json)
	fmt.assertf(json_err == nil, "%s", text)
	ctx := mln_style.parsing_context_make(mln_style.functions_with_builtins())
	defer mln_style.parsing_context_destroy(&ctx)
	convertible := mln_style.convertible_from_t(&json)
	expr, ok := mln_style.parsing_context_parse_expression(&ctx, &convertible, nil)
	fmt.assertf(ok, "%s: %s", text, mln_style.parsing_context_combined_errors(&ctx, context.temp_allocator))
	return mln_style.Evaluated_Per_Feature(T) {
		expression = mln_style.property_expression_make(T, expr),
		default = default,
	}
}

// What a binder is populated with but for the feature and its vertices.
Cx :: struct {
	canonical: mln_style.Canonical_Tile_ID,
	world:     mln_style.World_Mapping,
	section:   mln_style.Expression_Value,
	positions: Image_Positions,
}

// Appends the vertices of a feature up to `length` to `buffer`, where `bases`
// write its values, as `Paint_Binders_Type.populate` does, with `value` as its property "v".
populate :: proc(
	bases: []^Paint_Property_Binder_Base,
	buffer: ^Interleaved_Vertex_Buffer,
	cx: ^Cx,
	index, length: int,
	value: mln_style.Value_Ref,
	patterns: ^Pattern_Dependency = nil,
) {
	feature := Value_Feature{{&value_feature_vtable}, value}
	data := geometry_list_values(&buffer.shared_vertex_vector)
	resize(data, len(data) + (length - buffer.vertex_count) * buffer.stride)
	populate_cx := Populate_Context {
		feature              = &feature.geometry_tile_feature,
		length               = length,
		index                = index,
		pattern_positions    = &cx.positions,
		pattern_dependencies = patterns,
		canonical            = &cx.canonical,
		world                = &cx.world,
		formatted_section    = &cx.section,
	}
	for base in bases {
		paint_property_binder_base_populate(base, buffer, &populate_cx)
	}
	buffer.vertex_count = length
}

expect_floats :: proc(t: ^testing.T, buffer: ^Interleaved_Vertex_Buffer, want: []f32, loc := #caller_location) {
	data := geometry_list_data(&buffer.shared_vertex_vector)
	testing.expectf(
		t,
		slice.equal(data, slice.to_bytes(want)),
		"got % x, want % x",
		data,
		slice.to_bytes(want),
		loc = loc,
	)
}

@(test)
port__layer__paint_property_binder__packs_values_into_the_attribute_floats :: proc(t: ^testing.T) {
	testkit.begin(t)
	red := mln_style.Color{1, 0, 0, 1}
	blue := mln_style.Color{0, 0, 1, 0.5}
	testing.expect_value(t, binder_value_attribute_value(red), [2]f32{65280, 255})
	testing.expect_value(t, binder_value_attribute_value(mln_style.COLOR_NONE), [2]f32{-1, -1})
	testing.expect_value(t, binder_value_zoom_stop_values(red, blue), [4]f32{65280, 255, 0, 127 * 256 + 127})
	testing.expect_value(t, binder_value_zoom_stop_values(f32(1), f32(2)), [4]f32{1, 2, 0, 0})
	testing.expect_value(t, binder_value_zoom_stop_values([2]f32{1, 2}, [2]f32{3, 4}), [4]f32{1, 2, 3, 4})
	testing.expect_value(t, binder_value_zoom_stop_values(false, true), [4]f32{0, 1, 0, 0})
	// The shorter way around.
	from, to := mln_style.rotation_make(350), mln_style.rotation_make(10)
	testing.expect_value(t, binder_value_zoom_stop_values(from, to), [4]f32{350, 370, 0, 0})
	testing.expect_value(t, binder_value_zoom_stop_values(to, from), [4]f32{10, -10, 0, 0})
}

@(test)
port__layer__paint_property_binder__a_constant_has_no_vertices :: proc(t: ^testing.T) {
	testkit.begin(t)
	property := mln_style.Evaluated(f32)(mln_style.Faded(f32){1, 3})
	binder := paint_property_binder_make(f32, &property, 5)
	defer paint_property_binder_destroy(&binder)
	buffer: Interleaved_Vertex_Buffer
	base := &binder.paint_property_binder_base
	paint_property_binder_base_set_interleaved(base, &buffer)
	testing.expect_value(t, buffer.stride, 0)
	testing.expect_value(t, paint_property_binder_max(&binder), 3)
	testing.expect_value(t, paint_property_binder_data_min(&binder), nil)
	testing.expect_value(t, paint_property_binder_interpolation_factor(&binder, 5.5), 0)
	testing.expect(t, !paint_property_binder_base_depends_on_feature_state(base))
	testing.expect_value(t, paint_property_binder_base_binder_vertex_count(base, &buffer), 0)
	_, _, placed := paint_property_binder_base_attribute(base, &buffer, 0)
	testing.expect(t, !placed)
}

@(test)
port__layer__paint_property_binder__places_and_writes_source_and_composite_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	constant := per_feature(f32, `["number", ["get", "v"]]`, 9)
	defer mln_style.evaluated_destroy(&constant)
	zoomed := per_feature(f32, `["interpolate", ["linear"], ["zoom"], 5, 0, 7, ["number", ["get", "v"]]]`, 9)
	defer mln_style.evaluated_destroy(&zoomed)
	labels := per_feature(string, `["to-string", ["get", "v"]]`, "")
	defer mln_style.evaluated_destroy(&labels)

	source := paint_property_binder_make(f32, &constant, 5)
	defer paint_property_binder_destroy(&source)
	composite := paint_property_binder_make(f32, &zoomed, 5)
	defer paint_property_binder_destroy(&composite)
	variants := enum_paint_property_binder_make(&labels, 5, {"2", "4"}, 5)
	defer enum_paint_property_binder_destroy(&variants)

	buffer := interleaved_vertex_buffer_default()
	defer interleaved_vertex_buffer_destroy(&buffer)
	bases := [3]^Paint_Property_Binder_Base {
		&source.paint_property_binder_base,
		&composite.paint_property_binder_base,
		&variants.paint_property_binder_base,
	}
	for base in bases {
		paint_property_binder_base_set_interleaved(base, &buffer)
	}
	// The source function keeps room for both zoom stops, the enum doesn't.
	testing.expect_value(t, buffer.stride, 20)

	cx: Cx
	populate(bases[:], &buffer, &cx, 0, 2, f64(4))
	// Without a number to read a value is the default, but for the composite one at
	// zoom 5, its first stop, which reads none.
	populate(bases[:], &buffer, &cx, 1, 3, "none")
	expect_floats(t, &buffer, {4, 0, 0, 2, 1, 4, 0, 0, 2, 1, 9, 0, 0, 9, 5})

	testing.expect_value(t, paint_property_binder_max(&source), 9)
	testing.expect_value(t, paint_property_binder_data_min(&source), 4)
	testing.expect_value(t, paint_property_binder_max(&composite), 9)
	testing.expect_value(t, paint_property_binder_data_min(&composite), 0)
	testing.expect_value(t, paint_property_binder_interpolation_factor(&source, 5.5), 0)
	testing.expect_value(t, paint_property_binder_interpolation_factor(&composite, 5.5), 0.5)
	testing.expect_value(t, paint_property_binder_interpolation_factor(&composite, 9), 1)
	testing.expect_value(t, paint_property_binder_interpolation_factor(&composite, 4), 0)
	testing.expect_value(t, enum_paint_property_binder_interpolation_factor(&variants, 5.5), 0)

	read: [dynamic]Vertex_Attribute
	defer delete(read)
	uniforms: Uniforms
	names := [3]string{"a", "b", "c"}
	for base, i in bases {
		bind_paint_property(base, &buffer, names[i:][:1], false, &read, &uniforms)
	}
	testing.expect(t, slice.equal(read[:], []Vertex_Attribute{{"a", .Float, 0}, {"b", .Float2, 8}, {"c", .Float, 16}}))
	testing.expect_value(t, uniforms.len, 0)
}

@(test)
port__layer__paint_property_binder__rewrites_the_values_that_read_feature_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	property := per_feature(f32, `["number", ["feature-state", "s"], ["get", "v"], 1]`, 0)
	defer mln_style.evaluated_destroy(&property)
	binder := paint_property_binder_make(f32, &property, 5)
	defer paint_property_binder_destroy(&binder)
	base := &binder.paint_property_binder_base
	testing.expect(t, paint_property_binder_base_depends_on_feature_state(base))

	buffer := interleaved_vertex_buffer_default()
	defer interleaved_vertex_buffer_destroy(&buffer)
	paint_property_binder_base_set_interleaved(base, &buffer)
	cx: Cx
	populate({base}, &buffer, &cx, 0, 2, f64(4))
	populate({base}, &buffer, &cx, 1, 3, f64(5))
	expect_floats(t, &buffer, {4, 0, 4, 0, 5, 0})

	features := [2]Geo_Json_Feature{{id = u64(7)}, {id = u64(7)}}
	layer_ := Tile_Layer(Tile_Layer_Features{features = features[:]})
	states := make(Feature_States)
	defer delete(states)
	state := mln_style.sorted_map_make(string, mln_style.Feature_Value, nil, nil)
	defer mln_style.sorted_map_destroy(&state)
	mln_style.sorted_map_insert(&state, "s", 6.0)
	states["7"] = state
	paint_property_binder_base_update_vectors(base, &buffer, &states, &layer_)
	expect_floats(t, &buffer, {6, 0, 6, 0, 6, 0})
	testing.expect_value(t, paint_property_binder_max(&binder), 6)
}

// The columns of an interrupted transition mix each row's value, take the
// progress of a later frame, and cross the wire. An end that settled needs the
// features again.
@(test)
port__layer__paint_property_binder__an_animated_binder_mixes_its_columns :: proc(t: ^testing.T) {
	testkit.begin(t)
	Transition :: mln_style.Evaluated_Transition(f32)
	// From 0 to the feature's value to its state or 1.
	make_value :: proc(first, second: f32) -> mln_style.Evaluated(f32) {
		interrupted := new_clone(
			Transition{f32(0), per_feature(f32, `["number", ["get", "v"]]`, 9), first, 5},
			context.allocator,
		)
		to := per_feature(f32, `["number", ["feature-state", "s"], 1]`, 0)
		return new_clone(Transition{interrupted, to, second, 5})
	}
	value := make_value(0.5, 0)
	defer mln_style.evaluated_destroy(&value)
	binder := paint_property_binder_make(f32, &value, 5)
	defer paint_property_binder_destroy(&binder)
	base := &binder.paint_property_binder_base

	buffer := interleaved_vertex_buffer_default()
	defer interleaved_vertex_buffer_destroy(&buffer)
	paint_property_binder_set_row_field(&binder, &buffer, true)
	testing.expect_value(t, buffer.stride, 4)
	cx: Cx
	populate({base}, &buffer, &cx, 0, 1, f64(4))
	testing.expect(t, paint_property_binder_base_is_dynamic(base))
	testing.expect(t, paint_property_binder_base_depends_on_feature_state(base))
	populate({base}, &buffer, &cx, 1, 2, f64(8))
	expect_floats(t, &buffer, {2, 4})

	later := make_value(0.75, 0.5)
	defer mln_style.evaluated_destroy(&later)
	step :: proc(
		base: ^Paint_Property_Binder_Base,
		value: ^mln_style.Evaluated(f32),
		buffer: ^Interleaved_Vertex_Buffer,
	) -> Paint_Step {
		return paint_property_binder_base_step(base, any{value, typeid_of(mln_style.Evaluated(f32))}, buffer)
	}
	testing.expect_value(t, step(base, &later, &buffer), Paint_Step.Updated)
	expect_floats(t, &buffer, {2, 3.5})
	testing.expect_value(t, paint_property_binder_max(&binder), 3.5)
	testing.expect_value(t, paint_property_binder_data_min(&binder), 2)

	features := [2]Geo_Json_Feature{tile_feature(7, 4, {}), tile_feature(7, 8, {})}
	defer for &feature in features {
		geo_json_feature_destroy(&feature)
	}
	layer_ := Tile_Layer(Tile_Layer_Features{features = features[:]})
	states := make(Feature_States)
	defer delete(states)
	state := mln_style.sorted_map_make(string, mln_style.Feature_Value, nil, nil)
	defer mln_style.sorted_map_destroy(&state)
	mln_style.sorted_map_insert(&state, "s", 3.0)
	states["7"] = state
	bytes :: proc(binder: ^Paint_Property_Binder(f32)) -> []u8 {
		w := mln_wire.writer_make(context.temp_allocator)
		paint_property_binder_write(binder, &w)
		return w.bytes[:]
	}
	copied := paint_property_binder_clone(&binder)
	defer paint_property_binder_destroy(&copied)
	written := bytes(&binder)
	testing.expect(t, slice.equal(bytes(&copied), written))
	functions := mln_style.functions_with_builtins()
	defer support.arc_release(functions)
	parts := [?]any{functions^}
	r := mln_wire.Reader {
		bytes    = written,
		context_ = parts[:],
	}
	read, ok := paint_property_binder_read(Paint_Property_Binder(f32), &r)
	defer paint_property_binder_destroy(&read)
	testing.expect(t, ok && slice.equal(bytes(&read), written))
	for n in 0 ..< len(written) {
		short := mln_wire.Reader {
			bytes    = written[:n],
			context_ = parts[:],
		}
		_, short_ok := paint_property_binder_read(Paint_Property_Binder(f32), &short)
		testing.expectf(t, !short_ok, "%d of %d bytes", n, len(written))
	}

	paint_property_binder_base_update_vectors(&read.paint_property_binder_base, &buffer, &states, &layer_)
	expect_floats(t, &buffer, {3, 4.5})

	settled := per_feature(f32, `["number", ["feature-state", "s"], 1]`, 0)
	defer mln_style.evaluated_destroy(&settled)
	testing.expect_value(t, step(base, &settled, &buffer), Paint_Step.Rebuild)
}

@(test)
port__layer__paint_property_binder__a_missing_pattern_is_covered_by_the_next_one :: proc(t: ^testing.T) {
	testkit.begin(t)
	property := per_feature(mln_style.Expression_Image, `["image", ["get", "v"]]`, mln_style.Expression_Image{})
	defer mln_style.evaluated_destroy(&property)
	binder := cross_faded_paint_property_binder_make(mln_style.Expression_Image, &property, 5)
	defer cross_faded_paint_property_binder_destroy(&binder)
	base := &binder.paint_property_binder_base
	buffer := interleaved_vertex_buffer_default()
	defer interleaved_vertex_buffer_destroy(&buffer)
	paint_property_binder_base_set_interleaved(base, &buffer)
	testing.expect_value(t, buffer.stride, 12)
	kind, _ := &binder.kind.(Cross_Faded_Paint_Property_Binder_Kind_Composite(mln_style.Expression_Image))
	testing.expect_value(t, kind.zoom_range, mln_style.Range(f32){5, 6})

	cx: Cx
	cx.positions = make(Image_Positions)
	defer delete(cx.positions)
	cx.positions["a"] = Image_Position {
		padded_rect = {x = 1, y = 2, w = 10, h = 20},
		pixel_ratio = 2,
	}
	missing := Pattern_Dependency{"a", "a", "b"}
	found := Pattern_Dependency{"a", "a", "a"}
	populate({base}, &buffer, &cx, 0, 1, "a", &missing)
	populate({base}, &buffer, &cx, 1, 2, "a", &found)
	populate({base}, &buffer, &cx, 2, 3, "a")
	unnamed := Pattern_Dependency{"a", "", "a"}
	testing.expect(t, !pattern_dependency_equal(&unnamed, &found))
	same := pattern_dependency_clone(&found)
	defer pattern_dependency_destroy(&same)
	testing.expect(t, pattern_dependency_equal(&same, &found))
	populate({base}, &buffer, &cx, 3, 4, "a", &unnamed)
	populate({base}, &buffer, &cx, 4, 5, "a", &found)
	missing = Pattern_Dependency{"b", "a", "a"}
	populate({base}, &buffer, &cx, 5, 6, "a", &missing)
	missing = Pattern_Dependency{"a", "a", "b"}
	populate({base}, &buffer, &cx, 6, 7, "a", &missing)
	populate({base}, &buffer, &cx, 7, 8, "a")

	Vertex :: struct {
		tlbr:        [4]u16,
		pixel_ratio: f32,
	}
	a := Vertex{{2, 3, 10, 21}, 2}
	none := Vertex{{}, 1}
	want := [8]Vertex{a, a, none, none, a, none, none, none}
	testing.expect(t, slice.equal(geometry_list_data(&buffer.shared_vertex_vector), slice.to_bytes(want[:])))
	for want, index in ([3]Vertex_Attribute{{"", .U_Short4, 0}, {"", .U_Short4, 0}, {"", .Float, 8}}) {
		format, offset, ok := paint_property_binder_base_attribute(base, &buffer, index)
		testing.expect_value(t, Vertex_Attribute{"", format, offset}, want)
		testing.expect(t, ok)
	}
}

// A tile's point feature with the property "v".
tile_feature :: proc(id: u64, v: f64, point: [2]i16) -> Geo_Json_Feature {
	properties := mln_style.value_object_make()
	mln_style.sorted_map_insert(&properties, strings.clone("v"), v)
	return {
		geometry = geo_types.Geometry(i16)(geo_types.Point(i16){point}),
		properties = mln_style.shared_property_map_create(properties),
		id = id,
	}
}

// A feature's state rewrites its own vertices alone, with the values of its own
// index in the layer: at both stops for a composite function, and as labels for
// an enum. What it evaluates with has the tile and no more than the layout did.
@(test)
port__layer__paint_property_binder__a_state_rewrites_only_its_features_vertices :: proc(t: ^testing.T) {
	testkit.begin(t)
	STATE :: `["number", ["feature-state", "s"], 0]`
	EASED :: `["interpolate", ["linear"], ["zoom"], 5, ` + STATE + `, 7, ["get", "v"]]`
	STEPPED :: `["step", ["zoom"], ["to-string", ` + STATE + `], 6, ["to-string", ["+", ` + STATE + `, ["get", "v"]]]]`
	WORLD :: `{"type": "Polygon", "coordinates": [[[-170, -60], [170, -60], [170, 60], [-170, 60], [-170, -60]]]}`
	INSIDE :: `["case", ["within", ` + WORLD + `], ` + STATE + `, -1]`
	eased := per_feature(f32, EASED, 0)
	defer mln_style.evaluated_destroy(&eased)
	stepped := per_feature(string, STEPPED, "")
	defer mln_style.evaluated_destroy(&stepped)
	labels := per_feature(string, `["to-string", ` + STATE + `]`, "")
	defer mln_style.evaluated_destroy(&labels)
	inside := per_feature(f32, INSIDE, 0)
	defer mln_style.evaluated_destroy(&inside)

	composite := paint_property_binder_make(f32, &eased, 5)
	defer paint_property_binder_destroy(&composite)
	composite_enum := enum_paint_property_binder_make(&stepped, 5, {"0", "2", "8"}, 9)
	defer enum_paint_property_binder_destroy(&composite_enum)
	source_enum := enum_paint_property_binder_make(&labels, 5, {"0", "2", "8"}, 9)
	defer enum_paint_property_binder_destroy(&source_enum)
	source := paint_property_binder_make(f32, &inside, 5)
	defer paint_property_binder_destroy(&source)
	bases := [4]^Paint_Property_Binder_Base {
		&composite.paint_property_binder_base,
		&composite_enum.paint_property_binder_base,
		&source_enum.paint_property_binder_base,
		&source.paint_property_binder_base,
	}
	buffer := interleaved_vertex_buffer_default()
	defer interleaved_vertex_buffer_destroy(&buffer)
	for base in bases {
		paint_property_binder_base_set_interleaved(base, &buffer)
		testing.expect(t, paint_property_binder_base_depends_on_feature_state(base))
	}
	testing.expect_value(t, buffer.stride, 28)

	features := [3]Geo_Json_Feature {
		tile_feature(7, 2, {4096, 2048}),
		tile_feature(8, 4, {4096, 2048}),
		tile_feature(7, 60, {4096, 2048}),
	}
	defer for &feature in features {
		support.arc_release(feature.properties)
	}
	layer_ := Tile_Layer(Tile_Layer_Features{features = features[:]})
	// The features lie within the polygon in the identity's world and north of it
	// in Web Mercator's.
	cx := Cx {
		world = mln_style.world_mapping_make(support.arc_create(mln_style.crs_identity(), mln_style.crs_destroy)),
	}
	defer mln_style.world_mapping_destroy(&cx.world)
	for index in 0 ..< len(features) {
		feature, err := tile_layer_feature(&layer_, index)
		testing.expect(t, err == nil)
		defer tile_data_feature_destroy(&feature)
		length := index + 1
		data := geometry_list_values(&buffer.shared_vertex_vector)
		resize(data, length * buffer.stride)
		populate_cx := Populate_Context {
			feature           = &feature.geometry_tile_feature,
			length            = length,
			index             = index,
			pattern_positions = &cx.positions,
			canonical         = &cx.canonical,
			world             = &cx.world,
			formatted_section = &cx.section,
		}
		for base in bases {
			paint_property_binder_base_populate(base, &buffer, &populate_cx)
		}
		buffer.vertex_count = length
	}
	// Without a state it is 0, so halfway to the zoom of 7 the first is v / 2.
	laid := [21]f32{0, 1, 0, 1, 0, 0, 0, 0, 2, 0, 9, 0, 0, 0, 0, 30, 0, 9, 0, 0, 0}
	expect_floats(t, &buffer, laid[:])

	states := make(Feature_States)
	defer delete(states)
	state := mln_style.sorted_map_make(string, mln_style.Feature_Value, nil, nil)
	defer mln_style.sorted_map_destroy(&state)
	mln_style.sorted_map_insert(&state, "s", 8.0)
	states["7"] = state
	states["none"] = state
	for base in bases {
		paint_property_binder_base_update_vectors(base, &buffer, &states, &layer_)
	}
	rewritten := laid
	copy(rewritten[:7], []f32{8, 5, 2, 9, 2, 8, 0})
	copy(rewritten[14:], []f32{8, 34, 2, 9, 2, 8, 0})
	expect_floats(t, &buffer, rewritten[:])
	testing.expect_value(t, paint_property_binder_max(&composite), 34)
	testing.expect_value(t, paint_property_binder_data_min(&composite), 0)

	// Nothing but a state or its expression makes a binder record the vertices.
	kind, _ := &composite.kind.(Paint_Property_Binder_Kind_Composite_Function(f32))
	testing.expect_value(t, len(kind.feature_map.ranges), 2)
	testing.expect_value(t, kind.feature_map.ranges["7"][1], Feature_Vertex_Range{nil, 2, 2, 3})
	plain := per_feature(f32, `["get", "v"]`, 0)
	defer mln_style.evaluated_destroy(&plain)
	stateless := paint_property_binder_make(f32, &plain, 5)
	defer paint_property_binder_destroy(&stateless)
	other := interleaved_vertex_buffer_default()
	defer interleaved_vertex_buffer_destroy(&other)
	paint_property_binder_base_set_interleaved(&stateless.paint_property_binder_base, &other)
	populate({&stateless.paint_property_binder_base}, &other, &cx, 0, 1, f64(4))
	stateless_kind, _ := &stateless.kind.(Paint_Property_Binder_Kind_Source_Function(f32))
	testing.expect(t, stateless_kind.feature_map == nil)
}

// A text section's own color stands in for the property's.
@(test)
port__layer__paint_property_binder__a_section_overrides_its_color :: proc(t: ^testing.T) {
	testkit.begin(t)
	red, blue := mln_style.Color{1, 0, 0, 1}, mln_style.Color{0, 0, 1, 1}
	expr := mln_style.format_section_override_expr_make(red, "text-color")
	property := mln_style.Evaluated(mln_style.Color)(
	mln_style.Evaluated_Per_Feature(mln_style.Color) {
		expression = mln_style.property_expression_from_expr(mln_style.Color, expr),
	},
	)
	defer mln_style.evaluated_destroy(&property)
	binder := paint_property_binder_make(mln_style.Color, &property, 5)
	defer paint_property_binder_destroy(&binder)
	base := &binder.paint_property_binder_base
	buffer := interleaved_vertex_buffer_default()
	defer interleaved_vertex_buffer_destroy(&buffer)
	paint_property_binder_base_set_interleaved(base, &buffer)
	cx: Cx
	populate({base}, &buffer, &cx, 0, 1, f64(1))
	section := mln_style.sorted_map_make(string, mln_style.Expression_Value, nil, nil)
	defer mln_style.sorted_map_destroy(&section)
	mln_style.sorted_map_insert(&section, "text-color", blue)
	cx.section = &section
	populate({base}, &buffer, &cx, 1, 2, f64(1))
	expect_floats(t, &buffer, {65280, 255, 0, 0, 0, 65535, 0, 0})
}

@(test)
port__layer__paint_property_binder__a_field_is_aligned_in_the_vertex :: proc(t: ^testing.T) {
	testkit.begin(t)
	buffer := Interleaved_Vertex_Buffer {
		stride = 5,
	}
	testing.expect_value(t, interleaved_vertex_buffer_extend_vertex_format(&buffer, 3, 4), 8)
	testing.expect_value(t, buffer.stride, 11)
	testing.expect_value(t, interleaved_vertex_buffer_extend_vertex_format(&buffer, 1, 1), 11)
	testing.expect_value(t, interleaved_vertex_buffer_extend_vertex_format(&buffer, 4, 4), 12)
	testing.expect_value(t, buffer.stride, 16)
}

@(test)
port__layer__paint_property_binder__a_filled_buffer_copies_and_compares :: proc(t: ^testing.T) {
	testkit.begin(t)
	buffer := interleaved_vertex_buffer_default()
	defer interleaved_vertex_buffer_destroy(&buffer)
	buffer.stride, buffer.vertex_count = 4, 3
	resize(geometry_list_values(&buffer.shared_vertex_vector), 12)
	interleaved_vertex_buffer_fill(&buffer, {1, 3}, 1, {7, 8})
	interleaved_vertex_buffer_fill(&buffer, {3, 1}, 0, {9})
	data := geometry_list_data(&buffer.shared_vertex_vector)
	testing.expect(t, slice.equal(data, []u8{0, 0, 0, 0, 0, 7, 8, 0, 0, 7, 8, 0}))
	copied := interleaved_vertex_buffer_clone(&buffer)
	defer interleaved_vertex_buffer_destroy(&copied)
	testing.expect(t, interleaved_vertex_buffer_equal(&buffer, &copied))
	copied.vertex_count = 2
	testing.expect(t, !interleaved_vertex_buffer_equal(&buffer, &copied))
	copied.vertex_count, copied.stride = 3, 5
	testing.expect(t, !interleaved_vertex_buffer_equal(&buffer, &copied))
	copied.stride = 4
	interleaved_vertex_buffer_fill(&copied, {0, 1}, 0, {1})
	testing.expect(t, !interleaved_vertex_buffer_equal(&buffer, &copied))
}

// A constant property is a uniform of each of its names, and one with values an
// attribute of each; the attributes come in a binding with their buffer.
@(test)
port__layer__paint_property_binder__binds_values_and_names_uniforms :: proc(t: ^testing.T) {
	testkit.begin(t)
	image := mln_style.Expression_Image{}
	constant := mln_style.Evaluated(mln_style.Expression_Image)(image)
	pattern := cross_faded_paint_property_binder_make(mln_style.Expression_Image, &constant, 5)
	defer cross_faded_paint_property_binder_destroy(&pattern)
	property := per_feature(mln_style.Expression_Image, `["image", ["get", "v"]]`, image)
	defer mln_style.evaluated_destroy(&property)
	values := cross_faded_paint_property_binder_make(mln_style.Expression_Image, &property, 5)
	defer cross_faded_paint_property_binder_destroy(&values)
	buffer := Interleaved_Vertex_Buffer {
		stride       = 4,
		vertex_count = 2,
	}
	paint_property_binder_base_set_interleaved(&pattern.paint_property_binder_base, &buffer)
	testing.expect_value(t, buffer.stride, 4)
	paint_property_binder_base_set_interleaved(&values.paint_property_binder_base, &buffer)
	testing.expect_value(t, buffer.stride, 16)
	testing.expect(t, !paint_property_binder_base_depends_on_feature_state(&values.paint_property_binder_base))

	bind :: proc(
		base: ^Paint_Property_Binder_Base,
		buffer: ^Interleaved_Vertex_Buffer,
		is_constant: bool,
	) -> (
		read: [dynamic]Vertex_Attribute,
		uniforms: Uniforms,
	) {
		bind_paint_property(base, buffer, {"from", "to", "ratio"}, is_constant, &read, &uniforms)
		return
	}
	read, uniforms := bind(&pattern.paint_property_binder_base, &buffer, false)
	testing.expect(t, len(read) == 0 && uniforms.len == 3 && uniforms_contains(&uniforms, "ratio"))
	read, uniforms = bind(&values.paint_property_binder_base, &buffer, true)
	testing.expect(t, len(read) == 0 && uniforms.len == 3 && uniforms_contains(&uniforms, "from"))
	vertices := Vertex_Buffer {
		count = 32,
	}
	none := paint_attributes(&buffer, &vertices, read, uniforms)
	defer paint_attributes_destroy(&none)
	testing.expect(t, none.vertices == nil && paint_attributes_buffer(&none) == nil)
	testing.expect_value(t, none.uniforms.len, 3)

	read, uniforms = bind(&values.paint_property_binder_base, &buffer, false)
	want := []Vertex_Attribute{{"from", .U_Short4, 4}, {"to", .U_Short4, 4}, {"ratio", .Float, 12}}
	testing.expect(t, slice.equal(read[:], want) && uniforms.len == 0)
	unread := paint_attributes(&buffer, nil, slice.clone_to_dynamic(read[:]), uniforms)
	defer paint_attributes_destroy(&unread)
	testing.expect(t, unread.vertices == nil)
	bound := paint_attributes(&buffer, &vertices, read, uniforms)
	defer paint_attributes_destroy(&bound)
	testing.expect_value(t, paint_attributes_buffer(&bound).count, 32)
	extra := vertex_binding_make(&vertices, 3, []Vertex_Attribute{})
	append(&bound.extra_vertices, extra)
	copied := paint_attributes_clone(&bound)
	defer paint_attributes_destroy(&copied)
	strides := make([dynamic]u32, context.temp_allocator)
	it := paint_attributes_bindings(&copied)
	for binding in paint_attributes_bindings_next(&it) {
		append(&strides, binding.stride)
	}
	testing.expect(t, slice.equal(strides[:], []u32{16, 3}))
	it = paint_attributes_bindings(&unread)
	_, ok := paint_attributes_bindings_next(&it)
	testing.expect(t, !ok)
}

// What `binder` writes, in temp memory.
binder_bytes :: proc(binder: ^Enum_Paint_Property_Binder) -> []u8 {
	w := mln_wire.writer_make(context.temp_allocator)
	enum_paint_property_binder_write(binder, &w)
	bytes, err := mln_wire.writer_finish(w)
	fmt.assertf(err == nil, "%v", err)
	return bytes[:]
}

@(test)
port__layer__paint_property_binder__a_binder_crosses_the_wire_with_its_ranges_in_id_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	property := per_feature(string, `["to-string", ["feature-state", "s"]]`, strings.clone("b"))
	defer mln_style.evaluated_destroy(&property)
	binder := enum_paint_property_binder_make(&property, 5, {"a", "b"}, 1)
	defer enum_paint_property_binder_destroy(&binder)
	source, is_source := &binder.kind.(Paint_Property_Binder_Kind_Source_Function(string))
	testing.expect(t, is_source)
	if !is_source do return
	source.vertex_data = Interleaved_Vertex_Data_Interleaved{8}
	source.feature_map = new_clone(
		Feature_Vertex_Ranges {
			canonical = {z = 1, x = 0, y = 1},
			ranges = make(map[string][dynamic]Feature_Vertex_Range),
		},
	)
	for id, i in ([?]string{"9", "10", "z", "", "1"}) {
		positions := make([dynamic]Feature_Vertex_Range)
		append(&positions, Feature_Vertex_Range{nil, i, i, i + 1}, Feature_Vertex_Range{nil, i + 5, i, i + 1})
		source.feature_map.ranges[strings.clone(id)] = positions
	}

	ranges := mln_wire.writer_make(context.temp_allocator)
	feature_vertex_ranges_ranges_write(&source.feature_map.ranges, &ranges)
	want := []u8 {
		// The ids and their two ranges, in id order: no section, the feature, and
		// its vertices.
		5,
		0,
		2,
		0,
		3,
		3,
		4,
		0,
		8,
		3,
		4,
		1,
		'1',
		2,
		0,
		4,
		4,
		5,
		0,
		9,
		4,
		5,
		2,
		'1',
		'0',
		2,
		0,
		1,
		1,
		2,
		0,
		6,
		1,
		2,
		1,
		'9',
		2,
		0,
		0,
		0,
		1,
		0,
		5,
		0,
		1,
		1,
		'z',
		2,
		0,
		2,
		2,
		3,
		0,
		7,
		2,
		3,
	}
	testing.expect(t, slice.equal(ranges.bytes[:], want))

	copied := enum_paint_property_binder_clone(&binder)
	defer enum_paint_property_binder_destroy(&copied)
	bytes := binder_bytes(&binder)
	testing.expect(t, slice.equal(binder_bytes(&copied), bytes))

	functions := mln_style.functions_with_builtins()
	defer support.arc_release(functions)
	parts := [?]any{functions^}
	r := mln_wire.Reader {
		bytes    = bytes,
		context_ = parts[:],
	}
	read, ok := enum_paint_property_binder_read(Enum_Paint_Property_Binder, &r)
	defer enum_paint_property_binder_destroy(&read)
	testing.expect(t, ok)
	testing.expect(t, slice.equal(binder_bytes(&read), bytes))
	testing.expect(t, paint_property_binder_base_depends_on_feature_state(&read.paint_property_binder_base))
	// A cut message fails, and the binders read so far are freed.
	for n in 0 ..< len(bytes) {
		short := mln_wire.Reader {
			bytes    = bytes[:n],
			context_ = parts[:],
		}
		_, short_ok := enum_paint_property_binder_read(Enum_Paint_Property_Binder, &short)
		testing.expectf(t, !short_ok, "%d of %d bytes", n, len(bytes))
	}
}

// Binders of one owned text, and their table's paint.
Text_Binders :: struct {
	text:    string, // Owned.
	pattern: string, // Borrowed: static. The middle pattern last populated.
}

@(rodata)
text_binders_type := Paint_Binders_Type(Text_Binders, struct {}) {
	populate = proc(self: ^Text_Binders, cx: ^Populate_Context) {
		self.pattern = cx.pattern_dependencies.mid if cx.pattern_dependencies != nil else "none"
	},
	clone = proc(self: ^Text_Binders, allocator := context.allocator) -> Text_Binders {
		return {strings.clone(self.text, allocator), self.pattern}
	},
	destroy = proc(self: ^Text_Binders) {
		delete(self.text)
		self^ = {}
	},
	write = proc(self: ^Text_Binders, w: ^mln_wire.Writer) {mln_wire.string_write(&self.text, w)},
	read = proc(r: ^mln_wire.Reader) -> (value: Text_Binders, ok: bool) {
		value.text = mln_wire.string_read(string, r) or_return
		return value, true
	},
}

@(test)
port__layer__paint_property_binder__keeps_the_binders_of_each_layer :: proc(t: ^testing.T) {
	testkit.begin(t)
	layers := make([dynamic]Layer_Binders_Layer(Text_Binders))
	append(&layers, Layer_Binders_Layer(Text_Binders){strings.clone("a"), {text = strings.clone("first")}})
	append(&layers, Layer_Binders_Layer(Text_Binders){strings.clone("b"), {text = strings.clone("second")}})
	binders := Layer_Binders(Text_Binders) {
		layers    = layers,
		destroy_p = text_binders_type.destroy,
	}
	defer layer_binders_destroy(&binders)
	testing.expect_value(t, layer_binders_get(&binders, "b").text, "second")
	testing.expect(t, layer_binders_get(&binders, "c") == nil)

	patterns := make(Pattern_Layer_Map)
	defer delete(patterns)
	patterns["b"] = Pattern_Dependency{"x", "y", "z"}
	other: Pattern_Dependency
	layer_binders_populate(&binders, &text_binders_type, {pattern_dependencies = &other}, &patterns)
	seen := make([dynamic]string, context.temp_allocator)
	for &layer in binders.layers {
		id := layer.id
		layer_binders := &layer.binders
		append(&seen, id, layer_binders.pattern)
	}
	testing.expect(t, slice.equal(seen[:], []string{"a", "none", "b", "y"}))

	copied := layer_binders_clone(&binders, text_binders_type.clone)
	defer layer_binders_destroy(&copied)
	w := mln_wire.writer_make(context.temp_allocator)
	layer_binders_write(&copied, &w, &text_binders_type)
	testing.expect_value(t, string(w.bytes[:]), "\x02\x01a\x05first\x01b\x06second")
	r := mln_wire.Reader {
		bytes = w.bytes[:],
	}
	read, ok := layer_binders_read(&r, &text_binders_type)
	defer layer_binders_destroy(&read)
	testing.expect(t, ok)
	texts := make([dynamic]string, context.temp_allocator)
	for &layer in read.layers {
		layer_binders := &layer.binders
		append(&texts, layer_binders.text)
	}
	testing.expect(t, slice.equal(texts[:], []string{"first", "second"}))
	for n in 0 ..< len(w.bytes) {
		short := mln_wire.Reader {
			bytes = w.bytes[:n],
		}
		_, short_ok := layer_binders_read(&short, &text_binders_type)
		testing.expect(t, !short_ok)
	}
}

// Binders that keep the radius and zoom they are made of.
Radius_Binders :: struct {
	radius, zoom: f32,
}

Circle_Paint :: intrinsics.type_field_type(mln_style.Circle, "evaluated")

@(rodata)
radius_binders_type := Paint_Binders_Type(Radius_Binders, Circle_Paint) {
	new = proc(paint: ^Circle_Paint, zoom: f32) -> Radius_Binders {
		return {mln_style.evaluated_uniform(&paint.circle_radius), zoom}
	},
}

@(test)
port__layer__paint_property_binder__makes_the_binders_of_the_first_layer_of_each_id :: proc(t: ^testing.T) {
	testkit.begin(t)
	styles := [2]mln_style.Layer_Style(mln_style.Circle){{base = {id = "a"}}, {base = {id = "b"}}}
	layers: [3]Evaluated_Layer(mln_style.Circle)
	for &layer, i in layers {
		layer.style = &styles[i % 2]
		layer.paint.circle_radius = f32(i + 1)
	}
	binders := layer_binders_make(
		&radius_binders_type,
		[]^Evaluated_Layer(mln_style.Circle){&layers[0], &layers[1], &layers[2]},
		4,
	)
	defer layer_binders_destroy(&binders)
	testing.expect_value(t, len(binders.layers), 2)
	testing.expect_value(t, layer_binders_get(&binders, "a")^, Radius_Binders{1, 4})
	testing.expect_value(t, layer_binders_get(&binders, "b")^, Radius_Binders{2, 4})
	for &layer in binders.layers {
		radius_binders := &layer.binders
		radius_binders.zoom = 0
	}
	testing.expect_value(t, layer_binders_get(&binders, "b")^, Radius_Binders{2, 0})
}

// The resources of layers.

@(test)
port__layer__layer_resource__refuses_tile_data_that_names_a_local_file :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_key :: proc(t: ^testing.T, url: string, origin: mln_style.Url_Origin, refused: bool) {
		key := layout_resource_key_make("model", 2, url, origin)
		defer layout_resource_key_destroy(&key)
		testing.expect_value(t, key.refused, refused)
		ref := layout_resource_key_draw_resource_ref(&key)
		defer draw_resource_ref_destroy(&ref)
		want: mln_style.Url_Origin = .Tile_Data if refused else .Style
		testing.expect_value(t, ref, Draw_Resource_Ref{2, url, want})
	}
	expect_key(t, "file:///a.glb", .Tile_Data, true)
	expect_key(t, "FILE:///a.glb", .Tile_Data, true)
	expect_key(t, "file://", .Tile_Data, true)
	expect_key(t, "Asset://a.glb", .Tile_Data, true)
	expect_key(t, "mbtiles://a", .Tile_Data, true)
	expect_key(t, "pmtiles://a", .Tile_Data, true)
	expect_key(t, "file:///a.glb", .Style, false)
	expect_key(t, "https://a/file://", .Tile_Data, false)
	expect_key(t, "file:/", .Tile_Data, false)
	expect_key(t, "ﬁle://a", .Tile_Data, false)
}

@(test)
port__layer__layer_resource__orders_keys_by_their_fields :: proc(t: ^testing.T) {
	testkit.begin(t)
	keys := []Layout_Resource_Key {
		{"a", 1, "x", false},
		{"a", 1, "x", true},
		{"a", 1, "y", false},
		{"a", 2, "a", false},
		{"b", 0, "a", false},
	}
	for &a, i in keys {
		for &b, j in keys {
			want: slice.Ordering = .Less if i < j else .Greater if i > j else .Equal
			testing.expect_value(t, layout_resource_key_cmp(a, b), want)
			testing.expect_value(t, layout_resource_key_equal(&a, &b), i == j)
		}
	}
}

@(test)
port__layer__layer_resource__a_builder_makes_the_decoded_output :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder: Resource_Decode_Builder
	defer resource_decode_builder_destroy(&builder)
	resource_decode_builder_set_layout(&builder, {9, 9, 9})
	resource_decode_builder_set_layout(&builder, {1, 2})
	testing.expect_value(t, resource_decode_builder_add_buffer(&builder, {3}), 0)
	testing.expect_value(t, resource_decode_builder_add_buffer(&builder, {4, 5}), 1)
	testing.expect_value(t, resource_decode_builder_add_encoded_image(&builder, {6}, true), 0)
	decoded, images := resource_decode_builder_into_parts(builder)
	builder = {}
	defer decoded_resource_destroy(&decoded)
	defer {
		support.destroy_list(&images, pending_image_destroy)
	}
	testing.expect(t, slice.equal(decoded.layout[:], []u8{1, 2}))
	testing.expect_value(t, len(images), 1)
	testing.expect(t, images[0].premultiplied)
	append(&decoded.images, Decoded_Image{1, 1, false, slice.clone_to_dynamic([]u8{1, 2, 3, 4})})

	copied := decoded_resource_clone(&decoded)
	defer decoded_resource_destroy(&copied)
	testing.expect(t, decoded_resource_equal(&decoded, &copied))
	w := mln_wire.writer_make(context.temp_allocator)
	decoded_resource_write(&decoded, &w)
	r := mln_wire.Reader {
		bytes = w.bytes[:],
	}
	read, ok := decoded_resource_read(Decoded_Resource, &r)
	defer decoded_resource_destroy(&read)
	testing.expect(t, ok)
	testing.expect(t, decoded_resource_equal(&decoded, &read))
	copied.images[0].pixels[3] = 0
	testing.expect(t, !decoded_resource_equal(&decoded, &copied))
}

// A resource of no layer type at `url`, whose state it may change. Its drop
// frees all but the layer type, which it has none of.
resource_at :: proc(url: string) -> ^Layer_Resource {
	return support.arc_create(layer_resource_make({}, 0, strings.clone(url)), proc(self: ^Layer_Resource) {
		delete(self.url, self.contents_allocator)
		resource_state_destroy(&self.state, self.contents_allocator)
	})
}

@(test)
port__layer__layer_resource__a_state_drops_what_it_replaces :: proc(t: ^testing.T) {
	testkit.begin(t)
	resource := resource_at("https://a")
	defer support.arc_release(resource)
	testing.expect(t, !layer_resource_is_settled(resource))
	_, _, loaded := layer_resource_loaded(resource)
	testing.expect(t, !loaded)
	testing.expect(t, layer_resource_layout_resource(resource) == nil)

	value := support.arc_create(Decoded_Resource{}, decoded_resource_destroy)
	defer support.arc_release(value)
	layout_ := support.arc_create(Layout_Resource{id = 3}, layout_resource_destroy)
	defer support.arc_release(layout_)
	layer_resource_set_state(
		resource,
		Resource_State_Loaded{3, support.arc_clone(value), support.arc_clone(layout_)},
		5,
	)
	testing.expect_value(t, layer_resource_revision(resource), 5)
	id, held, is_loaded := layer_resource_loaded(resource)
	testing.expect(t, is_loaded && id == 3 && held == value)
	support.arc_release(held)
	held_layout := layer_resource_layout_resource(resource)
	testing.expect(t, held_layout == layout_)
	support.arc_release(held_layout)
	state := layer_resource_state(resource)
	testing.expect_value(t, support.arc_strong_count(value), 3)
	resource_state_destroy(&state)

	error := mln_style.error_clone(mln_style.error_failed("gone"))
	layer_resource_set_state(resource, Resource_State_Failed{true, error}, 6)
	testing.expect_value(t, support.arc_strong_count(value), 1)
	testing.expect_value(t, support.arc_strong_count(layout_), 1)
	testing.expect(t, layer_resource_is_settled(resource))
	state = layer_resource_state(resource)
	failed, is_failed := state.(Resource_State_Failed)
	testing.expect(t, is_failed && failed.retry && failed.error.message == "gone")
	resource_state_destroy(&state)

	b := strings.builder_make(context.temp_allocator)
	layer_resource_debug_format(&b, resource)
	testing.expect_value(t, strings.to_string(b), `LayerResource { kind: 0, url: "https://a", .. }`)
}

@(test)
port__layer__layer_resource__paint_resources_hold_the_files_wanted :: proc(t: ^testing.T) {
	testkit.begin(t)
	wanted :: proc(slots: []u32, urls: []string) -> [dynamic]Paint_Resources_Update_Paint_Wanted {
		list := make([dynamic]Paint_Resources_Update_Paint_Wanted)
		for slot, i in slots {
			append(&list, Paint_Resources_Update_Paint_Wanted{slot, {url = strings.clone(urls[i]), origin = .Style}})
		}
		return list
	}
	calls: int

	hold :: proc(refs: []Draw_Resource_Ref, calls: ^int) -> Held_Resources {
		calls^ += 1
		held: Held_Resources
		for ref in refs {
			append(&held, resource_at(ref.url))
		}
		return held
	}
	resources: Paint_Resources
	defer paint_resources_destroy(&resources)
	testing.expect(t, paint_resources_paint_settled(&resources))
	testing.expect_value(t, paint_resources_revision(&resources), [2]u64{0, 0})

	paint_resources_update_paint(&resources, wanted({4, 2}, {"a", "b"}), false, hold, &calls)
	testing.expect_value(t, paint_resources_get(&resources, 2).url, "b")
	testing.expect(t, paint_resources_get(&resources, 1) == nil)
	testing.expect(t, !paint_resources_paint_settled(&resources))
	kept := support.arc_clone(paint_resources_get(&resources, 4))
	defer support.arc_release(kept)

	// The same files again: held already, unless they are to be retried.
	paint_resources_update_paint(&resources, wanted({4, 2}, {"a", "b"}), false, hold, &calls)
	testing.expect_value(t, calls, 1)
	testing.expect(t, paint_resources_get(&resources, 4) == kept)
	paint_resources_update_paint(&resources, wanted({4, 2}, {"a", "b"}), true, hold, &calls)
	testing.expect_value(t, calls, 2)
	testing.expect_value(t, support.arc_strong_count(kept), 1)
	layer_resource_set_state(paint_resources_get(&resources, 2), Resource_State_Failed{}, 8)
	testing.expect_value(t, paint_resources_revision(&resources), [2]u64{1, 8})

	paint_resources_clear(&resources)
	paint_resources_clear(&resources)
	testing.expect_value(t, paint_resources_revision(&resources), [2]u64{2, 0})
	paint_resources_update_paint(&resources, wanted({4}, {"a"}), false, hold, &calls)
	paint_resources_update_paint(&resources, nil, false, hold, &calls)
	testing.expect_value(t, calls, 3)
	testing.expect_value(t, paint_resources_revision(&resources), [2]u64{4, 0})
}

// The oracle's hash of the key.
@(test)
port__layer__layer_resource__a_key_hashes_as_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	key := Layout_Resource_Key{"model", 2, "https://a", true}
	h := support.hasher_make()
	layout_resource_key_hash(&key, &h)
	testing.expect_value(t, support.hasher_finish(&h), 0x0569_ba4a_ea1e_a819)
}

@(test)
port__layer__layer_resource__held_resources_settle_with_their_last :: proc(t: ^testing.T) {
	testkit.begin(t)
	held: Held_Resources
	defer held_resources_destroy(&held)
	testing.expect(t, held_resources_is_empty(&held) && held_resources_are_settled(&held))
	testing.expect_value(t, held_resources_revision(&held), 0)
	append(&held, resource_at("a"), resource_at("b"))
	layer_resource_set_state(held[0], Resource_State_Failed{}, 9)
	testing.expect(t, !held_resources_is_empty(&held) && !held_resources_are_settled(&held))
	testing.expect(t, held_resources_get(&held, 1) == held[1] && held_resources_get(&held, 2) == nil)
	copied := held_resources_clone(&held)
	defer held_resources_destroy(&copied)
	testing.expect_value(t, support.arc_strong_count(held[1]), 2)
	layer_resource_set_state(copied[1], Resource_State_Failed{}, 4)
	testing.expect(t, held_resources_are_settled(&held))
	testing.expect_value(t, held_resources_revision(&held), 9)
	layer_resource_set_reported_still(held[0], 6)
	testing.expect_value(t, layer_resource_reported_still(copied[0]), 6)
}

// A tile's resources cross with their keys, in the keys' order, and a refused
// one as none.
@(test)
port__layer__layer_resource__resolved_resources_cross_the_wire :: proc(t: ^testing.T) {
	testkit.begin(t)
	Resources :: mln_style.Sorted_Map(Layout_Resource_Key, ^Layout_Resource)
	resources := mln_style.sorted_map_make(
		Layout_Resource_Key,
		^Layout_Resource,
		proc(key: ^Layout_Resource_Key) {layout_resource_key_destroy(key)},
		proc(value: ^^Layout_Resource) {support.arc_release(value^)},
		layout_resource_key_cmp,
	)
	defer mln_style.sorted_map_destroy(&resources)
	mln_style.sorted_map_insert(&resources, layout_resource_key_make("b", 1, "file://x", .Tile_Data), nil)
	resource := support.arc_create(
		Layout_Resource{id = 3, bytes = slice.clone_to_dynamic([]u8{4, 5})},
		layout_resource_destroy,
	)
	mln_style.sorted_map_insert(&resources, layout_resource_key_make("a", 2, "u", .Style), resource)

	w := mln_wire.writer_make(context.temp_allocator)
	resolved_wire_write(&resources, &w)
	want := "\x02\x01a\x02\x01u\x00\x01\x02\x03\x02\x04\x05\x01b\x01\x08file://x\x01\x00"
	testing.expect_value(t, string(w.bytes[:]), want)
	r := mln_wire.Reader {
		bytes = w.bytes[:],
	}
	read, ok := resolved_wire_read(Resources, &r)
	defer mln_style.sorted_map_destroy(&read)
	testing.expect(t, ok)
	key := Layout_Resource_Key{"a", 2, "u", false}
	value, found := mln_style.sorted_map_get(&read, key)
	testing.expect(t, found && layout_resource_equal(value^, resource))
	key = {"b", 1, "file://x", true}
	value, found = mln_style.sorted_map_get(&read, key)
	testing.expect(t, found && value^ == nil)
	for n in 0 ..< len(w.bytes) {
		short := mln_wire.Reader {
			bytes = w.bytes[:n],
		}
		_, short_ok := resolved_wire_read(Resources, &short)
		testing.expect(t, !short_ok)
	}
	// The reader refuses a length past `int`.
	huge := mln_wire.Reader {
		bytes = []u8{0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x01},
	}
	_, huge_ok := resolved_wire_read(Resources, &huge)
	testing.expect(t, !huge_ok)
}
