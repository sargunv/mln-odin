#+test
#+private file
package mln_builtins

import "base:runtime"
import "core:math"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import mln_wire "mln:wire"

// The helpers are outside the `when` below, where Odin rejects a file's
// declaration of a name that another file declares for the package.

// An error ends the test with its text.
expect_ok :: proc(t: ^testing.T, err: mln_style.Error, what: string, loc := #caller_location) {
	if err != nil {
		testing.fail_now(t, strings.concatenate({what, ": ", err.message}, context.temp_allocator), loc)
	}
}

// Three points, ranked 2, 0 and 1. Free them with
// `mln_engine.tile_tile_data_destroy`.
ranked_points :: proc() -> mln_engine.Tile_Tile_Data {
	features := make([dynamic]mln_engine.Geo_Json_Feature)
	for rank, i in ([]f64{2.0, 0.0, 1.0}) {
		properties := mln_style.value_object_make(context.allocator)
		mln_style.sorted_map_insert(
			&properties,
			strings.clone("rank", properties.allocator),
			mln_style.Feature_Value(rank),
		)
		append(
			&features,
			mln_engine.Geo_Json_Feature {
				geometry = geo_types.point_make((i16(i) + 1) * 100, 100),
				properties = mln_style.shared_property_map_create(properties),
				id = mln_style.Identifier_Null{},
				destroy_p = mln_style.shared_property_map_release,
			},
		)
	}
	return mln_engine.shared_geo_json_features_create(features)
}

// An evaluator that is 1 in the first column of tiles, and -1 in the others.
Tile_Sign :: struct {
	using arc:         support.Arc,
	dynamic_evaluator: mln_style.Dynamic_Evaluator,
}

@(rodata)
tile_sign_vtable := mln_style.Dynamic_Evaluator_VTable {
	evaluate = tile_sign_evaluate,
}

tile_sign_create :: proc() -> ^mln_style.Dynamic_Evaluator {
	self := support.arc_create(Tile_Sign{})
	self.dynamic_evaluator = {
		owner  = &self.arc,
		vtable = &tile_sign_vtable,
	}
	return &self.dynamic_evaluator
}

tile_sign_evaluate :: proc(
	de: ^mln_style.Dynamic_Evaluator,
	args: []mln_style.Expr,
	cx: ^mln_style.Evaluation_Context,
	allocator: runtime.Allocator,
) -> (
	value: mln_style.Expression_Value,
	err: mln_style.Evaluation_Error,
) {
	if cx.canonical == nil {
		return {}, mln_style.evaluation_error_make("missing canonical tile")
	}
	return f64(1.0) if cx.canonical.x == 0 else f64(-1.0), nil
}

