#+test
#+private file
package mln_engine

// Which tiles a source requests for a map's tile options: the levels of detail
// it loads far from the camera, the coarser zoom it prefetches, and the one
// tile of tile mode. Each case takes its camera and options from the update a
// map publishes, so the map's settings, in the units it takes them in, are what
// the source sees.

import "core:fmt"
import "core:slice"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// What `map_update` changes of a map's tile settings; nil leaves a setting.
Tile_Changes :: struct {
	prefetch_zoom_delta: Maybe(u8),
	lod_zoom_tolerance:  Maybe(f64),
	lod_zoom_shift:      Maybe(f64),
}

// The update that a map of `size` pixels square in `mode` publishes for a
// style without sources in `projection`, after `tile` changes its tile
// settings and `camera` moves it. A still mode's map publishes it for a
// still image. A strong reference; release it with `support.arc_release`.
@(require_results)
map_update :: proc(
	mode: Map_Mode,
	size: u32,
	projection: string,
	tile: Tile_Changes,
	camera: ^Camera_Options,
) -> ^Update_Parameters {
	options := MAP_OPTIONS_DEFAULT
	options.map_mode = mode
	options.size = {size, size}
	file_source := stub_file_source_create(.Manual)
	pool_ := pool()
	defer pool_destroy(&pool_)
	map_, err := map_with_file_source(&file_source.file_source, options, registry(), &pool_)
	defer map_destroy(&map_)
	fmt.assertf(err == nil, "map")
	{
		clock := map_frame_clock(&map_)
		defer transform_frame_clock_destroy(&clock)
		hold_clock(&clock)
	}
	map_load_style_json(
		&map_,
		fmt.tprintf("%s%s%s", `{"version":8,"projection":{"type":"`, projection, `"},"sources":{},"layers":[]}`),
	)
	settings: Tile_Settings
	{
		snapshot := map_snapshot(&map_)
		defer map_snapshot_destroy(&snapshot)
		settings = snapshot.tile
	}
	settings.prefetch_zoom_delta = tile.prefetch_zoom_delta.? or_else settings.prefetch_zoom_delta
	settings.lod_zoom_tolerance = tile.lod_zoom_tolerance.? or_else settings.lod_zoom_tolerance
	settings.lod_zoom_shift = tile.lod_zoom_shift.? or_else settings.lod_zoom_shift
	map_set_tile_settings(&map_, &settings)
	camera_err := map_set_camera_settings(
		&map_,
		&Camera_Settings_Options{max_pitch = Pitch_Limit(f64(60.0)), bearing = Bearing_Limit(Bearing_Limit_Free{})},
	)
	fmt.assertf(camera_err == nil, "the camera settings apply")
	map_jump_to(&map_, camera)
	if mode != .Continuous {
		still_err := map_request_still_image(&map_)
		fmt.assertf(still_err == nil, "a still image")
	}
	reader := map_update_reader(&map_)
	defer update_reader_destroy(&reader)
	update_, ok := update_reader_latest(&reader)
	fmt.assertf(ok, "an update")
	// The parameters move out of the update.
	return update_.parameters
}

// The tiles, as zoom, x and y, that one update of a fresh `kind` source of
// `tileset` requests for the frame of `update_`. Takes ownership of `tileset`.
// Returns temp memory.
@(require_results)
requested :: proc(
	update_: ^Update_Parameters,
	kind: Tiled,
	tileset: mln_style.Partial_Tileset,
) -> []Requested_Tiles_Result {
	test := source_test_make()
	defer source_test_destroy(&test)
	file_source := stub_file_source_create(.Manual)
	defer support.arc_release(file_source)
	parameters := Tile_Parameters {
		pixel_ratio             = update_.pixel_ratio,
		view                    = &update_.view,
		min_zoom                = update_.min_zoom,
		max_zoom                = update_.max_zoom,
		file_source             = file_source_retain(&file_source.file_source),
		mode                    = update_.mode,
		time                    = update_.time_point,
		prefetch_zoom_delta     = update_.prefetch_zoom_delta,
		tile_lod_zoom_tolerance = update_.tile_lod_zoom_tolerance,
		tile_lod_zoom_shift     = update_.tile_lod_zoom_shift,
		subdivision_granularity = update_.subdivision_granularity,
		global_state            = nil,
		font_faces              = nil,
		glyph_url               = "glyphs/{fontstack}/{range}.pbf",
		placement_commits       = 0,
		terrain                 = nil,
	}
	defer tile_parameters_destroy(&parameters)
	source := tiled_source(kind, tileset)
	defer mln_style.source_destroy(&source)
	store := source_test_store(&test)
	defer tile_store_destroy(&store)
	render_source := create_render_source(&source, &store)
	defer render_source_destroy(&render_source)
	layers := tiled_layers(kind)
	defer layers_destroy(&layers)
	render_source_update(&render_source, &store, mln_style.source_clone(&source), layers[:], true, true, &parameters)
	resources := stub_file_source_requests(file_source)
	defer stub_file_source_resources_destroy(&resources)
	return requested_tiles(resources[:], context.temp_allocator)
}

