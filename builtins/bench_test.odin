#+test
#+private file
package mln_builtins

// feature: bench
@(require) import "base:runtime"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"

// The helpers are outside the `when` below, where Odin rejects a file's
// declaration of a name that another file declares for the package.

// Takes ownership of `geometry`.
feature :: proc(id: u64, geometry: geo_types.Geometry(i16)) -> mln_engine.Geo_Json_Feature {
	properties := mln_style.value_object_make(context.allocator)
	mln_style.sorted_map_insert(
		&properties,
		strings.clone("name", properties.allocator),
		mln_style.Feature_Value(strings.clone("ab", properties.allocator)),
	)
	return {
		geometry = geometry,
		properties = mln_style.shared_property_map_create(properties),
		id = id,
		destroy_p = mln_style.shared_property_map_release,
	}
}

// A style of a symbol layer of text and icons over source `s`, with
// the icon's image. Free it with `mln_style.style_destroy`.
style :: proc(t: ^testing.T) -> mln_style.Style {
	registry_ := registry()
	defer support.arc_release(registry_)
	parsed, err := mln_style.style_from_json(
		registry_.style,
		`{
                "version": 8,
                "glyphs": "local://glyphs/{fontstack}/{range}.pbf",
                "sources": {"s": {"type": "vector", "tiles": ["local://tiles/{z}-{x}-{y}.mvt"]}},
                "layers": [
                    {"id": "names", "type": "symbol", "source": "s", "source-layer": "l",
                     "layout": {"text-field": ["get", "name"], "text-font": ["Test"], "icon-image": "marker",
                         "icon-allow-overlap": true, "text-allow-overlap": true}}
                ]
            }`,
	)
	expect_ok(t, err)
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
	expect_ok(t, marker_err)
	expect_ok(t, mln_style.style_apply(&parsed, support.arc_create(marker, mln_style.style_image_destroy)))
	return parsed
}

// The update of a continuous map of `style` at pixel ratio 1, of
// `width` by `height` pixels centered on 0, 0 at `zoom`. Free it with
// `mln_engine.update_parameters_destroy`, or give it to `symbol_view_make`.
update :: proc(t: ^testing.T, style: ^mln_style.Style, zoom: f64, width, height: u32) -> mln_engine.Update_Parameters {
	state := mln_engine.transform_state_default()
	defer mln_engine.transform_state_destroy(&state)
	mln_engine.transform_state_set_size(&state, {width, height})
	center, err := mln_style.unwrapped_lat_lng_make(0.0, 0.0)
	expect_ok(t, err)
	mln_engine.transform_state_set_lat_lng_zoom(&state, &center, zoom)
	return {
		style_loaded = true,
		mode = .Continuous,
		pixel_ratio = 1.0,
		time_point = nil,
		view = mln_engine.view_clone(&state.view),
		min_zoom = mln_engine.transform_state_min_zoom(&state),
		max_zoom = state.limits.max_zoom,
		camera_moving = false,
		style = mln_style.shared_style_create(mln_style.style_clone(style)),
		font_faces = nil,
		sprite_loaded = true,
		feature_states = mln_engine.shared_feature_states_by_source_create(
			mln_engine.feature_states_by_source_default(),
		),
		file_source = nil,
		prefetch_zoom_delta = 0,
		still_image = 0,
		update_id = 0,
		cross_source_collisions = true,
		fade_duration = nil,
		fades = true,
		terrain = mln_engine.TERRAIN_OPTIONS_DEFAULT,
		elevation = nil,
		tile_lod_zoom_tolerance = mln_engine.DEFAULT_ZOOM_TOLERANCE,
		tile_lod_zoom_shift = 0.0,
		subdivision_granularity = mln_style.projection_subdivision_granularity(style.projection),
		image_frames = mln_engine.shared_image_frames_create(make(mln_engine.Image_Frames)),
		image_source_frames = mln_engine.shared_image_frames_create(make(mln_engine.Image_Frames)),
		host_expression_epochs = support.arc_create(
			mln_engine.host_expression_epochs_default(),
			mln_engine.host_expression_epochs_destroy,
		),
		clear_color = {},
	}
}

// A line and a point, both named. Free them with
// `mln_engine.tile_tile_data_destroy`.
data :: proc() -> mln_engine.Tile_Tile_Data {
	return mln_engine.shared_geo_json_features_create(
		slice.clone_to_dynamic(
			[]mln_engine.Geo_Json_Feature {
				feature(1, geo_types.line_string_from_iter([][2]i16{{100, 100}, {4000, 4000}})),
				feature(2, geo_types.point_make(i16(2000), 1000)),
			},
		),
	)
}