when mln_engine.FEATURE_BENCH {
	every_layer :: proc(type_name: string) -> bool {
		return true
	}

	load_nothing :: proc(url: string, allocator: runtime.Allocator, _: ^testing.T) -> (pbf: [dynamic]u8, ok: bool) {
		return {}, false
	}

	// The order that the circle layer of `style` draws the points of
	// `ranked_points` in, in tile `z`/`x`/`y`, by their index. In temp memory.
	order_in_tile :: proc(
		t: ^testing.T,
		registry_: ^mln_engine.Registry,
		style: ^mln_style.Style,
		z: u8,
		x, y: u32,
	) -> []int {
		data := ranked_points()
		defer mln_engine.tile_tile_data_destroy(&data)
		layout, err := mln_engine.tile_layout_make(
			registry_,
			style,
			"source",
			every_layer,
			z,
			x,
			y,
			&data,
			load_nothing,
			t,
		)
		expect_ok(t, err, "a layout")
		defer mln_engine.tile_layout_destroy(&layout)
		laid_out, run_err := mln_engine.tile_layout_run(&layout, mln_engine.tile_tile_data_clone(&data))
		expect_ok(t, run_err, "the layout's buckets")
		defer mln_engine.laid_out_destroy(&laid_out)
		bucket := mln_engine.laid_out_bucket(&laid_out, Circle_Bucket, "circle")
		if bucket == nil {
			testing.fail_now(t, "a circle bucket")
		}
		order_ := make([dynamic]int, context.temp_allocator)
		for v in mln_engine.geometry_list_data(&bucket.vertices) {
			append(&order_, int(v.pos[0] / 100 - 1))
		}
		return order_[:]
	}

	// The order a circle layer with `circle-sort-key` set to `sort_key`, the text
	// of a JSON value, draws three points ranked 2, 0 and 1, by their index. In
	// temp memory.
	order :: proc(t: ^testing.T, sort_key: Maybe(string)) -> []int {
		layout_json := ""
		if key, has_key := sort_key.?; has_key {
			layout_json = strings.concatenate({`, "layout": {"circle-sort-key": `, key, `}`}, context.temp_allocator)
		}
		style_json := strings.concatenate(
			{
				`{
            "version": 8,
            "sources": {"source": {"type": "vector", "tiles": ["tiles"]}},
            "layers": [{"id": "circle", "type": "circle", "source": "source"`,
				layout_json,
				`}]
        }`,
			},
			context.temp_allocator,
		)
		registry_ := registry()
		defer support.arc_release(registry_)
		style, err := mln_style.style_from_json(registry_.style, style_json)
		expect_ok(t, err, "the style")
		defer mln_style.style_destroy(&style)
		return order_in_tile(t, registry_, &style, 0, 0, 0)
	}

	expect_order :: proc(t: ^testing.T, got, want: []int, loc := #caller_location) {
		testing.expectf(t, slice.equal(got, want), "expected %v, got %v", want, got, loc = loc)
	}

	@(test)
	layers__circle__layout__tests__circles_draw_in_sort_key_order :: proc(t: ^testing.T) {
		testkit.begin(t)
		// Without a key, circles draw in source order; features whose set
		// keys tie draw in reverse source order.
		expect_order(t, order(t, nil), {0, 1, 2})
		expect_order(t, order(t, `5`), {2, 1, 0})
		expect_order(t, order(t, `["step", ["zoom"], 5, 10, 10]`), {2, 1, 0})
		expect_order(t, order(t, `["number", ["get", "rank"]]`), {1, 2, 0})
	}

	@(test)
	layers__circle__layout__tests__tile_dependent_circle_sort_key_receives_canonical_tile_id :: proc(t: ^testing.T) {
		testkit.begin(t)
		builder := mln_engine.registry_builder_make()
		defer mln_engine.registry_builder_destroy(&builder)
		if err := register_builtins(&builder); err != nil {
			testing.fail_now(t, "register_builtins failed")
		}
		overloads := make([dynamic]mln_style.Dynamic_Overload)
		append(
			&overloads,
			mln_style.Dynamic_Overload {
				result = mln_style.Type_Number{},
				params = make([dynamic]mln_style.Type),
				dependencies = {.Tile},
				eval = tile_sign_create(),
			},
		)
		functions := &builder.functions
		if err := mln_style.functions_add_dynamic(functions, "test:tile-sign", overloads); err != nil {
			testing.fail_now(t, "functions_add_dynamic failed")
		}
		registry_ := mln_engine.registry_builder_build(builder)
		builder = {}
		defer support.arc_release(registry_)
		style, err := mln_style.style_from_json(
			registry_.style,
			`{
            "version": 8,
            "sources": {"source": {"type": "vector", "tiles": ["tiles"]}},
            "layers": [{
                "id": "circle",
                "type": "circle",
                "source": "source",
                "layout": {"circle-sort-key": ["*", ["get", "rank"], ["test:tile-sign"]]}
            }]
        }`,
		)
		expect_ok(t, err, "the style")
		defer mln_style.style_destroy(&style)

		expect_order(t, order_in_tile(t, registry_, &style, 2, 0, 0), {1, 2, 0})
		expect_order(t, order_in_tile(t, registry_, &style, 2, 1, 0), {0, 2, 1})
	}

	@(test)
	layers__circle__layout__tests__a_multipoint_stores_one_paint_row_with_only_the_zoom_stops_it_needs :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		registry_ := registry()
		defer support.arc_release(registry_)
		style, err := mln_style.style_from_json(
			registry_.style,
			`{
            "version": 8,
            "sources": {"source": {"type": "vector", "tiles": ["tiles"]}},
            "layers": [
                {"id": "source", "type": "circle", "source": "source",
                 "paint": {"circle-color": ["get", "color"], "circle-radius": ["get", "radius"]}},
                {"id": "composite", "type": "circle", "source": "source",
                 "paint": {"circle-color": ["get", "color"], "circle-radius":
                    ["interpolate", ["linear"], ["zoom"], 0, ["get", "radius"], 1, 10]}},
                {"id": "uniform", "type": "circle", "source": "source"}
            ]
        }`,
		)
		expect_ok(t, err, "the style")
		defer mln_style.style_destroy(&style)
		properties := mln_style.value_object_make(context.allocator)
		mln_style.sorted_map_insert(&properties, strings.clone("radius"), mln_style.Feature_Value(4.0))
		mln_style.sorted_map_insert(&properties, strings.clone("color"), mln_style.Feature_Value(strings.clone("red")))
		features := make([dynamic]mln_engine.Geo_Json_Feature)
		append(
			&features,
			mln_engine.Geo_Json_Feature {
				geometry = geo_types.multi_point_from_dynamic([][2]i16{{100, 100}, {200, 200}}),
				properties = mln_style.shared_property_map_create(properties),
				id = mln_style.Identifier_Null{},
				destroy_p = mln_style.shared_property_map_release,
			},
		)
		data := mln_engine.Tile_Tile_Data(mln_engine.shared_geo_json_features_create(features))
		defer mln_engine.tile_tile_data_destroy(&data)
		layout, layout_err := mln_engine.tile_layout_make(
			registry_,
			&style,
			"source",
			every_layer,
			0,
			0,
			0,
			&data,
			load_nothing,
			t,
		)
		expect_ok(t, layout_err, "a layout")
		defer mln_engine.tile_layout_destroy(&layout)
		laid_out, run_err := mln_engine.tile_layout_run(&layout, mln_engine.tile_tile_data_clone(&data))
		expect_ok(t, run_err, "the layout's buckets")
		defer mln_engine.laid_out_destroy(&laid_out)
		bytes_of :: proc(t: ^testing.T, laid_out: ^mln_engine.Laid_Out, layer: string) -> int {
			bucket := mln_engine.laid_out_bucket(laid_out, Circle_Bucket, layer)
			if bucket == nil {
				testing.fail_now(t, "a circle bucket")
			}
			binders := mln_engine.layer_binders_get(&bucket.paint_property_binders, layer)
			return mln_engine.geometry_list_len(&binders.interleaved_vertex_buffer.shared_vertex_vector)
		}
		testing.expect_value(t, bytes_of(t, &laid_out, "uniform"), 0)
		testing.expect_value(t, bytes_of(t, &laid_out, "source"), 16)
		testing.expect_value(t, bytes_of(t, &laid_out, "composite"), 32)
	}

	// A map of many tiles draws a point in the tile that holds it alone: its left
	// and top edges are the tile's, its right and bottom ones the next tiles'.
	@(test)
	port__layers__circle__layout__a_tile_leaves_out_the_points_outside_it :: proc(t: ^testing.T) {
		testkit.begin(t)
		registry_ := registry()
		defer support.arc_release(registry_)
		style, err := mln_style.style_from_json(
			registry_.style,
			`{
            "version": 8,
            "sources": {"source": {"type": "vector", "tiles": ["tiles"]}},
            "layers": [{"id": "circle", "type": "circle", "source": "source"}]
        }`,
		)
		expect_ok(t, err, "the style")
		defer mln_style.style_destroy(&style)
		points := [][2]i16{{0, 0}, {-1, 5}, {5, -1}, {8191, 7}, {8192, 7}, {7, 8191}, {7, 8192}}
		features := make([dynamic]mln_engine.Geo_Json_Feature)
		append(
			&features,
			mln_engine.Geo_Json_Feature {
				geometry = geo_types.multi_point_from_dynamic(points),
				properties = mln_style.shared_property_map_create(mln_style.value_object_make(context.allocator)),
				id = mln_style.Identifier_Null{},
				destroy_p = mln_style.shared_property_map_release,
			},
		)
		data := mln_engine.Tile_Tile_Data(mln_engine.shared_geo_json_features_create(features))
		defer mln_engine.tile_tile_data_destroy(&data)
		layout, layout_err := mln_engine.tile_layout_make(
			registry_,
			&style,
			"source",
			every_layer,
			0,
			0,
			0,
			&data,
			load_nothing,
			t,
		)
		expect_ok(t, layout_err, "a layout")
		defer mln_engine.tile_layout_destroy(&layout)
		laid_out, run_err := mln_engine.tile_layout_run(&layout, mln_engine.tile_tile_data_clone(&data))
		expect_ok(t, run_err, "the layout's buckets")
		defer mln_engine.laid_out_destroy(&laid_out)
		bucket := mln_engine.laid_out_bucket(&laid_out, Circle_Bucket, "circle")
		if bucket == nil {
			testing.fail_now(t, "a circle bucket")
		}
		centers := make([dynamic][2]i16, context.temp_allocator)
		for v in mln_engine.geometry_list_data(&bucket.vertices) {
			append(&centers, v.pos)
		}
		testing.expectf(t, slice.equal(centers[:], [][2]i16{{0, 0}, {8191, 7}, {7, 8191}}), "%v", centers)
	}

	// The segments that the circles of three points, ranked 2, 0 and 1, draw in,
	// with `circle-sort-key` set to `sort_key`, the text of a JSON value. In temp
	// memory.
	segments_of :: proc(t: ^testing.T, sort_key: string) -> []Circle_Segment {
		style_json := strings.concatenate(
			{
				`{
            "version": 8,
            "sources": {"source": {"type": "vector", "tiles": ["tiles"]}},
            "layers": [{"id": "circle", "type": "circle", "source": "source",
                        "layout": {"circle-sort-key": `,
				sort_key,
				`}}]
        }`,
			},
			context.temp_allocator,
		)
		registry_ := registry()
		defer support.arc_release(registry_)
		style, err := mln_style.style_from_json(registry_.style, style_json)
		expect_ok(t, err, "the style")
		defer mln_style.style_destroy(&style)
		data := ranked_points()
		defer mln_engine.tile_tile_data_destroy(&data)
		layout, layout_err := mln_engine.tile_layout_make(
			registry_,
			&style,
			"source",
			every_layer,
			0,
			0,
			0,
			&data,
			load_nothing,
			t,
		)
		expect_ok(t, layout_err, "a layout")
		defer mln_engine.tile_layout_destroy(&layout)
		laid_out, run_err := mln_engine.tile_layout_run(&layout, mln_engine.tile_tile_data_clone(&data))
		expect_ok(t, run_err, "the layout's buckets")
		defer mln_engine.laid_out_destroy(&laid_out)
		bucket := mln_engine.laid_out_bucket(&laid_out, Circle_Bucket, "circle")
		if bucket == nil {
			testing.fail_now(t, "a circle bucket")
		}
		return slice.clone(bucket.segments[:], context.temp_allocator)
	}

	// Features of one key share a segment of instances, and a feature of another
	// starts the next where it ends.
	@(test)
	port__layers__circle__layout__a_segment_holds_the_circles_of_one_key :: proc(t: ^testing.T) {
		testkit.begin(t)
		one := segments_of(t, `5`)
		testing.expectf(t, slice.equal(one, []Circle_Segment{{0, 3, 5}}), "%v", one)
		each := segments_of(t, `["number", ["get", "rank"]]`)
		testing.expectf(t, slice.equal(each, []Circle_Segment{{0, 1, 0}, {1, 1, 1}, {2, 1, 2}}), "%v", each)
		two := segments_of(t, `["min", ["get", "rank"], 1]`)
		testing.expectf(t, slice.equal(two, []Circle_Segment{{0, 1, 0}, {1, 2, 1}}), "%v", two)
	}
}

