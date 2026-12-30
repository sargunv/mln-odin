#+test
#+private file
package mln_builtins

import "base:runtime"
// feature: bench
import "core:fmt"
@(require) import "core:math"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import mln_wire "mln:wire"

@(test)
layers__symbol__bucket__tests__a_range_draws_unless_every_symbol_in_it_is_hidden :: proc(t: ^testing.T) {
	testkit.begin(t)
	opacities: [dynamic]Symbol_Opacity_Vertex
	defer delete(opacities)
	// Without placement results, leave rendering enabled.
	testing.expect(t, has_visible_vertices(opacities[:], 0, 1))

	append(
		&opacities,
		symbol_bucket_opacity_attributes(false, 0.0),
		symbol_bucket_opacity_attributes(true, 0.0),
		symbol_bucket_opacity_attributes(false, 0.5),
		symbol_bucket_opacity_attributes(true, 1.0),
	)
	testing.expect(t, !has_visible_vertices(opacities[:], 0, 1))
	testing.expect(t, has_visible_vertices(opacities[:], 1, 1)) // Just starting to fade in.
	testing.expect(t, has_visible_vertices(opacities[:], 2, 1)) // Still fading out.
	testing.expect(t, has_visible_vertices(opacities[:], 3, 1))
	testing.expect(t, has_visible_vertices(opacities[:], 0, 4)) // Mixed visibility in one segment.
	testing.expect(t, has_visible_vertices(opacities[:], 4, 1)) // Not placed yet.
	testing.expect(t, has_visible_vertices(opacities[:], max(int), 2))
}

@(test)
layers__symbol__bucket__tests__hidden_quads_leave_fading_quads_in_draw_order_across_segments :: proc(t: ^testing.T) {
	testkit.begin(t)
	triangles: Triangles
	defer triangles_destroy(&triangles)
	append(&triangles.segments, segment_base_with_lengths(0, 0, 4, 6), segment_base_with_lengths(4, 6, 12, 18))
	opacity: [16]Symbol_Opacity_Vertex
	// Hidden, entering, hidden and leaving quads.
	slice.fill(opacity[0:4], symbol_bucket_opacity_attributes(false, 0.0))
	slice.fill(opacity[4:8], symbol_bucket_opacity_attributes(true, 0.0))
	slice.fill(opacity[8:12], symbol_bucket_opacity_attributes(false, 0.0))
	slice.fill(opacity[12:16], symbol_bucket_opacity_attributes(false, 0.5))
	source := [?]u16 {
		0,
		1,
		2,
		1,
		2,
		3, //
		8,
		9,
		10,
		9,
		10,
		11, //
		4,
		5,
		6,
		5,
		6,
		7, //
		0,
		1,
		2,
		1,
		2,
		3, //
	}
	indexes, ranges := triangles_visible_indexes(&triangles, source[:], opacity[:])
	defer delete(indexes)
	defer delete(ranges)
	testing.expect(t, slice.equal(indexes[:], []u16{8, 9, 10, 9, 10, 11, 0, 1, 2, 1, 2, 3}))
	if testing.expect_value(t, len(ranges), 2) {
		testing.expect_value(t, ranges[0].index_count, 0)
		testing.expect_value(t, ranges[1].first_index, 0)
		testing.expect_value(t, ranges[1].index_count, 12)
		testing.expect_value(t, ranges[1].base_vertex, 4)
	}
}

@(test)
layers__symbol__bucket__tests__segment_visibility_reads_the_segment_range :: proc(t: ^testing.T) {
	testkit.begin(t)
	buffer := buffer_default()
	defer buffer_destroy(&buffer)
	opacities := []Symbol_Opacity_Vertex {
		symbol_bucket_opacity_attributes(false, 0.0),
		symbol_bucket_opacity_attributes(false, 0.0),
		symbol_bucket_opacity_attributes(true, 1.0),
		symbol_bucket_opacity_attributes(true, 1.0),
	}
	append(&buffer.triangles.segments, segment_base_with_lengths(0, 0, 2, 0))
	append(&buffer.map_triangles.segments, segment_base_with_lengths(2, 0, 2, 0))
	testing.expect(t, !buffer_segment_has_visible_vertices(&buffer, opacities, false, 0))
	testing.expect(t, !buffer_segment_has_visible_vertices(&buffer, opacities, false, nil))
	testing.expect(t, buffer_segment_has_visible_vertices(&buffer, opacities, true, 0))
	testing.expect(t, buffer_segment_has_visible_vertices(&buffer, opacities, true, nil))
	// An unknown segment draws.
	testing.expect(t, buffer_segment_has_visible_vertices(&buffer, opacities, false, 1))
}