// Free it with `delete`.
glyphs :: proc(t: ^testing.T) -> []u8 {
	bytes_, ok := testkit.read_crate_file(t, "crates/core/builtins", "testdata/test/fixtures/resources/glyphs.pbf")
	if !ok {
		testing.fail_now(t)
	}
	return bytes_
}

// An error ends the test with its text.
expect_ok :: proc(t: ^testing.T, err: mln_style.Error, loc := #caller_location) {
	if err != nil {
		testing.fail_now(t, err.message, loc)
	}
}

when FEATURE_BENCH {
	only_symbols :: proc(type_name: string) -> bool {
		return type_name == "symbol"
	}

	load_glyphs :: proc(url: string, allocator: runtime.Allocator, glyphs: ^[]u8) -> (pbf: [dynamic]u8, ok: bool) {
		return slice.clone_to_dynamic(glyphs^, allocator), true
	}

	// `data`, the tile `z`/`x`/`y` of `s` shown at `overscaled_z`, laid out by
	// `style`'s symbol layers. Free it with `mln_engine.laid_out_destroy`.
	lay_out_symbols :: proc(
		t: ^testing.T,
		style: ^mln_style.Style,
		z: u8,
		x, y: u32,
		overscaled_z: u8,
		data: ^mln_engine.Tile_Tile_Data,
		glyphs: []u8,
		loc := #caller_location,
	) -> mln_engine.Laid_Out {
		registry_ := registry()
		defer support.arc_release(registry_)
		glyphs := glyphs
		layout, err := mln_engine.tile_layout_overscaled(
			registry_,
			style,
			"s",
			only_symbols,
			z,
			x,
			y,
			overscaled_z,
			data,
			load_glyphs,
			&glyphs,
		)
		expect_ok(t, err, loc)
		defer mln_engine.tile_layout_destroy(&layout)
		laid_out, run_err := mln_engine.tile_layout_run(&layout, mln_engine.tile_tile_data_clone(data))
		expect_ok(t, run_err, loc)
		return laid_out
	}

	@(test)
	bench__tests__the_tiles_cut_from_a_tile_show_the_labels_along_its_lines_it_shows :: proc(t: ^testing.T) {
		testkit.begin(t)
		// The view's buckets are the thread's.
		defer support.run_thread_destructors()
		// Offset along the line; and drawn here at a size, from the
		// feature, that the zoom that spaces the anchors shrinks to nothing.
		cases := []string {
			`"text-offset": [12, 0]`,
			`"text-size": ["interpolate", ["linear"], ["zoom"], 0, ["*", 8, ["length", ["get", "name"]]], 18, 0]`,
		}
		for offset_or_size in cases {
			layout := strings.concatenate(
				{
					`{`,
					offset_or_size,
					`, "text-field": ["get", "name"], "text-font": ["Test"], "symbol-placement": "line"}`,
				},
				context.temp_allocator,
			)
			json_ := strings.concatenate(
				{
					`{"version": 8, "glyphs": "local://glyphs/{fontstack}/{range}.pbf",`,
					` "sources": {"s": {"type": "vector", "tiles": ["local://tiles/{z}-{x}-{y}.mvt"], "maxzoom": 0}},`,
					` "layers": [{"id": "names", "type": "symbol", "source": "s", "source-layer": "l", "layout": `,
					layout,
					`}]}`,
				},
				context.temp_allocator,
			)
			registry_ := registry()
			defer support.arc_release(registry_)
			style_, err := mln_style.style_from_json(registry_.style, json_)
			expect_ok(t, err)
			defer mln_style.style_destroy(&style_)
			data_ := mln_engine.Tile_Tile_Data(
				mln_engine.shared_geo_json_features_create(
					slice.clone_to_dynamic(
						[]mln_engine.Geo_Json_Feature {
							feature(1, geo_types.line_string_from_iter([][2]i16{{200, 1000}, {8000, 1000}})),
						},
					),
				),
			)
			glyphs_ := glyphs(t)
			defer delete(glyphs_)
			shown :: proc(
				t: ^testing.T,
				style: ^mln_style.Style,
				tiles: []^mln_engine.Laid_Out,
				loc := #caller_location,
			) -> int {
				view, err := symbol_view_make("s", tiles, update(t, style, 1.0, 1024, 1024))
				expect_ok(t, err, loc)
				defer symbol_view_destroy(&view)
				index := symbol_index_default()
				defer symbol_index_destroy(&index)
				symbol_view_index(&view, &index)
				return symbol_view_place(&view)
			}

			whole := lay_out_symbols(t, &style_, 0, 0, 0, 1, &data_, glyphs_)
			defer mln_engine.laid_out_destroy(&whole)
			// Takes `data_` over.
			ancestor := support.arc_create(mln_engine.ancestor_make(data_), mln_engine.ancestor_destroy)
			defer support.arc_release(ancestor)
			cut_tiles: [4]mln_engine.Laid_Out
			defer for &laid_out in cut_tiles {
				mln_engine.laid_out_destroy(&laid_out)
			}
			for position, i in ([4][2]u32{{0, 0}, {1, 0}, {0, 1}, {1, 1}}) {
				x, y := position.x, position.y
				tile := mln_style.canonical_tile_id_make(1, x, y)
				cut, cut_ok := mln_engine.cut_of(tile, 0)
				if !cut_ok {
					testing.fail_now(t, "a cut")
				}
				cut_data := mln_engine.Tile_Tile_Data(
					support.arc_create(
						mln_engine.cut_data_make(support.arc_clone(ancestor), cut),
						mln_engine.cut_data_destroy,
					),
				)
				defer mln_engine.tile_tile_data_destroy(&cut_data)
				cut_tiles[i] = lay_out_symbols(t, &style_, 1, x, y, 1, &cut_data, glyphs_)
			}
			expected := shown(t, &style_, {&whole})
			testing.expect(t, expected > 0, layout)
			found := shown(t, &style_, {&cut_tiles[0], &cut_tiles[1], &cut_tiles[2], &cut_tiles[3]})
			testing.expectf(t, found == expected, "%s: %v, not %v", layout, found, expected)
		}
	}

	@(test)
	bench__tests__places_the_symbols_it_indexes :: proc(t: ^testing.T) {
		testkit.begin(t)
		// The views' buckets are the thread's.
		defer support.run_thread_destructors()
		style_ := style(t)
		defer mln_style.style_destroy(&style_)
		data_ := data()
		defer mln_engine.tile_tile_data_destroy(&data_)
		glyphs_ := glyphs(t)
		defer delete(glyphs_)
		before := lay_out_symbols(t, &style_, 0, 0, 0, 0, &data_, glyphs_)
		defer mln_engine.laid_out_destroy(&before)
		after := lay_out_symbols(t, &style_, 0, 0, 0, 1, &data_, glyphs_)
		defer mln_engine.laid_out_destroy(&after)
		zoomed_out, out_err := symbol_view_make("s", {&before}, update(t, &style_, 0.0, 512, 512))
		expect_ok(t, out_err)
		defer symbol_view_destroy(&zoomed_out)
		zoomed_in, in_err := symbol_view_make("s", {&after}, update(t, &style_, 1.0, 1024, 1024))
		expect_ok(t, in_err)
		defer symbol_view_destroy(&zoomed_in)

		// Unindexed symbols show nowhere.
		testing.expect_value(t, symbol_view_place(&zoomed_in), 0)
		index := symbol_index_default()
		defer symbol_index_destroy(&index)
		testing.expect_value(t, symbol_view_index(&zoomed_out, &index), 1)
		testing.expect_value(t, symbol_view_index(&zoomed_in, &index), 1)
		// Indexing a view again adds nothing.
		testing.expect_value(t, symbol_view_index(&zoomed_in, &index), 0)
		testing.expect_value(t, symbol_view_place(&zoomed_in), 2)
	}

	// The tile 0/0/0 with a bucket of the layer `names` of `style`, as a layout
	// makes it, of an icon at each of `anchors`: the tests below run without the
	// symbol layout. Free it with `mln_engine.laid_out_destroy`.
	icons_laid_out :: proc(style_: ^mln_style.Style, anchors: [][2]f32) -> mln_engine.Laid_Out {
		pools := symbol_instance_pools_default()
		instances := make([dynamic]Symbol_Instance, 0, len(anchors))
		for point, i in anchors {
			box_ := Collision_Box {
				anchor                      = point,
				x1                          = -8.0,
				y1                          = -8.0,
				x2                          = 8.0,
				y2                          = 8.0,
				signed_distance_from_anchor = 0.0,
			}
			append(
				&instances,
				Symbol_Instance {
					anchor = Anchor{point = {point.x, point.y}, angle = 0.0, segment = nil},
					key = pool_range_extend(&pools.keys, transmute([]u8)string("icon")),
					icon = Icon_Part {
						run = u32(i),
						collision = {
							boxes = pool_range_extend(&pools.collision_boxes, []Collision_Box{box_}),
							indexed_feature = {
								source_layer_name = support.shared_string_create("l"),
								bucket_leader_id = support.shared_string_create("names"),
							},
						},
						rotation = .Viewport,
					},
				},
			)
		}
		paint_properties: mln_style.Sorted_Map(string, ^mln_engine.Evaluated_Layer(mln_style.Symbol))
		text_size: mln_style.Property_Value(f32) = f32(16.0)
		icon_size: mln_style.Property_Value(f32) = f32(1.0)
		bucket := symbol_bucket_make(
			{
				layout = shared_symbol_layout_properties_create({}),
				paint_properties = &paint_properties,
				text_size = &text_size,
				icon_size = &icon_size,
				zoom = 0.0,
				canonical = mln_style.canonical_tile_id_make(0, 0, 0),
				tile_pixel_ratio = 1.0,
				leader_id = support.shared_string_create("names"),
				camera_filter = nil,
			},
			{},
			instances,
			pools,
			{},
		)

		for point in anchors {
			append(&bucket.icon.placed_symbols, Placed_Symbol{anchor_point = point})
		}

		laid_out := mln_engine.Laid_Out {
			id = mln_engine.overscaled_tile_id_with_zxy(0, 0, 0, 0, 0),
		}
		// engine's `layout_buckets_add`, private to it, by hand.
		buckets := &laid_out.result.layer_render_data
		buckets.allocator = context.allocator
		buckets.buckets = make([dynamic]^mln_engine.Erased_Bucket)
		append(&buckets.buckets, mln_engine.erase(bucket, &symbol_bucket_type))
		layers := mln_style.style_layers(style_)
		for layer in mln_style.style_layers_next(&layers) {
			parameters := mln_style.property_evaluation_parameters_make(0.0)
			defer mln_style.property_evaluation_parameters_destroy(&parameters)
			values := mln_engine.bench_evaluate(
				&render_symbol_layer_type,
				mln_style.layer_style_recover(mln_style.Symbol, layer.style),
				&parameters,
			)
			id := strings.clone(mln_style.layer_id(layer))
			buckets.laid = make(type_of(buckets.laid), 1)
			buckets.laid[0].layer = &values.erased_evaluated_layer
			buckets.laid[0].id = id
			buckets.layers = make(map[string]int)
			buckets.layers[id] = 0
		}
		laid_out.result.feature_index = support.arc_create(mln_engine.Query_Feature_Index{})
		return laid_out
	}

	// `places_the_symbols_it_indexes` of icons alone, which hide each other.
	@(test)
	port__bench__a_view_shows_the_indexed_symbols_that_fit :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		style_ := style(t)
		defer mln_style.style_destroy(&style_)
		laid_out := icons_laid_out(&style_, {{2048, 4096}, {2049, 4096}, {6144, 4096}})
		defer mln_engine.laid_out_destroy(&laid_out)
		view, err := symbol_view_make("s", {&laid_out}, update(t, &style_, 0.0, 512, 512))
		expect_ok(t, err)
		defer symbol_view_destroy(&view)
		testing.expect_value(t, support.arc_strong_count(laid_out.result.feature_index), 2)

		testing.expect_value(t, symbol_view_place(&view), 0)
		index := symbol_index_default()
		defer symbol_index_destroy(&index)
		testing.expect_value(t, symbol_view_index(&view, &index), 1)
		testing.expect_value(t, symbol_view_index(&view, &index), 0)
		testing.expect_value(t, symbol_view_place(&view), 2)
		// Each placement follows one that showed nothing.
		testing.expect_value(t, symbol_view_place(&view), 2)
	}

	// A view frees its buckets and no other's, once.
	@(test)
	port__bench__a_view_frees_the_buckets_it_holds :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		held :: proc() -> int {
			buckets := mln_engine.held_buckets_take()
			defer mln_engine.held_buckets_restore(buckets)
			count := 0
			for bucket in buckets.copies {
				count += 1 if bucket != nil else 0
			}
			return count
		}
		style_ := style(t)
		defer mln_style.style_destroy(&style_)
		laid_out := icons_laid_out(&style_, {{2048, 4096}})
		defer mln_engine.laid_out_destroy(&laid_out)

		first, first_err := symbol_view_make("s", {&laid_out}, update(t, &style_, 0.0, 512, 512))
		expect_ok(t, first_err)
		second, second_err := symbol_view_make("s", {&laid_out}, update(t, &style_, 0.0, 512, 512))
		expect_ok(t, second_err)
		// Another source's layers show nothing.
		other, other_err := symbol_view_make("other", {&laid_out}, update(t, &style_, 0.0, 512, 512))
		expect_ok(t, other_err)
		testing.expect_value(t, held(), 2)
		symbol_view_destroy(&other)
		testing.expect_value(t, held(), 2)
		symbol_view_destroy(&first)
		testing.expect_value(t, held(), 1)
		symbol_view_destroy(&first)
		testing.expect_value(t, held(), 1)
		symbol_view_destroy(&second)
		testing.expect_value(t, held(), 0)
	}
}
