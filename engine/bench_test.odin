#+test
#+private file
package mln_engine

// feature: bench
@(require) import "base:runtime"
// feature: bench
@(require) import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import glam "mln:third_party/glam"

// The helpers are outside the `when` below, where Odin rejects a file's
// declaration of a name that another file declares for the package.

// Takes ownership of `geometry`.
feature :: proc(id: u64, geometry: geo_types.Geometry(i16)) -> Geo_Json_Feature {
	properties := feature_state_make()
	mln_style.sorted_map_insert(
		&properties,
		strings.clone("name", properties.allocator),
		mln_style.Feature_Value(strings.clone("ab", properties.allocator)),
	)
	return Geo_Json_Feature {
		geometry = geometry,
		properties = mln_style.shared_property_map_create(properties),
		id = id,
		destroy_p = mln_style.shared_property_map_release,
	}
}

// A style of a line layer whose color depends on feature state, and a symbol
// layer, over source `s`. An error ends the test `t`. Free it with
// `mln_style.style_destroy`.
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
                    {"id": "roads", "type": "line", "source": "s", "source-layer": "l",
                     "paint": {"line-color": ["case", ["boolean", ["feature-state", "on"], false], "red", "blue"]}},
                    {"id": "names", "type": "symbol", "source": "s", "source-layer": "l",
                     "layout": {"text-field": ["get", "name"], "text-font": ["Test"]}}
                ]
            }`,
	)
	unwrap(t, err)
	return parsed
}

// A line and a point, both named. Free them with `tile_tile_data_destroy`.
data :: proc() -> Tile_Tile_Data {
	return shared_geo_json_features_create(
		slice.clone_to_dynamic(
			[]Geo_Json_Feature {
				feature(1, geo_types.line_string_from_iter([][2]i16{{100, 100}, {4000, 4000}})),
				feature(2, geo_types.point_make(i16(2000), 1000)),
			},
		),
	)
}

// Free it with `delete`.
glyphs :: proc(t: ^testing.T) -> []u8 {
	bytes_, ok := testkit.read_crate_file(t, "crates/core/engine", "testdata/test/fixtures/resources/glyphs.pbf")
	if !ok {
		testing.fail_now(t)
	}
	return bytes_
}

// An error ends the test with its text.
unwrap :: proc(t: ^testing.T, err: mln_style.Error, loc := #caller_location) {
	if err != nil {
		testing.fail_now(t, err.message, loc)
	}
}

// The matrix that draws a tile's square over the view's `[x0, x1]` by
// `[y0, y1]` in normalized device coordinates.
square :: proc(x0, x1, y0, y1: f64) -> matrix[4, 4]f64 {
	scale := [3]f64{(x1 - x0) / f64(mln_style.EXTENT), (y1 - y0) / f64(mln_style.EXTENT), 1.0}
	return glam.d_mat4_mul_mat4(glam.d_mat4_from_translation([3]f64{x0, y0, 0.0}), glam.d_mat4_from_scale(scale))
}

when FEATURE_BENCH {
	// Every layer.
	every :: proc(type_name: string) -> bool {
		return true
	}

	only_lines :: proc(type_name: string) -> bool {
		return type_name == "line"
	}

	load_nothing :: proc(url: string, allocator: runtime.Allocator, _: ^testing.T) -> (pbf: [dynamic]u8, ok: bool) {
		return {}, false
	}

	@(test)
	bench__tests__lays_out_with_the_glyphs_it_loads :: proc(t: ^testing.T) {
		testkit.begin(t)
		registry_ := registry()
		defer support.arc_release(registry_)
		style_ := style(t)
		defer mln_style.style_destroy(&style_)
		data_ := data()
		defer tile_tile_data_destroy(&data_)
		glyphs_ := glyphs(t)
		defer delete(glyphs_)
		Load :: struct {
			requested: [dynamic]string, // Owned, with its strings.
			glyphs:    []u8, // Borrowed: valid during the test.
			allocator: runtime.Allocator, // The strings'.
		}
		captures := Load {
			requested = make([dynamic]string),
			glyphs    = glyphs_,
			allocator = context.allocator,
		}
		defer {
			for url in captures.requested {
				delete(url)
			}
			delete(captures.requested)
		}
		load :: proc(url: string, allocator: runtime.Allocator, captures: ^Load) -> (pbf: [dynamic]u8, ok: bool) {
			append(&captures.requested, strings.clone(url, captures.allocator))
			return slice.clone_to_dynamic(captures.glyphs, allocator), true
		}

		layout, err := tile_layout_make(registry_, &style_, "s", every, 0, 0, 0, &data_, load, &captures)
		unwrap(t, err)
		defer tile_layout_destroy(&layout)
		testing.expectf(
			t,
			slice.equal(captures.requested[:], []string{"local://glyphs/Test/0-255.pbf"}),
			"requested %v",
			captures.requested,
		)
		laid_out, run_err := tile_layout_run(&layout, tile_tile_data_clone(&data_))
		unwrap(t, run_err)
		defer laid_out_destroy(&laid_out)
		testing.expect_value(t, laid_out_buckets(&laid_out), 2)

		lines, lines_err := tile_layout_make(registry_, &style_, "s", only_lines, 0, 0, 0, &data_, load_nothing, t)
		unwrap(t, lines_err)
		defer tile_layout_destroy(&lines)
		lines_laid_out, lines_run_err := tile_layout_run(&lines, tile_tile_data_clone(&data_))
		unwrap(t, lines_run_err)
		defer laid_out_destroy(&lines_laid_out)
		testing.expect_value(t, laid_out_buckets(&lines_laid_out), 1)
	}

	@(test)
	bench__tests__feature_state_rewrites_the_buckets_that_depend_on_it :: proc(t: ^testing.T) {
		testkit.begin(t)
		registry_ := registry()
		defer support.arc_release(registry_)
		style_ := style(t)
		defer mln_style.style_destroy(&style_)
		data_ := data()
		defer tile_tile_data_destroy(&data_)
		layout, err := tile_layout_make(registry_, &style_, "s", only_lines, 0, 0, 0, &data_, load_nothing, t)
		unwrap(t, err)
		defer tile_layout_destroy(&layout)
		laid_out, run_err := tile_layout_run(&layout, tile_tile_data_clone(&data_))
		unwrap(t, run_err)
		defer laid_out_destroy(&laid_out)
		states := make(Layer_Feature_States)
		defer layer_feature_states_destroy(&states)
		unchanged := layout_result_set_feature_state(&laid_out.result, &states)
		defer delete(unchanged, context.allocator)
		testing.expect(t, len(unchanged) == 0, "no state, no change")
		on := feature_state_make()
		mln_style.sorted_map_insert(&on, strings.clone("on", on.allocator), mln_style.Feature_Value(true))
		features := make(Feature_States)
		features[strings.clone("1")] = on
		states[strings.clone("l")] = features
		roads, ok := layout_buckets_get(&laid_out.result.layer_render_data, "roads")
		if !ok {
			testing.fail_now(t, "no bucket of roads")
		}
		id := erased_bucket_id(roads.bucket)
		changed := layout_result_set_feature_state(&laid_out.result, &states)
		defer delete(changed, context.allocator)
		testing.expectf(t, slice.equal(changed, []Simple_Identity{id}), "changed %v, not %v", changed, id)
	}

	@(test)
	bench__tests__a_layout_crosses_the_codec_as_it_was_laid_out :: proc(t: ^testing.T) {
		testkit.begin(t)
		registry_ := registry()
		defer support.arc_release(registry_)
		style_ := style(t)
		defer mln_style.style_destroy(&style_)
		data_ := data()
		defer tile_tile_data_destroy(&data_)
		glyphs_ := glyphs(t)
		defer delete(glyphs_)
		load :: proc(url: string, allocator: runtime.Allocator, glyphs_: ^[]u8) -> (pbf: [dynamic]u8, ok: bool) {
			return slice.clone_to_dynamic(glyphs_^, allocator), true
		}
		layout, err := tile_layout_make(registry_, &style_, "s", every, 0, 0, 0, &data_, load, &glyphs_)
		unwrap(t, err)
		defer tile_layout_destroy(&layout)
		direct, direct_err := tile_layout_run(&layout, tile_tile_data_clone(&data_))
		unwrap(t, direct_err)
		defer laid_out_destroy(&direct)
		codec := codec_make(registry_)
		defer codec_destroy(&codec)
		for _ in 0 ..< 2 {
			job, send_err := codec_send(&codec, &layout, tile_tile_data_clone(&data_))
			unwrap(t, send_err)
			reply := worker_job_run(job)
			defer worker_reply_destroy(&reply)
			crossed, reply_err := codec_reply(&codec, &reply)
			unwrap(t, reply_err)
			defer laid_out_destroy(&crossed)
			testing.expect_value(t, crossed.id, direct.id)
			// The encodings of the buckets and of the index, in temp memory.
			comparable :: proc(laid_out: ^Laid_Out) -> [2][]u8 {
				return {
					encode_buckets(&laid_out.result, context.temp_allocator),
					query_feature_index_encode_grid(laid_out.result.feature_index, context.temp_allocator)[:],
				}
			}
			crossed_encodings, direct_encodings := comparable(&crossed), comparable(&direct)
			testing.expect(t, slice.equal(crossed_encodings[0], direct_encodings[0]), "the buckets")
			testing.expect(t, slice.equal(crossed_encodings[1], direct_encodings[1]), "the feature index")
		}
	}

	@(test)
	bench__tests__a_tile_counts_by_its_area_inside_the_view :: proc(t: ^testing.T) {
		testkit.begin(t)
		share :: proc(x0, x1, y0, y1: f64) -> f64 {
			matrix_ := square(x0, x1, y0, y1)
			return screen_share(&matrix_)
		}
		testkit.expect_abs_diff_eq(t, share(-1.0, 1.0, -1.0, 1.0), 1.0, epsilon = 1e-9)
		testkit.expect_abs_diff_eq(t, share(0.0, 1.0, 0.0, 1.0), 0.25, epsilon = 1e-9)
		testkit.expect_abs_diff_eq(t, share(-3.0, 3.0, -3.0, 3.0), 1.0, epsilon = 1e-9)
		testkit.expect_abs_diff_eq(t, share(0.5, 2.5, -1.0, 1.0), 0.25, epsilon = 1e-9)
		testkit.expect_abs_diff_eq(t, share(2.0, 3.0, 2.0, 3.0), 0.0, epsilon = 1e-9)
		behind := square(-1.0, 1.0, -1.0, 1.0)
		// glam's `w_axis` is the last column.
		for row in 0 ..< 4 {
			behind[row, 3] *= -1.0
		}
		testkit.expect_abs_diff_eq(t, screen_share(&behind), 0.0, epsilon = 1e-9)
	}

	@(test)
	bench__tests__a_cover_splits_into_ideal_stand_in_and_blank :: proc(t: ^testing.T) {
		testkit.begin(t)
		tile :: proc(z: u8, x, y: u32) -> Overscaled_Tile_ID {
			return overscaled_tile_id_make(z, 0, mln_style.canonical_tile_id_make(z, x, y))
		}
		// Four tiles of zoom 2 fill the view, each a quarter of it.
		ideal := []Overscaled_Tile_ID{tile(2, 0, 0), tile(2, 1, 0), tile(2, 0, 1), tile(2, 1, 1)}
		area :: proc(id: Unwrapped_Tile_ID, view_zoom: u8) -> f64 {
			return 0.25 / f64(u32(1) << uint(2 * (id.canonical.z - view_zoom)))
		}
		drawn :: proc(id: Overscaled_Tile_ID) -> Cover_Coverage_Rendered {
			return {overscaled_tile_id_to_unwrapped(id), overscaled_tile_id_data_id(id)}
		}
		rendered := []Cover_Coverage_Rendered {
			// The first, at its own zoom.
			drawn(tile(2, 0, 0)),
			// The second's parent, also the third's and the fourth's.
			drawn(tile(1, 0, 0)),
		}
		coverage := cover_coverage(ideal, rendered, area, 2)
		testing.expect_value(t, coverage, Coverage{ideal = 0.25, stand_in = 0.75, blank = 0.0})

		// Without the parent: two of the fourth's children stand in for
		// half of it, and the second and third are blank.
		rendered = []Cover_Coverage_Rendered{drawn(tile(2, 0, 0)), drawn(tile(3, 2, 2)), drawn(tile(3, 3, 3))}
		coverage = cover_coverage(ideal, rendered, area, 2)
		testing.expect_value(t, coverage, Coverage{ideal = 0.25, stand_in = 0.125, blank = 0.625})

		// A tile of the right place drawn at another zoom, as an overscaled
		// tile is while its own loads, stands in.
		overscaled := overscaled_tile_id_make(3, 0, mln_style.canonical_tile_id_make(2, 0, 0))
		coverage = cover_coverage(ideal[:1], []Cover_Coverage_Rendered{drawn(overscaled)}, area, 2)
		testing.expect_value(t, coverage, Coverage{ideal = 0.0, stand_in = 0.25, blank = 0.0})
	}

	// A style over the empty geometry source `s`: a line layer, a hidden one, one
	// of another source, and symbol layers of the images "known", which the style
	// has, and "unknown". Free it with `mln_style.style_destroy`.
	styled_with_images :: proc(t: ^testing.T) -> mln_style.Style {
		registry_ := registry()
		defer support.arc_release(registry_)
		parsed, err := mln_style.style_from_json(
			registry_.style,
			`{
                "version": 8,
                "glyphs": "local://glyphs/{fontstack}/{range}.pbf",
                "sources": {
                    "s": {"type": "vector", "tiles": ["local://tiles/{z}-{x}-{y}.mvt"]},
                    "other": {"type": "vector", "tiles": ["local://other/{z}-{x}-{y}.mvt"]}
                },
                "layers": [
                    {"id": "roads", "type": "line", "source": "s", "source-layer": "l",
                     "paint": {"line-width": ["interpolate", ["linear"], ["zoom"], 0, 0, 10, 10]}},
                    {"id": "hidden", "type": "line", "source": "s", "source-layer": "l",
                     "layout": {"visibility": "none"}},
                    {"id": "elsewhere", "type": "line", "source": "other", "source-layer": "l"},
                    {"id": "known", "type": "symbol", "source": "s", "source-layer": "l",
                     "layout": {"icon-image": "known"}},
                    {"id": "unknown", "type": "symbol", "source": "s", "source-layer": "l",
                     "layout": {"icon-image": "unknown", "text-field": ["get", "name"], "text-font": ["Test"]}}
                ]
            }`,
		)
		unwrap(t, err)
		image, image_err := mln_style.style_image_make(
			strings.clone("known"),
			mln_style.bitmap_image_make(mln_style.Premultiplied, {2, 2}),
			1.0,
			false,
			make(mln_style.Image_Stretches),
			make(mln_style.Image_Stretches),
			nil,
			nil,
			nil,
		)
		unwrap(t, image_err)
		shared := support.arc_create(image, mln_style.style_image_destroy)
		unwrap(t, mln_style.style_apply(&parsed, shared))
		return parsed
	}

	// A layout is of the visible layers of its source, at the zoom it is shown at,
	// with the style's images and without those the style lacks, and without the
	// glyphs that no range gives. One that can't be made fails.
	@(test)
	port__bench__a_layout_resolves_what_its_layers_need :: proc(t: ^testing.T) {
		testkit.begin(t)
		registry_ := registry()
		defer support.arc_release(registry_)
		style_ := styled_with_images(t)
		defer mln_style.style_destroy(&style_)
		data_ := data()
		defer tile_tile_data_destroy(&data_)

		layout, err := tile_layout_overscaled(registry_, &style_, "s", every, 2, 1, 3, 5, &data_, load_nothing, t)
		unwrap(t, err)
		defer tile_layout_destroy(&layout)
		id := overscaled_tile_id_make(5, 0, mln_style.canonical_tile_id_make(2, 1, 3))
		testing.expect_value(t, layout.id, id)
		testing.expect_value(t, len(layout.style.layers), 3)
		roads := evaluated_layer_recover(mln_style.Line, layout.style.layers[0])
		defer support.arc_release(roads)
		width, constant := roads.paint.line_width.(f32)
		testing.expect(t, constant)
		testing.expect_value(t, width, 5.0)
		testing.expect_value(t, mln_style.sorted_set_len(&layout.available_images.sorted_set), 1)
		testing.expect(t, "known" in layout.resolved.icons)
		testing.expect_value(t, len(layout.resolved.icons), 1)
		testing.expect_value(t, len(layout.resolved.patterns), 0)
		missing := &layout.resolved.missing_images
		testing.expect(t, mln_style.sorted_set_len(missing) == 1 && mln_style.sorted_set_contains(missing, "unknown"))
		laid_out, run_err := tile_layout_run(&layout, tile_tile_data_clone(&data_))
		unwrap(t, run_err)
		defer laid_out_destroy(&laid_out)
		testing.expect_value(t, laid_out.id, id)
		testing.expect_value(t, laid_out_buckets(&laid_out), 3)
		testing.expect(t, laid_out.result.feature_index != nil)
		testing.expect(t, laid_out_bucket(&laid_out, Test_Bucket(Test_Line_Binders), "roads") != nil)
		testing.expect(t, laid_out_bucket(&laid_out, Test_Bucket(Test_Line_Binders), "known") == nil, "another type")
		testing.expect(t, laid_out_bucket(&laid_out, Test_Bucket(Test_Line_Binders), "hidden") == nil, "no bucket")

		expect_failure :: proc(
			t: ^testing.T,
			layout: Tile_Layout,
			err: mln_style.Error,
			message: string,
			loc := #caller_location,
		) {
			layout := layout
			tile_layout_destroy(&layout)
			if testing.expect(t, err != nil, "a layout", loc = loc) {
				testing.expect_value(t, err.message, message, loc = loc)
			}
		}
		none, none_err := tile_layout_make(registry_, &style_, "none", every, 0, 0, 0, &data_, load_nothing, t)
		expect_failure(t, none, none_err, "the style has no source none")
		none, none_err = tile_layout_overscaled(registry_, &style_, "s", every, 2, 1, 3, 1, &data_, load_nothing, t)
		expect_failure(t, none, none_err, "tile 2/1/3 shown at zoom 1")
		broken :: proc(url: string, allocator: runtime.Allocator, _: ^testing.T) -> (pbf: [dynamic]u8, ok: bool) {
			return slice.clone_to_dynamic([]u8{0xff}, allocator), true
		}
		none, none_err = tile_layout_make(registry_, &style_, "s", every, 0, 0, 0, &data_, broken, t)
		testing.expect(t, none_err != nil)
		if none_err != nil {
			testing.expect_value(t, none_err.kind, mln_style.Error_Kind.Failed)
			testing.expectf(
				t,
				strings.has_prefix(none_err.message, "local://glyphs/Test/0-255.pbf: "),
				"%q names the range",
				none_err.message,
			)
		}
		tile_layout_destroy(&none)
	}

	// The thread's buckets are found by their keys until each is released, and
	// their indexes start again once none is held.
	@(test)
	port__bench__buckets_are_held_until_they_are_released :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		registry_ := registry()
		defer support.arc_release(registry_)
		style_ := style(t)
		defer mln_style.style_destroy(&style_)
		data_ := data()
		defer tile_tile_data_destroy(&data_)
		layout, err := tile_layout_make(registry_, &style_, "s", only_lines, 0, 0, 0, &data_, load_nothing, t)
		unwrap(t, err)
		defer tile_layout_destroy(&layout)
		laid_out, run_err := tile_layout_run(&layout, tile_tile_data_clone(&data_))
		unwrap(t, run_err)
		defer laid_out_destroy(&laid_out)
		id := laid_out.id
		tile := render_tile_of_tile_id(overscaled_tile_id_to_unwrapped(id), id, false)
		defer render_tile_destroy(&tile)
		tile.slot = 7

		buckets := held_buckets_take()
		expect_absent(t, held_buckets_hold(&buckets, Test_Bucket(Test_Line_Binders), &laid_out, "names", &tile))
		expect_absent(t, held_buckets_hold(&buckets, int, &laid_out, "roads", &tile)) // another type
		keys: [2]Bucket_Key
		for &key, i in keys {
			held, ok := held_buckets_hold(&buckets, Test_Bucket(Test_Line_Binders), &laid_out, "roads", &tile)
			testing.expect(t, ok)
			expected := Bucket_Key {
				bucket = i,
				slot   = 7,
				tile   = overscaled_tile_id_data_id(id),
				source = Source_Key(0),
			}
			testing.expect_value(t, held, expected)
			key = held
		}
		held_buckets_restore(buckets)

		// Whether the thread has the bucket of each key.
		held :: proc(keys: []Bucket_Key) -> [2]bool {
			buckets := held_buckets_take()
			has: [2]bool
			for &key, i in keys {
				bucket := buckets.laid_buckets.vtable.bucket(&buckets.laid_buckets, &key)
				id, identified := buckets.laid_buckets.vtable.id(&buckets.laid_buckets, &key)
				has[i] = bucket != nil && identified && id == erased_bucket_id(bucket)
			}
			held_buckets_restore(buckets)
			return has
		}
		testing.expect_value(t, held(keys[:]), [2]bool{true, true})
		held_buckets_release(&keys[0])
		testing.expect_value(t, held(keys[:]), [2]bool{false, true})
		buckets = held_buckets_take()
		testing.expect_value(t, len(buckets.copies), 2)
		held_buckets_restore(buckets)
		held_buckets_release(&keys[1])
		testing.expect_value(t, held(keys[:]), [2]bool{false, false})
		buckets = held_buckets_take()
		testing.expect_value(t, len(buckets.copies), 0)
		held_buckets_restore(buckets)
		held_buckets_release(&keys[1]) // None is held: nothing happens.
	}

	// The ground of a tile is its part of the DEM's, raised; a DEM that isn't
	// square has none.
	@(test)
	port__bench__the_ground_of_a_tile_is_its_dems :: proc(t: ^testing.T) {
		testkit.begin(t)
		terrarium := mln_style.Raster_Encoding_Terrarium{}
		image := mln_style.bitmap_image_make(mln_style.Premultiplied, {4, 4})
		defer mln_style.bitmap_image_destroy(&image)
		for start := 0; start < len(image.data); start += 4 {
			texel := [4]u8{128, 10, 0, 255} // 10 meters.
			copy(image.data[start:], texel[:])
		}
		tile := overscaled_tile_id_make(1, 0, mln_style.canonical_tile_id_make(1, 1, 0))
		dem := overscaled_tile_id_make(0, 0, mln_style.canonical_tile_id_make(0, 0, 0))
		ground, err := bench_ground(tile, dem, &image, terrarium, 1.5)
		testing.expectf(t, err == nil, "%v", err)
		defer support.arc_release(ground)
		testing.expect_value(t, len(ground.tiles), 1)
		testing.expect_value(t, ground.tiles[0].id, tile)
		inside, _ := mln_style.lat_lng_make(45.0, 90.0)
		expect_present(t, elevation_at(&ground.elevation, inside), 15.0)
		oblong := mln_style.bitmap_image_make(mln_style.Premultiplied, {4, 2})
		defer mln_style.bitmap_image_destroy(&oblong)
		none, oblong_err := bench_ground(tile, dem, &oblong, terrarium, 1.5)
		testing.expect(t, none == nil && oblong_err != nil)
	}

	// The coverage of an update is the average of the sources that want tiles, of
	// what they draw and don't hold to fade, once it is measured, and until it is
	// taken. The state is the process's, so this runs in a process of its own.
	@(test)
	port__bench__an_update_reports_its_coverage_once :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.in_child_run() {
			run, ran := testkit.child_run(t, {#procedure})
			if ran {
				testing.expectf(t, run.exited && run.exit_code == 0, "the child printed:\n%s", run.output)
			}
			return
		}
		pool_ := pool_local()
		defer pool_destroy(&pool_)
		group := task_group_make(&pool_)
		defer task_group_destroy(&group)
		store := tile_store(&group, inline_workers_create())
		defer tile_store_destroy(&store)
		transform := transform_make(.Height_Only)
		defer transform_destroy(&transform)
		testing.expect(t, transform_resize(&transform, {512, 512}) == nil)
		world := overscaled_tile_id_make(0, 0, mln_style.canonical_tile_id_make(0, 0, 0))
		// The first source draws the world, the second one holds it to fade, and the
		// third one wants nothing.
		for i in 0 ..< 3 {
			key := tile_store_add_source(
				&store,
				strings.clone(fmt.tprintf("s%d", i), store.ctx.allocator),
				given(.Geometry),
			)
			source, ok := &store.sources[key]
			testing.expect(t, ok)
			if i == 2 {
				continue
			}
			append(&source.ideal, world)
			id := overscaled_tile_id_data_id(world)
			source_tiles_insert(
				source,
				Tile{id = id, load = tile_store_loading_load_make(), pipeline = pipeline_make(.Geometry, {}, 0, {})},
			)
			entry := Rendered {
				key             = id,
				held_since      = u64(1) if i == 1 else nil,
				needs_rendering = i == 0,
			}
			mln_style.sorted_map_insert(&source.rendered, overscaled_tile_id_to_unwrapped(world), entry)
		}
		observe_cover(&transform.state.view, &store)
		testing.expect_value(t, take_coverage(), nil) // Nothing measures yet.
		measure_coverage()
		observe_cover(&transform.state.view, &store)
		coverage, some := take_coverage().?
		testing.expect(t, some)
		testkit.expect_abs_diff_eq(t, coverage.ideal, 0.5, epsilon = 1e-9)
		testkit.expect_abs_diff_eq(t, coverage.stand_in, 0.0, epsilon = 1e-9)
		testkit.expect_abs_diff_eq(t, coverage.blank, 0.5, epsilon = 1e-9)
		testing.expect_value(t, take_coverage(), nil)

		// A view of the globe isn't measured, and drops what was.
		observe_cover(&transform.state.view, &store)
		transform_set_projection(&transform, view_projection_vertical_perspective())
		testing.expect(t, view_is_globe(&transform.state.view))
		observe_cover(&transform.state.view, &store)
		testing.expect_value(t, take_coverage(), nil)
	}

	// Tiles that stand in for a tile count for no more than it.
	@(test)
	port__bench__stand_ins_cover_no_more_than_their_tile :: proc(t: ^testing.T) {
		testkit.begin(t)
		tile :: proc(z: u8, x, y: u32) -> Overscaled_Tile_ID {
			return overscaled_tile_id_make(z, 0, mln_style.canonical_tile_id_make(z, x, y))
		}
		rendered: [6]Cover_Coverage_Rendered
		for id, i in ([6]Overscaled_Tile_ID{tile(1, 0, 0), tile(1, 1, 0), tile(1, 0, 1), tile(1, 1, 1), tile(2, 0, 0), tile(2, 3, 3)}) {
			rendered[i] = {overscaled_tile_id_to_unwrapped(id), overscaled_tile_id_data_id(id)}
		}
		area :: proc(id: Unwrapped_Tile_ID, world: f64) -> f64 {
			return world / f64(u32(1) << uint(2 * id.canonical.z))
		}
		coverage := cover_coverage({tile(0, 0, 0)}, rendered[:], area, 1.0)
		testing.expect_value(t, coverage, Coverage{ideal = 0.0, stand_in = 1.0, blank = 0.0})
	}

	// Each job that a codec sends is a later generation of its tile's.
	@(test)
	port__bench__a_codec_numbers_its_jobs :: proc(t: ^testing.T) {
		testkit.begin(t)
		registry_ := registry()
		defer support.arc_release(registry_)
		style_ := style(t)
		defer mln_style.style_destroy(&style_)
		data_ := data()
		defer tile_tile_data_destroy(&data_)
		layout, err := tile_layout_make(registry_, &style_, "s", only_lines, 0, 0, 0, &data_, load_nothing, t)
		unwrap(t, err)
		defer tile_layout_destroy(&layout)
		codec := codec_make(registry_)
		defer codec_destroy(&codec)
		for generation in 1 ..= u64(2) {
			job, send_err := codec_send(&codec, &layout, tile_tile_data_clone(&data_))
			unwrap(t, send_err)
			defer worker_job_destroy(&job)
			id, is_tile := job.id.(Job_Id_Tile)
			testing.expect(t, is_tile)
			testing.expect_value(t, id.generation, generation)
		}
	}

	// Each render tile is of its tile, with the matrices that the view gives it.
	@(test)
	port__bench__render_tiles_have_their_matrices :: proc(t: ^testing.T) {
		testkit.begin(t)
		transform := transform_make(.Height_Only)
		defer transform_destroy(&transform)
		testing.expect(t, transform_resize(&transform, {512, 512}) == nil)
		transform_jump_to(&transform, &Camera_Options{zoom = 1.0})
		view := &transform.state.view
		ids := []Overscaled_Tile_ID {
			overscaled_tile_id_make(3, 1, mln_style.canonical_tile_id_make(1, 1, 0)),
			overscaled_tile_id_make(1, 0, mln_style.canonical_tile_id_make(1, 0, 1)),
		}
		tiles := render_tiles(ids, view)
		defer {
			support.destroy_all(tiles[:], render_tile_destroy)
			delete(tiles, context.allocator)
		}
		testing.expect_value(t, len(tiles), 2)
		parameters := transform_parameters_make(view)
		defer transform_parameters_destroy(&parameters)
		for &tile, i in tiles {
			testing.expect_value(t, render_tile_overscaled_tile_id(&tile), ids[i])
			testing.expect(t, !tile.tile_hold_for_fade)
			expected := glam.d_mat4_mul_mat4(
				parameters.proj_matrix,
				view_tile_matrix(view, overscaled_tile_id_to_unwrapped(ids[i])),
			)
			testing.expect(t, tile.matrix_ == expected, "its matrix")
		}
	}

	when HAS_CACHE_DATABASE {
		// A region that is downloaded is in the database and asks the network for its
		// style once the worker runs, on the caller's thread.
		@(test)
		port__bench__a_region_downloads_when_the_worker_runs :: proc(t: ^testing.T) {
			testkit.begin(t)
			Quiet_Observer :: struct {
				using arc:               support.Arc,
				offline_region_observer: Offline_Region_Observer,
				dropped:                 ^int, // Borrowed: valid during the test.
			}
			@(static, rodata)
			quiet_vtable := Offline_Region_Observer_VTable{}
			observer_create :: proc(dropped: ^int) -> ^Offline_Region_Observer {
				self := support.arc_create(Quiet_Observer{dropped = dropped}, proc(self: ^Quiet_Observer) {
					self.dropped^ += 1
				})
				self.offline_region_observer = {
					owner  = &self.arc,
					vtable = &quiet_vtable,
				}
				return &self.offline_region_observer
			}
			network := stub_file_source_create(.Synchronous)
			defer file_source_release(&network.file_source)
			// The network never answers.
			stub_file_source_set_response(network, .Style, {
				call = proc(env: rawptr, resource: ^Resource) -> Maybe(Response) {
					return nil
				},
			})
			worker := region_worker_region_worker_make(
				":memory:",
				file_source_retain(&network.file_source),
				registry(),
			)
			dropped := 0
			made, make_err := offline_tile_pyramid_region_definition_make(
				"http://127.0.0.1/style.json",
				mln_style.LAT_LNG_BOUNDS_WORLD,
				0.0,
				1.0,
				1.0,
				false,
			)
			unwrap(t, make_err)
			definition := Offline_Region_Definition(made)
			defer offline_region_definition_destroy(&definition)
			err := region_worker_region_worker_download(&worker, &definition, observer_create(&dropped))
			testing.expectf(t, err == nil, "%v", err)
			testing.expect_value(t, dropped, 0)
			regions, list_err := offline_database_list_regions(&worker.worker.db)
			testing.expect(t, list_err == nil)
			testing.expect_value(t, len(regions), 1)
			offline_regions_destroy(&regions)

			testing.expect(t, region_worker_region_worker_run(&worker), "there was work")
			requests := stub_file_source_requests(network)
			defer stub_file_source_resources_destroy(&requests)
			testing.expect(t, len(requests) > 0 && requests[0].url == "http://127.0.0.1/style.json")
			region_worker_region_worker_destroy(&worker)
			testing.expect_value(t, dropped, 1)
		}
	}
}