// The helpers are outside the `when` below, where Odin rejects a file's
// declaration of a name that another file declares for the package.

// An error ends the test with its text.
expect_ok :: proc(t: ^testing.T, err: mln_style.Error, what: string, loc := #caller_location) {
	if err != nil {
		testing.fail_now(t, strings.concatenate({what, ": ", err.message}, context.temp_allocator), loc)
	}
}

// The style `json_` parsed against `registry_`, with an image `marker` of 16 by
// 16 pixels. Free it with `mln_style.style_destroy`.
style_with_marker :: proc(t: ^testing.T, registry_: ^mln_engine.Registry, json_: string) -> mln_style.Style {
	style, err := mln_style.style_from_json(registry_.style, json_)
	expect_ok(t, err, "the style")
	pixels := mln_style.bitmap_image_make(mln_style.Premultiplied, {16, 16})
	marker, marker_err := mln_style.style_image_make(
		strings.clone("marker"),
		pixels,
		1.0,
		false,
		{},
		{},
		nil,
		nil,
		nil,
	)
	expect_ok(t, marker_err, "the marker")
	expect_ok(
		t,
		mln_style.style_apply(&style, support.arc_create(marker, mln_style.style_image_destroy)),
		"the marker in the style",
	)
	return style
}

// Takes ownership of both arguments.
feature_of :: proc(
	geometry: geo_types.Geometry(i16),
	properties: mln_style.Property_Map,
) -> mln_engine.Geo_Json_Feature {
	return {
		geometry = geometry,
		properties = mln_style.shared_property_map_create(properties),
		id = mln_style.Identifier_Null{},
		destroy_p = mln_style.shared_property_map_release,
	}
}

// An evaluator that answers the x of the tile a layout evaluates for.
Tile_X :: struct {
	using arc:         support.Arc,
	dynamic_evaluator: mln_style.Dynamic_Evaluator,
}

@(rodata)
tile_x_vtable := mln_style.Dynamic_Evaluator_VTable {
	evaluate = tile_x_evaluate,
}

tile_x_create :: proc() -> ^mln_style.Dynamic_Evaluator {
	self := support.arc_create(Tile_X{})
	self.dynamic_evaluator = {
		owner  = &self.arc,
		vtable = &tile_x_vtable,
	}
	return &self.dynamic_evaluator
}

tile_x_evaluate :: proc(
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
	return f64(cx.canonical.x), nil
}