// The zooms of `tiles`, each once, in order, in temp memory.
@(require_results)
zooms_of :: proc(tiles: []Requested_Tiles_Result) -> []u8 {
	zooms := make([dynamic]u8, context.temp_allocator)
	for tile in tiles {
		if !slice.contains(zooms[:], tile.z) {
			append(&zooms, tile.z)
		}
	}
	slice.sort(zooms[:])
	return zooms[:]
}

// The level of detail options decide how many tiles a 256 pixel still
// image over the equator requests from a vector source of zooms 0 to 18:
// the zoom shift moves the cover's zoom, and the zoom tolerance decides how
// much of a pitched view keeps it.
@(test)
source__tests__tile_options__the_level_of_detail_options_pick_the_tiles_a_source_requests :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	DEFAULT :: DEFAULT_ZOOM_TOLERANCE
	Case :: struct {
		name:       string,
		zoom:       f64,
		pitch:      f64,
		tolerance:  f64,
		zoom_shift: f64,
		tiles:      int,
	}
	cases := [?]Case {
		{"a shift of four zooms in", 12.0, 0.0, DEFAULT, 4.0, 100},
		{"a shift of four zooms out", 12.0, 0.0, DEFAULT, -4.0, 4},
		{"a pitched view at the default tolerance", 10.0, 60.0, DEFAULT, 4.0, 328},
		{"a pitched view at a tolerance of a level", 10.0, 60.0, 1.0, 4.0, 150},
		{"a pitched view at no tolerance", 10.0, 60.0, 0.0, 4.0, 70},
	}
	for &c in cases {
		tile := Tile_Changes {
			prefetch_zoom_delta = 0,
			lod_zoom_tolerance  = c.tolerance,
			lod_zoom_shift      = c.zoom_shift,
		}
		camera := Camera_Options {
			zoom  = c.zoom,
			pitch = c.pitch,
		}
		update_ := map_update(.Static, 256, "mercator", tile, &camera)
		defer support.arc_release(update_)
		tileset := tiles_tileset()
		tileset.max_zoom = 18
		tiles := len(requested(update_, .Vector, tileset))
		testing.expectf(t, tiles == c.tiles, "%s: %v != %v", c.name, tiles, c.tiles)
	}
}

// A view just below a source's lowest zoom requests the source's tiles
// where the camera magnifies them to that zoom, and none where it doesn't:
// on a flat map, pitched, with each tile at the zoom its size on screen
// calls for. At the default tolerance every tile keeps the view's zoom,
// which the source has no tiles of.
@(test)
source__tests__tile_options__a_view_below_a_sources_lowest_zoom_requests_the_tiles_it_magnifies :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	Case :: struct {
		tolerance: f64,
		zooms:     []u8,
	}
	cases := [?]Case{{0.0, {14}}, {DEFAULT_ZOOM_TOLERANCE, {}}}
	for &c in cases {
		tile := Tile_Changes {
			prefetch_zoom_delta = 0,
			lod_zoom_tolerance  = c.tolerance,
		}
		camera := Camera_Options {
			zoom  = 13.9,
			pitch = 60.0,
		}
		update_ := map_update(.Static, 512, "mercator", tile, &camera)
		defer support.arc_release(update_)
		tileset := tiles_tileset()
		tileset.min_zoom = 14
		tileset.max_zoom = 18
		tiles := requested(update_, .Vector, tileset)
		zooms := zooms_of(tiles)
		testing.expectf(t, slice.equal(zooms, c.zooms), "tolerance %v: %v != %v", c.tolerance, zooms, c.zooms)
	}
}