// The slot that the layer binds is the program's.
@(test)
port__layers__circle__const_asserts :: proc(t: ^testing.T) {
	testkit.begin(t)
	slot, ok := mln_gfx.program_texture_slot(&programs_circle, "ground_depth")
	testing.expect(t, ok, "the program has no ground_depth")
	testing.expect_value(t, CIRCLE_GROUND_DEPTH_SLOT, slot)
	rows, has_rows := mln_gfx.program_texture_slot(&programs_circle, "feature_rows")
	testing.expect(t, has_rows, "the program has no feature_rows")
	testing.expect_value(t, CIRCLE_ROW_TEXTURE, rows)
	buffer, has_buffer := mln_gfx.program_vertices_binding(&programs_circle_buffer, "featureRows")
	testing.expect(t, has_buffer, "the program has no featureRows")
	testing.expect_value(t, CIRCLE_ROW_BUFFER, buffer)
	source, has_source := mln_gfx.program_define(&programs_circle, SOURCE_ROWS_DEFINE)
	testing.expect(t, has_source, "the program has no SOURCE_ROWS")
	testing.expect_value(t, SOURCE_ROWS, source)
}

// The bucket's write, read, clone and destroy are written by hand: what crosses
// the wire arrives, what doesn't arrives empty, a copy shares no memory with
// its original, and truncated bytes read as nothing.
@(test)
port__layers__circle__bucket__crosses_the_wire_and_clones :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_wired :: proc(t: ^testing.T, got, want: ^Circle_Bucket) {
		vertices := mln_engine.geometry_list_data(&got.vertices)
		testing.expect_value(t, len(vertices), mln_engine.geometry_list_len(&want.vertices))
		for vertex, i in mln_engine.geometry_list_data(&want.vertices) {
			testing.expect_value(t, vertices[i], vertex)
		}
		features := mln_engine.geometry_list_data(&got.features)
		testing.expect(t, slice.equal(features, mln_engine.geometry_list_data(&want.features)))
		testing.expect_value(t, len(got.segments), len(want.segments))
		for segment, i in want.segments {
			testing.expect_value(t, got.segments[i], segment)
		}
		testing.expect_value(t, len(got.paint_property_binders.layers), 1)
		testing.expect(t, mln_engine.layer_binders_get(&got.paint_property_binders, "circle") != nil)
	}

	bucket := circle_bucket_default()
	defer circle_bucket_destroy(&bucket)
	vertices := mln_engine.geometry_list_values(&bucket.vertices)
	append(vertices, Circle_Layout_Vertex{{2, 4}}, Circle_Layout_Vertex{{3, 4}}, Circle_Layout_Vertex{{-2, 9}})
	append(mln_engine.geometry_list_values(&bucket.features), mln_engine.Feature_Row_Vertex{row = 7})
	append(&bucket.centers, [2]i16{1, 2})
	append(&bucket.segments, Circle_Segment{instance_count = 1, sort_key = 2.5})
	append(&bucket.segments, Circle_Segment{first_instance = 1, instance_count = 2, sort_key = -1.0})
	paint: mln_style.Circle_Paint_Properties(.Possibly_Evaluated)
	append(
		&bucket.paint_property_binders.layers,
		mln_engine.Layer_Binders_Layer(Circle_Binders){strings.clone("circle"), circle_binders_make(&paint, 0.0)},
	)

	clone := circle_bucket_type.clone(&bucket)
	defer circle_bucket_type.destroy(&clone)
	expect_wired(t, &clone, &bucket)
	testing.expect_value(t, clone.vertices.key, bucket.vertices.key)
	testing.expect_value(t, len(clone.centers), 1)
	testing.expect_value(t, clone.centers[0], bucket.centers[0])

	w := mln_wire.writer_make()
	circle_bucket_type.write(&bucket, &w)
	bytes_, write_err := mln_wire.writer_finish(w)
	defer delete(bytes_)
	testing.expect_value(t, write_err, nil)
	reader := mln_wire.Reader {
		bytes = bytes_[:],
	}
	read, ok := circle_bucket_type.read(&reader)
	defer circle_bucket_type.destroy(&read)
	testing.expect(t, ok)
	expect_wired(t, &read, &bucket)
	testing.expect_value(t, len(read.centers), 0)

	for end in 0 ..< len(bytes_) {
		truncated := mln_wire.Reader {
			bytes = bytes_[:end],
		}
		_, truncated_ok := circle_bucket_type.read(&truncated)
		testing.expectf(t, !truncated_ok, "%d bytes read as a bucket", end)
	}
}