when mln_engine.FEATURE_BENCH {
	every_layer :: proc(type_name: string) -> bool {
		return true
	}

	// Has no glyphs.
	load_nothing :: proc(url: string, allocator: runtime.Allocator, _: ^testing.T) -> (pbf: [dynamic]u8, ok: bool) {
		return {}, false
	}

	// The buckets of the tile of `data` for `style`. Free it with
	// `mln_engine.laid_out_destroy`.
	lay_out :: proc(
		t: ^testing.T,
		registry_: ^mln_engine.Registry,
		style: ^mln_style.Style,
		z: u8,
		x, y: u32,
		data: ^mln_engine.Tile_Tile_Data,
	) -> mln_engine.Laid_Out {
		layout, err := mln_engine.tile_layout_make(
			registry_,
			style,
			"source",
			every_layer,
			z,
			x,
			y,
			data,
			load_nothing,
			t,
		)
		expect_ok(t, err, "a layout")
		defer mln_engine.tile_layout_destroy(&layout)
		laid_out, run_err := mln_engine.tile_layout_run(&layout, mln_engine.tile_tile_data_clone(data))
		expect_ok(t, run_err, "the layout's buckets")
		return laid_out
	}

	@(test)
	layers__symbol__bucket__tests__a_buckets_elevation_is_its_highest_symbols_height_offset :: proc(t: ^testing.T) {
		testkit.begin(t)
		registry_ := registry()
		defer support.arc_release(registry_)
		style := style_with_marker(
			t,
			registry_,
			`{
            "version": 8,
            "sources": {"source": {"type": "vector", "tiles": ["tiles"]}},
            "layers": [{
                "id": "symbol", "type": "symbol", "source": "source",
                "layout": {"icon-image": "marker", "icon-allow-overlap": true, "symbol-height-offset": ["get", "height"]}
            }]
        }`,
		)
		defer mln_style.style_destroy(&style)
		features := make([dynamic]mln_engine.Geo_Json_Feature)
		for height, i in ([]f64{2.0, 0.0, 1.0}) {
			properties := mln_style.value_object_make(context.allocator)
			mln_style.sorted_map_insert(
				&properties,
				strings.clone("height", properties.allocator),
				mln_style.Feature_Value(height),
			)
			append(&features, feature_of(geo_types.point_make(100 * (i16(i) + 1), 100), properties))
		}
		data := mln_engine.Tile_Tile_Data(mln_engine.shared_geo_json_features_create(features))
		defer mln_engine.tile_tile_data_destroy(&data)
		laid_out := lay_out(t, registry_, &style, 0, 0, 0, &data)
		defer mln_engine.laid_out_destroy(&laid_out)
		bucket := mln_engine.laid_out_bucket(&laid_out, Symbol_Bucket, "symbol")
		if bucket == nil {
			testing.fail_now(t, "no symbol bucket")
		}
		testing.expect_value(t, symbol_bucket_type.max_elevation(bucket), 2.0)
	}

	@(test)
	layers__symbol__bucket__tests__tile_dependent_symbol_placement_and_size_binder_receive_canonical_tile_id :: proc(
		t: ^testing.T,
	) {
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
				eval = tile_x_create(),
			},
		)
		functions := &builder.functions
		if err := mln_style.functions_add_dynamic(functions, "test:tile-x", overloads); err != nil {
			testing.fail_now(t, "functions_add_dynamic failed")
		}
		registry_ := mln_engine.registry_builder_build(builder)
		builder = {}
		defer support.arc_release(registry_)
		style := style_with_marker(
			t,
			registry_,
			`{
            "version": 8,
            "sources": {"source": {"type": "vector", "tiles": ["tiles"]}},
            "layers": [
                {
                    "id": "rising",
                    "type": "symbol",
                    "source": "source",
                    "layout": {
                        "text-field": ["format", ["image", "marker"]],
                        "text-allow-overlap": true,
                        "symbol-placement": ["case", ["==", ["test:tile-x"], 3], "line", "point"],
                        "text-size": ["interpolate", ["linear"], ["zoom"], 4, 0, 5, ["+", 1, ["test:tile-x"]]]
                    }
                },
                {
                    "id": "falling",
                    "type": "symbol",
                    "source": "source",
                    "layout": {
                        "text-field": ["format", ["image", "marker"]],
                        "text-allow-overlap": true,
                        "text-size": ["interpolate", ["linear"], ["zoom"], 4, ["+", 1, ["test:tile-x"]], 5, 0]
                    }
                }
            ]
        }`,
		)
		defer mln_style.style_destroy(&style)
		features := make([dynamic]mln_engine.Geo_Json_Feature)
		append(
			&features,
			feature_of(
				geo_types.line_string_from_iter([][2]i16{{100, 100}, {500, 100}}),
				mln_style.value_object_make(context.allocator),
			),
		)
		data := mln_engine.Tile_Tile_Data(mln_engine.shared_geo_json_features_create(features))
		defer mln_engine.tile_tile_data_destroy(&data)
		laid_out := lay_out(t, registry_, &style, 4, 3, 2, &data)
		defer mln_engine.laid_out_destroy(&laid_out)

		rising := mln_engine.laid_out_bucket(&laid_out, Symbol_Bucket, "rising")
		if rising == nil {
			testing.fail_now(t, "a rising symbol bucket")
		}
		placement := mln_style.evaluated_uniform(&rising.layout.symbol_layout_properties.symbol_placement)
		testing.expect_value(t, placement, mln_style.Symbol_Placement_Type.Line)
		// At bucket zoom 4, text-size ramps from 0 (z=4) to 4 (z=5). Shaping
		// must evaluate at z=5 (not freeze at z=4) and avoid div-by-zero on
		// inline images.
		testing.expect(
			t,
			symbol_bucket_has_text_data(rising),
			"shaping must keep TILE|ZOOM text rising from 0 at bucket zoom",
		)
		finite := true
		for o in rising.text.pools.glyph_offsets {
			finite &&= !math.is_nan(o) && !math.is_inf(o)
		}
		for v in mln_engine.geometry_list_data(&rising.text.attribute_data) {
			// The bounds are written out: `abs` leaves the least `i16`
			// negative.
			finite &&= -max(i16) < v.a1[2] && v.a1[2] < max(i16) && -max(i16) < v.a1[3] && v.a1[3] < max(i16)
		}
		testing.expect(
			t,
			finite,
			"inline image shaping must not produce non-finite coordinates when bucket zoom size is 0",
		)
		testing.expect_value(t, symbol_size_binder_evaluate_for_zoom(&rising.text_size_binder, 4.0).size, 0.0)
		testing.expect_value(t, symbol_size_binder_evaluate_for_zoom(&rising.text_size_binder, 5.0).size, 4.0)

		falling := mln_engine.laid_out_bucket(&laid_out, Symbol_Bucket, "falling")
		if falling == nil {
			testing.fail_now(t, "a falling symbol bucket")
		}
		// At bucket zoom 4, text-size ramps from 4 (z=4) to 0 (z=5). Shaping
		// must keep the label drawable for z4 rather than dropping it on z5==0.
		testing.expect(
			t,
			symbol_bucket_has_text_data(falling),
			"shaping must keep TILE|ZOOM text falling to 0 at bucket zoom + 1",
		)
		testing.expect_value(t, symbol_size_binder_evaluate_for_zoom(&falling.text_size_binder, 4.0).size, 4.0)
		testing.expect_value(t, symbol_size_binder_evaluate_for_zoom(&falling.text_size_binder, 5.0).size, 0.0)
	}
}

