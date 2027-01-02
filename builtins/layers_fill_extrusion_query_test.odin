#+test
#+private file
package mln_builtins

@(require) import "core:fmt" // feature: layer-fill-extrusion
@(require) import "core:math" // feature: layer-fill-extrusion
@(require) import "core:os" // feature: layer-fill-extrusion
import "core:testing"
@(require) import mln_engine "mln:engine" // feature: layer-fill-extrusion
@(require) import mln_style "mln:style" // feature: layer-fill-extrusion
import "mln:support"
import "mln:support/testkit"

@(test)
layers__fill_extrusion__query__tests__a_query_in_a_courtyard_misses_the_roof :: proc(t: ^testing.T) {
	testkit.begin(t)
	corners :: proc(min_, max_: f32) -> [4][2]f32 {
		return {{min_, min_}, {max_, min_}, {max_, max_}, {min_, max_}}
	}
	outer, hole := corners(0.0, 10.0), corners(3.0, 7.0)
	roof := [][][2]f32{outer[:], hole[:]}
	testing.expect(t, !meets_roof({{5.0, 5.0}}, roof))
	query := corners(4.0, 6.0)
	testing.expect(t, !meets_roof(query[:], roof))
	testing.expect(t, meets_roof({{1.0, 1.0}}, roof))
	query = corners(2.0, 6.0)
	testing.expect(t, meets_roof(query[:], roof))
	query = corners(-1.0, 11.0)
	testing.expect(t, meets_roof(query[:], roof))
}

// The words of a line of testdata/layers_fill_layouts/hits.txt.
Words :: struct {
	rest: string, // Borrowed: valid while the file's text is.
}

next_f64 :: proc(words: ^Words) -> f64 {
	word, _ := support.split_whitespace_next(&words.rest)
	value, ok := support.parse_f64(word)
	assert(ok, "a number")
	return value
}

next_int :: proc(words: ^Words) -> int {
	return support.saturating_cast(int, next_f64(words))
}

when FEATURE_LAYER_FILL_EXTRUSION {
	when FEATURE_FILL_EXTRUSION_ROOF {
		// Points and boxes of the screen meet generated extrusions, under flat and
		// pitched roofs, on Mercator and on the globe, as far from the camera as
		// the oracle says (testdata/layers_fill_layouts/README.md).
		@(test)
		port__layers__fill_extrusion__query__queries_hit_as_rust :: proc(t: ^testing.T) {
			testkit.begin(t)
			// The roofs are laid out with the thread's shared tessellator.
			defer support.run_thread_destructors()
			hits, misses := expect_hits(t, nil, "")
			testing.expect(t, hits == 470 && misses == 810)
		}
	}

	// The text of testdata/layers_fill_layouts's file `name`, in temp memory; none
	// where it can't be read, which fails the test.
	hits_text :: proc(t: ^testing.T, name: string) -> string {
		path := testkit.package_file(fmt.tprintf("testdata/layers_fill_layouts/%s", name))
		text, read_err := os.read_entire_file(path, context.temp_allocator)
		testing.expectf(t, read_err == nil, "%s: %v", path, read_err)
		return string(text)
	}

	// Checks the queries of hits.txt over `ground`, if any, of the tile that it is
	// of: against `answers`, a line for each case with a word for each query, or
	// against hits.txt's own where that is empty. Counts the expected hits and
	// misses.
	expect_hits :: proc(
		t: ^testing.T,
		ground: Maybe(mln_engine.Tile_Ground),
		answers: string,
	) -> (
		hits: int,
		misses: int,
	) {
		center, _ := mln_style.unwrapped_lat_lng_make(40.7722, -73.9929)
		tile := mln_engine.overscaled_tile_id_make(14, 0, mln_style.canonical_tile_id_make(14, 4824, 6156))
		rest, answers := hits_text(t, "hits.txt"), answers
		over_ground := answers != ""
		for line in support.lines_next(&rest) {
			words := Words{line}
			case_answers, _ := support.lines_next(&answers)
			case_ := next_int(&words)
			width, height := u32(next_int(&words)), u32(next_int(&words))
			globe := next_int(&words) != 0
			zoom := next_f64(&words)
			pitch := next_f64(&words)
			bearing := next_f64(&words)
			state := mln_engine.transform_state_default()
			defer mln_engine.transform_state_destroy(&state)
			mln_engine.transform_state_set_size(&state, {width, height})
			if globe {
				mln_engine.transform_state_set_projection(&state, mln_engine.view_projection_vertical_perspective())
			}
			mln_engine.transform_state_set_lat_lng_zoom(&state, &center, zoom)
			mln_engine.transform_state_set_pitch(&state, math.to_radians(pitch))
			mln_engine.transform_state_set_bearing_rad(&state, math.to_radians(bearing))
			view := &state.view
			projector := mln_engine.tile_projector_make(view, mln_engine.overscaled_tile_id_to_unwrapped(tile))

			extrusion: Extrusion
			extrusion.roof.shape = mln_style.Fill_Extrusion_Roof_Shape_Type(next_int(&words))
			extrusion.roof.direction = f32(next_f64(&words))
			extrusion.roof.orientation = mln_style.Fill_Extrusion_Roof_Orientation_Type(next_int(&words))
			extrusion.roof.world = mln_engine.view_world(view)
			extrusion.base = next_f64(&words)
			extrusion.height = next_f64(&words)
			extrusion.roof_height = next_f64(&words)
			extrusion.offset.x = f32(next_f64(&words))
			extrusion.offset.y = f32(next_f64(&words))
			geometry := mln_style.tile_feature_geometry_collection_make()
			defer mln_style.tile_feature_geometry_collection_destroy(&geometry)
			ring_count := next_int(&words)
			for _ in 0 ..< ring_count {
				ring := make(mln_style.Geometry_Coordinates)
				point_count := next_int(&words)
				for _ in 0 ..< point_count {
					x := i16(next_int(&words))
					append(&ring, [2]i16{x, i16(next_int(&words))})
				}
				append(&geometry.rings, ring)
			}

			query_count := next_int(&words)
			for query in 0 ..< query_count {
				screen := make([dynamic]mln_engine.Screen_Coordinate, context.temp_allocator)
				corner_count := next_int(&words)
				for _ in 0 ..< corner_count {
					x := next_f64(&words)
					append(&screen, mln_engine.Screen_Coordinate{x, next_f64(&words)})
				}
				mask := mln_engine.Tile_Mask(mln_engine.Tile_Mask_Whole{})
				region := mln_engine.Query_Region {
					screen               = screen[:],
					view                 = view,
					projector            = &projector,
					tile_id              = tile,
					mask                 = &mask,
					pixels_to_tile_units = 1.0,
					ground               = ground,
				}
				met := hit(&region, &geometry, &extrusion)
				expected, _ := support.split_whitespace_next(&words.rest)
				if over_ground {
					expected, _ = support.split_whitespace_next(&case_answers)
				}
				distance_, at := met.(f64)
				if expected == "miss" {
					misses += 1
					testing.expectf(t, !at, "case %d, query %d: hit at %v", case_, query, distance_)
				} else {
					hits += 1
					far, _ := support.parse_f64(expected)
					testing.expectf(
						t,
						at && testkit.golden_float(distance_, far),
						"case %d, query %d: %v, not %v",
						case_,
						query,
						met,
						far,
					)
				}
			}
		}
		return hits, misses
	}
}