// The radius of a query is the largest circle's with its stroke, from what the
// features' values were, or else the layer's constant, or else the default, and
// the length of the translation.
@(test)
port__layers__circle__bucket__a_query_reaches_the_largest_circle_and_its_translation :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := mln_style.Layer_Style(mln_style.Circle) {
		id = "circle",
	}
	layer := mln_engine.Evaluated_Layer(mln_style.Circle) {
		style = &style,
		paint = {circle_radius = f32(10.0), circle_stroke_width = f32(2.0), circle_translate = [2]f32{3.0, -4.0}},
	}
	bucket := circle_bucket_default()
	defer circle_bucket_destroy(&bucket)
	testing.expect_value(t, circle_bucket_query_radius(&bucket, &layer), 17.0)
	layer.paint.circle_radius = mln_style.Evaluated_Per_Feature(f32){}
	testing.expect_value(t, circle_bucket_query_radius(&bucket, &layer), 12.0)
	layer.paint.circle_stroke_width = mln_style.Evaluated_Per_Feature(f32){}
	testing.expect_value(t, circle_bucket_query_radius(&bucket, &layer), 10.0)

	append(
		&bucket.paint_property_binders.layers,
		mln_engine.Layer_Binders_Layer(Circle_Binders) {
			strings.clone("circle"),
			circle_binders_type.new(&layer.paint, 10.0),
		},
	)
	binders := mln_engine.layer_binders_get(&bucket.paint_property_binders, "circle")
	binders.circle_radius.statistics = {
		min = 6.0,
		max = 30.0,
	}
	binders.circle_stroke_width.statistics = {
		min = 1.0,
		max = 7.0,
	}
	testing.expect_value(t, circle_bucket_query_radius(&bucket, &layer), 42.0)
}