// A source requests the tiles of its view's zoom and, with a prefetch zoom
// delta, four by default, a tile that many zooms coarser, no coarser than
// its tileset's minzoom, on a flat map as on the globe.
@(test)
source__tests__tile_options__the_prefetch_zoom_delta_requests_a_coarser_zoom_down_to_the_minzoom :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	Case :: struct {
		projection: string,
		min_zoom:   u8,
		delta:      Maybe(u8),
		zooms:      []u8,
	}
	cases := [?]Case {
		{"mercator", 0, 0, {8}},
		{"mercator", 0, nil, {4, 8}},
		{"mercator", 0, 5, {3, 8}},
		{"mercator", 2, 20, {2, 8}},
		{"vertical-perspective", 0, nil, {4, 8}},
	}
	for &c in cases {
		center, center_err := mln_style.lat_lng_make(40.7, -74.0)
		testing.expect(t, center_err == nil, "a location")
		camera := Camera_Options {
			center = center,
			zoom   = 8.0,
		}
		update_ := map_update(.Continuous, 512, c.projection, {prefetch_zoom_delta = c.delta}, &camera)
		defer support.arc_release(update_)
		tileset := tiles_tileset()
		tileset.min_zoom = c.min_zoom
		tiles := requested(update_, .Vector, tileset)
		zooms := zooms_of(tiles)
		testing.expectf(
			t,
			slice.equal(zooms, c.zooms),
			"%s, minzoom %v, delta %v: %v != %v",
			c.projection,
			c.min_zoom,
			c.delta,
			zooms,
			c.zooms,
		)
	}
}

// A tile mode map draws in the registered projection its style names, and
// a view centered on a tile of that projection's grid at its zoom requests
// that one tile, though its neighbors touch the view's edges.
@(test)
source__tests__tile_options__tile_mode_requests_one_tile_of_the_registered_projections_grid :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	// The identity's tile 1/1/0 spans lng 0 to 90 and lat 0 to 90.
	center, center_err := mln_style.lat_lng_make(45.0, 45.0)
	testing.expect(t, center_err == nil, "a location")
	camera := Camera_Options {
		center = center,
		zoom   = 1.0,
	}
	update_ := map_update(.Tile, 512, "identity", {}, &camera)
	defer support.arc_release(update_)
	testing.expect_value(t, mln_style.world_mapping_name(view_world(&update_.view)), "identity")
	tiles := requested(update_, .Raster, tiles_tileset())
	testing.expectf(t, slice.equal(tiles, []Requested_Tiles_Result{{1, 1, 0}}), "%v", tiles)
}

// On the globe near a pole, a zoomed-out view whose Mercator zoom is below
// `min_zoom` (0) keeps its negative zoom instead of clamping up to 0 and
// inflating equatorial detail.
@(test)
source__tests__tile_options__a_polar_globe_view_below_zoom_zero_does_not_inflate_equatorial_detail :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	center, center_err := mln_style.lat_lng_make(85.0, 0.0)
	testing.expect(t, center_err == nil, "a location")
	// Equatorial zoom ~0.5: at 85° N, view_zoom(&view) is around -3.0.
	globe := view_projection_vertical_perspective()
	defer view_projection_destroy(&globe)
	zoom := 0.5 + view_projection_zoom_delta_for_latitudes(&globe, 0.0, 85.0)
	camera := Camera_Options {
		center = center,
		zoom   = zoom,
	}

	update_ := map_update(.Static, 512, "vertical-perspective", {prefetch_zoom_delta = 0}, &camera)
	defer support.arc_release(update_)
	view_zoom_ := view_zoom(&update_.view)
	testing.expectf(t, view_zoom_ < -2.0, "expected negative polar zoom, got %v", view_zoom_)
	tiles := requested(update_, .Vector, tiles_tileset())
	testing.expectf(t, slice.equal(tiles, []Requested_Tiles_Result{{0, 0, 0}}), "%v", tiles)
}