// Buckets that the oracle laid out and wrote (testdata/symbol_bucket) read
// back, and their clones write the same bytes. One cut short fails to read, and
// leaks nothing.
@(test)
port__layers__symbol__bucket__rusts_buckets_read_and_write :: proc(t: ^testing.T) {
	testkit.begin(t)
	functions := mln_style.functions_make()
	defer mln_style.functions_destroy(&functions)
	if err := mln_style.register_builtin_functions(&functions); err != nil {
		testing.fail_now(t, "register_builtin_functions failed")
	}
	for file in 0 ..< 15 {
		path := testkit.package_file(fmt.tprintf("testdata/symbol_bucket/%d.bin", file))
		bytes_, read_err := os.read_entire_file(path, context.allocator)
		if read_err != nil {
			testing.fail_now(t, path)
		}
		defer delete(bytes_)

		parts := [?]any{functions}
		r := mln_wire.Reader {
			bytes    = bytes_,
			context_ = parts[:],
		}
		bucket, ok := symbol_bucket_read(Symbol_Bucket, &r)
		defer symbol_bucket_destroy(&bucket)
		if !testing.expectf(t, ok && len(r.bytes) == 0, "%d: %s, %d bytes left", file, r.error, len(r.bytes)) {
			continue
		}
		clone := symbol_bucket_clone(&bucket)
		defer symbol_bucket_destroy(&clone)
		w := mln_wire.writer_make()
		defer mln_wire.writer_destroy(&w)
		symbol_bucket_write(&clone, &w)
		testing.expectf(t, slice.equal(w.bytes[:], bytes_), "%d: the clone writes other bytes", file)

		testing.expect(t, symbol_bucket_has_data(&bucket))
		testing.expect_value(t, max_height_offset(bucket.symbol_instances[:]), bucket.max_height_offset)
		for buffer in ([3]^Buffer{&bucket.text, &bucket.icon, &bucket.sdf_icon}) {
			attributes := buffer_default_dynamic_attributes(buffer)
			defer delete(attributes, context.allocator)
			testing.expect_value(t, len(attributes), mln_engine.geometry_list_len(&buffer.attribute_data))
		}

		// Every cut of the head, whose fields own the most, and some of the rest.
		for cut := 0; cut < len(bytes_); cut += 1 if cut < 1500 else 97 {
			cut_reader := mln_wire.Reader {
				bytes    = bytes_[:cut],
				context_ = parts[:],
			}
			cut_bucket, cut_ok := symbol_bucket_read(Symbol_Bucket, &cut_reader)
			testing.expectf(t, !cut_ok, "%d: read of %d bytes", file, cut)
			symbol_bucket_destroy(&cut_bucket)
		}
	}
}