// An upload keeps the center of each point. A second upload moves nothing and
// keeps them.
@(test)
port__layers__circle__bucket__an_upload_keeps_centers :: proc(t: ^testing.T) {
	testkit.begin(t)
	bucket := circle_bucket_default()
	defer circle_bucket_destroy(&bucket)
	points := [?][2]i16{{10, -20}, {8191, 0}, {7, 9}}
	for p in points {
		append(mln_engine.geometry_list_values(&bucket.vertices), Circle_Layout_Vertex{p})
	}
	with_resources(t, proc(t: ^testing.T, res: ^mln_engine.Resources, bucket: ^Circle_Bucket) {
			geometry := mln_engine.bucket_geometry_default()
			defer mln_engine.bucket_geometry_destroy(&geometry)
			for _ in 0 ..< 2 {
				up := mln_engine.upload_geometry(&geometry, res)
				circle_bucket_type.upload(bucket, &up)
			}
		}, &bucket)
	testing.expect(t, mln_engine.geometry_list_is_moved(&bucket.vertices))
	testing.expectf(t, slice.equal(bucket.centers[:], points[:]), "%v", bucket.centers)
}

// The tests of layers_circle_layer.odin.

// The paint values of a circle layer without any in its style: the style
// specification's defaults.
default_paint :: proc() -> mln_style.Circle_Paint_Properties(.Possibly_Evaluated) {
	return {
		circle_blur = mln_style.CIRCLE_PAINT_PROPERTIES_DEFAULT_CIRCLE_BLUR,
		circle_color = mln_style.CIRCLE_PAINT_PROPERTIES_DEFAULT_CIRCLE_COLOR,
		circle_opacity = mln_style.CIRCLE_PAINT_PROPERTIES_DEFAULT_CIRCLE_OPACITY,
		circle_pitch_alignment = mln_style.CIRCLE_PAINT_PROPERTIES_DEFAULT_CIRCLE_PITCH_ALIGNMENT,
		circle_pitch_scale = mln_style.CIRCLE_PAINT_PROPERTIES_DEFAULT_CIRCLE_PITCH_SCALE,
		circle_radius = mln_style.CIRCLE_PAINT_PROPERTIES_DEFAULT_CIRCLE_RADIUS,
		circle_stroke_color = mln_style.CIRCLE_PAINT_PROPERTIES_DEFAULT_CIRCLE_STROKE_COLOR,
		circle_stroke_opacity = mln_style.CIRCLE_PAINT_PROPERTIES_DEFAULT_CIRCLE_STROKE_OPACITY,
		circle_stroke_width = mln_style.CIRCLE_PAINT_PROPERTIES_DEFAULT_CIRCLE_STROKE_WIDTH,
		circle_translate = mln_style.CIRCLE_PAINT_PROPERTIES_DEFAULT_CIRCLE_TRANSLATE,
		circle_translate_anchor = mln_style.CIRCLE_PAINT_PROPERTIES_DEFAULT_CIRCLE_TRANSLATE_ANCHOR,
	}
}