// The ground comes from `mln_engine.bench_ground`, which exists with the
// `bench` feature.
when FEATURE_LAYER_FILL_EXTRUSION && mln_engine.FEATURE_BENCH {
	// The same queries meet the same extrusions where the oracle says when they
	// stand on uneven ground, each polygon on the height under its centroid,
	// and those from the ground up reach 10 m into it.
	@(test)
	port__layers__fill_extrusion__query__queries_hit_over_terrain_as_rust :: proc(t: ^testing.T) {
		testkit.begin(t)
		// The roofs are laid out with the thread's shared tessellator.
		defer support.run_thread_destructors()
		// The oracle's `dem`: it rises 2 m a pixel eastward and 1 m southward.
		image := mln_style.bitmap_image_make(mln_style.Premultiplied, {16, 16})
		defer mln_style.bitmap_image_destroy(&image)
		for i in 0 ..< len(image.data) / 4 {
			x, y := i % 16, i / 16
			height := 32768 + 5 + 2 * x + y
			copy(image.data[4 * i:], []u8{u8(height >> 8), u8(height & 0xff), u8((x * 37 + y * 11) & 0xff), 255})
		}
		tile := mln_engine.overscaled_tile_id_make(14, 0, mln_style.canonical_tile_id_make(14, 4824, 6156))
		elevation, err := mln_engine.bench_ground(tile, tile, &image, mln_style.Raster_Encoding_Terrarium{}, 1.5)
		if message, failed := err.?; failed {
			testing.fail_now(t, message)
		}
		defer support.arc_release(elevation)
		frame := mln_engine.Frame_Ground {
			elevation = elevation,
		}
		ground := mln_engine.frame_ground_tile(&frame, mln_engine.overscaled_tile_id_to_unwrapped(tile))
		answers := hits_text(t, "ground_hits.txt")
		if answers == "" {
			return
		}
		hits, misses := expect_hits(t, ground, answers)
		testing.expect(t, hits == 427 && misses == 853)
	}
}