// A layer draws where its circles or their strokes have a size, a color and an
// opacity, a value that differs by feature counting as one that shows.
@(test)
port__layers__circle__layer__draws_what_has_a_size_a_color_and_an_opacity :: proc(t: ^testing.T) {
	testkit.begin(t)
	draws :: proc(paint: mln_style.Circle_Paint_Properties(.Possibly_Evaluated)) -> bool {
		type := &render_circle_layer_type
		values: mln_engine.Layer_Values(mln_style.Circle)
		layer := type.new(&values, context.allocator)
		defer type.destroy(&layer)
		evaluated := mln_engine.Evaluated_Layer(mln_style.Circle) {
			paint = paint,
		}
		evaluated.paint.circle_lighting_mix = f32(0.25)
		evaluation := type.evaluate(&layer, {evaluated = &evaluated})
		expected := mln_engine.EVALUATION_TRANSLUCENT
		expected.lighting_mix = f32(0.25)
		return evaluation == expected
	}
	CLEAR := mln_style.color_rgba(0.0, 0.0, 0.0, 0.0)
	testing.expect(t, draws(default_paint()))

	no_size := default_paint()
	no_size.circle_radius = f32(0.0)
	testing.expect(t, !draws(no_size), "no radius or stroke")
	only_stroke := no_size
	only_stroke.circle_stroke_width = f32(1.0)
	testing.expect(t, draws(only_stroke), "a stroke without a radius")
	by_feature := no_size
	by_feature.circle_stroke_width = mln_style.Evaluated_Per_Feature(f32){}
	testing.expect(t, draws(by_feature), "a stroke that differs by feature")

	no_color := default_paint()
	no_color.circle_color, no_color.circle_stroke_color = CLEAR, CLEAR
	testing.expect(t, !draws(no_color), "no color")
	no_color.circle_stroke_color = mln_style.COLOR_BLACK
	testing.expect(t, draws(no_color), "only the stroke's color")

	no_opacity := default_paint()
	no_opacity.circle_opacity, no_opacity.circle_stroke_opacity = f32(0.0), f32(0.0)
	testing.expect(t, !draws(no_opacity), "no opacity")
	no_opacity.circle_stroke_opacity = f32(0.5)
	testing.expect(t, draws(no_opacity), "only the stroke's opacity")
}

// A query hits a circle, in the middle of the tile and of an upright view, as
// far from its center as its radius and its stroke reach, where its translation
// draws it, whichever plane it lies in.
@(test)
port__layers__circle__layer__a_query_hits_a_circle_where_it_draws :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		radius, stroke: f32,
		translate:      [2]f32,
		anchor:         mln_style.Translate_Anchor_Type,
		bearing:        f64, // In degrees.
		// The query's point, in pixels of the tile from the circle's center.
		query:          [2]i16,
		hits:           bool,
	}
	cases := [?]Case {
		{10, 0, {}, .Map, 0, {9, 0}, true},
		{10, 0, {}, .Map, 0, {11, 0}, false},
		{10, 0, {}, .Map, 0, {0, -9}, true},
		{10, 0, {}, .Map, 0, {0, -11}, false},
		// The stroke is around the circle.
		{6, 4, {}, .Map, 0, {9, 0}, true},
		{6, 4, {}, .Map, 0, {11, 0}, false},
		{10, 0, {20, 5}, .Map, 0, {20, 5}, true},
		{10, 0, {20, 5}, .Map, 0, {29, 5}, true},
		{10, 0, {20, 5}, .Map, 0, {0, 0}, false},
		{10, 0, {20, 5}, .Map, 0, {-20, -5}, false},
		// With east up, the map's south is the view's right.
		{10, 0, {40, 0}, .Map, 90, {40, 0}, true},
		{10, 0, {40, 0}, .Viewport, 90, {40, 0}, false},
		{10, 0, {40, 0}, .Viewport, 90, {0, 40}, true},
		{10, 0, {40, 0}, .Viewport, 90, {0, -40}, false},
	}
	type := &render_circle_layer_type
	for c in cases {
		for alignment in ([]mln_style.Alignment_Type{.Map, .Viewport}) {
			paint := default_paint()
			paint.circle_radius, paint.circle_stroke_width = c.radius, c.stroke
			paint.circle_translate, paint.circle_translate_anchor = c.translate, c.anchor
			paint.circle_pitch_alignment = alignment
			hit := hit_at(type, paint, c.bearing, {0, 0}, c.query)
			testing.expectf(t, hit == c.hits, "%v aligned with the %v: %v", c, alignment, hit)
		}
	}
}

// Over terrain, a circle stands on the ground under its center: a query hits it
// where the ground's height draws it, nearer the camera and so farther from the
// middle of the view, not where it would be at sea level.
when mln_engine.FEATURE_BENCH {
	@(test)
	port__layers__circle__layer__a_query_hits_a_circle_where_the_ground_raises_it :: proc(t: ^testing.T) {
		testkit.begin(t)
		// The highest ground that the encoding holds, everywhere: 1,667,721.5 m.
		SIDE :: 4
		texels := make([dynamic]u8, SIDE * SIDE * 4)
		slice.fill(texels[:], 255)
		dem := mln_style.Bitmap_Image(mln_style.Premultiplied) {
			size = {SIDE, SIDE},
			data = texels,
		}
		defer mln_style.bitmap_image_destroy(&dem)
		tile := mln_engine.overscaled_tile_id_make(0, 0, mln_style.canonical_tile_id_make(0, 0, 0))
		ground, err := mln_engine.bench_ground(tile, tile, &dem, mln_style.Raster_Encoding_Mapbox{}, 5.0)
		if err != nil {
			testing.fail_now(t, "the ground")
		}
		defer support.arc_release(ground)
		tile_ground := mln_engine.Tile_Ground {
			ground = ground,
			tile   = mln_engine.overscaled_tile_id_to_unwrapped(tile),
		}
		testing.expect_value(t, mln_engine.tile_ground_height(&tile_ground, {4096.0, 4096.0}), 8_338_607.5)

		// 768 pixels above the middle of the view, whose pixels are 78,271.5 m
		// wide, the camera sees the ground's points 1.161 times as far from it.
		Case :: struct {
			translate: [2]f32,
			query:     [2]i16,
			hits:      bool,
		}
		cases := [?]Case {
			{{}, {116, 70}, true},
			{{}, {100, 60}, false},
			{{}, {116, -70}, false},
			{{20, 0}, {139, 70}, true},
			{{20, 0}, {116, 70}, false},
		}
		type := &render_circle_layer_type
		for c in cases {
			for alignment in ([]mln_style.Alignment_Type{.Map, .Viewport}) {
				paint := default_paint()
				paint.circle_radius = f32(4.0)
				paint.circle_translate = c.translate
				paint.circle_pitch_alignment = alignment
				hit := hit_at(type, paint, 0, {100, 60}, c.query, tile_ground)
				testing.expectf(t, hit == c.hits, "%v aligned with the %v: %v", c, alignment, hit)
			}
		}
	}
}

// Whether a query at the pixel `query` from the middle of the tile 0/0/0, which
// the view fills, `bearing` degrees up, hits a circle at the pixel `at`, over
// `ground`.
hit_at :: proc(
	type: ^type_of(render_circle_layer_type),
	paint: mln_style.Circle_Paint_Properties(.Possibly_Evaluated),
	bearing: f64,
	at, query: [2]i16,
	ground: Maybe(mln_engine.Tile_Ground) = nil,
) -> bool {
	SIZE :: 512
	UNITS_PER_PIXEL :: i16(mln_style.EXTENT / SIZE)
	CENTER :: i16(mln_style.EXTENT / 2)
	state := mln_engine.transform_state_default()
	defer mln_engine.transform_state_destroy(&state)
	mln_engine.transform_state_set_size(&state, {SIZE, SIZE})
	center, _ := mln_style.unwrapped_lat_lng_make(0.0, 0.0)
	mln_engine.transform_state_set_lat_lng_zoom(&state, &center, 0.0)
	mln_engine.transform_state_set_bearing_rad(&state, math.to_radians(bearing))
	view := mln_engine.view_clone(&state.view)
	defer mln_engine.view_destroy(&view)

	tile := mln_engine.Unwrapped_Tile_ID{0, mln_style.canonical_tile_id_make(0, 0, 0)}
	projector := mln_engine.tile_projector_make(&view, tile)
	in_tile :: proc(pixel: [2]i16) -> [2]i16 {
		return CENTER + pixel * UNITS_PER_PIXEL
	}
	queried := in_tile(query)
	query_geometry := []mln_style.Geometry_Coordinate{queried}
	screen := []mln_engine.Screen_Coordinate{([2]f64)(SIZE / 2 + query)}
	region := mln_engine.Query_Region {
		geometry             = query_geometry,
		screen               = screen,
		ground               = ground,
		view                 = &view,
		projector            = &projector,
		pixels_to_tile_units = f32(UNITS_PER_PIXEL),
	}

	values: mln_engine.Layer_Values(mln_style.Circle)
	layer := type.new(&values, context.allocator)
	defer type.destroy(&layer)
	evaluated := mln_engine.Evaluated_Layer(mln_style.Circle) {
		paint = paint,
	}
	values.evaluated = &evaluated
	geometry := collection({{{0, 0}}, {{0, 0}, in_tile(at)}})
	defer mln_style.tile_feature_geometry_collection_destroy(&geometry)
	feature := test_feature_make(.Point, &geometry)
	defer test_feature_destroy(&feature)
	feature_state: mln_style.Feature_State
	hit := type.hit(&layer, &values, &region, &feature.geometry_tile_feature, &geometry, &feature_state)
	_, in_place := hit.(mln_engine.Hit_In_Place)
	return in_place
}
