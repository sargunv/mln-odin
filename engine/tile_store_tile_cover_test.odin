#+test
#+private file
package mln_engine

import "base:intrinsics"
import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

ZOOM_RANGE :: mln_style.Range(u8){0, 14}

ll :: proc(lat: f64, lon: f64) -> mln_style.Lat_Lng {
	location, err := mln_style.lat_lng_make(lat, lon)
	fmt.assertf(err == nil, "%v, %v is no location", lat, lon)
	return location
}

os_ :: overscaled_tile_id_from_zxy

osw :: proc(overscaled_z: u8, wrap: i16, z: u8, x: u32, y: u32) -> Overscaled_Tile_ID {
	return overscaled_tile_id_make(overscaled_z, wrap, mln_style.canonical_tile_id_make(z, x, y))
}

cn :: mln_style.canonical_tile_id_make

// A tile's zoom, column and row.
Ids_Tile :: struct {
	z: u8,
	x: u32,
	y: u32,
}

// In temp memory.
ids :: proc(tiles: []Ids_Tile) -> []Overscaled_Tile_ID {
	made := make([]Overscaled_Tile_ID, len(tiles), context.temp_allocator)
	for tile, i in tiles {
		made[i] = os_(tile.z, tile.x, tile.y)
	}
	return made
}

// A Mercator view `width` by `height` pixels. Free it with
// `transform_destroy`.
transform :: proc(width: u32, height: u32) -> Transform {
	transform_ := transform_make(.Height_Only)
	limits_err := transform_set_limits(&transform_, camera_limits_fixed())
	fmt.assertf(limits_err == nil, "the limits don't fit")
	size_err := transform_resize(&transform_, {width, height})
	fmt.assertf(size_err == nil, "%v by %v is no size", width, height)
	return transform_
}

set_max_pitch :: proc(transform_: ^Transform, max_pitch: f64) {
	limits := transform_.state.limits
	limits.max_pitch = max_pitch
	err := transform_set_limits(transform_, limits)
	fmt.assertf(err == nil, "a pitch of %v is no limit", max_pitch)
}

// `transform_jump_to` for a camera that a call returned.
jump_to :: proc(transform_: ^Transform, camera: Camera_Options) {
	camera := camera
	transform_jump_to(transform_, &camera)
}

// A globe view `size` pixels square, pitched up to 80 degrees. Free it with
// `transform_destroy`.
globe :: proc(size: u32, camera: Camera_Options) -> Transform {
	transform_ := transform(size, size)
	transform_set_projection(&transform_, view_projection_vertical_perspective())
	set_max_pitch(&transform_, 80.0)
	jump_to(&transform_, camera)
	fmt.assertf(view_is_globe(&transform_.state.view), "the view draws no globe")
	return transform_
}

// The parameters of a cover of `transform_`'s view at the default zoom
// tolerance.
params :: proc(transform_: ^Transform) -> Tile_Cover_Parameters {
	return tile_cover_parameters_make(&transform_.state.view)
}

// The parameters of a cover of `transform_`'s view at a zoom tolerance of
// 0: each tile at the zoom its size on screen calls for.
by_size :: proc(transform_: ^Transform) -> Tile_Cover_Parameters {
	parameters := params(transform_)
	parameters.zoom_tolerance = 0.0
	return parameters
}

// A camera over `(lat, lng)` at `zoom`.
at :: proc(lat: f64, lng: f64, zoom: f64) -> Camera_Options {
	return {center = ll(lat, lng), zoom = zoom}
}

// `camera` with its bearing, pitch and focus replaced, also by nil.
turned :: proc(
	camera: Camera_Options,
	bearing: Maybe(f64) = nil,
	pitch: Maybe(f64) = nil,
	focus: Maybe(Focus) = nil,
) -> Camera_Options {
	camera := camera
	camera.bearing = bearing
	camera.pitch = pitch
	camera.focus = focus
	return camera
}

over :: proc(lat: f64, lng: f64) -> Camera_Options {
	return {center = ll(lat, lng)}
}

// The view projection that the tests' loops name. Its owner destroys it.
projection_named :: proc(projection: string) -> View_Projection {
	if projection == "vertical-perspective" {
		return view_projection_vertical_perspective()
	}
	return view_projection_mercator()
}

// The globe halfway to Mercator. Its owner destroys it.
blending_projection :: proc() -> View_Projection {
	projection, err := view_projection_between(
		mln_style.map_projection_vertical_perspective(),
		mln_style.map_projection_mercator(),
		0.5,
	)
	fmt.assertf(err == nil, "the globe doesn't blend into Mercator")
	return projection
}

// The cover of the view of `parameters`: over the terrain of `ranges`, or, for
// nil, on flat ground. In temp memory.
cover_of :: proc(
	parameters: ^Tile_Cover_Parameters,
	z: u8,
	zoom_range: mln_style.Range(u8),
	overscaled_z: Maybe(u8) = nil,
	ranges: ^Elevation_Ranges = nil,
) -> []Overscaled_Tile_ID {
	if ranges != nil {
		return terrain_tile_cover(parameters, z, zoom_range, overscaled_z, ranges, context.temp_allocator)
	}
	return tile_store_tile_cover(parameters, z, zoom_range, overscaled_z, context.temp_allocator)
}

expect_tiles :: proc(
	t: ^testing.T,
	expected: []Overscaled_Tile_ID,
	cover: []Overscaled_Tile_ID,
	what := "",
	loc := #caller_location,
) {
	testing.expectf(t, slice.equal(expected, cover), "%s: expected %v, got %v", what, expected, cover, loc = loc)
}

// The canonical zooms of `tiles`, in temp memory.
zooms_of :: proc(tiles: []Overscaled_Tile_ID) -> []u8 {
	zooms := make([]u8, len(tiles), context.temp_allocator)
	for tile, i in tiles {
		zooms[i] = tile.canonical.z
	}
	return zooms
}

// The tiles of `cover` that `without` doesn't hold, in temp memory.
tiles_added :: proc(cover: []Overscaled_Tile_ID, without: []Overscaled_Tile_ID) -> []Overscaled_Tile_ID {
	added := make([dynamic]Overscaled_Tile_ID, context.temp_allocator)
	for tile in cover {
		if !slice.contains(without, tile) {
			append(&added, tile)
		}
	}
	return added[:]
}

// Where the top edge of `tile` is in the world, from 0 at its top to 1.
top_of :: proc(tile: Overscaled_Tile_ID) -> f64 {
	return f64(tile.canonical.y) / f64(u32(1) << tile.canonical.z)
}

// Where a location is in Mercator's world.
world_of :: proc(lat: f64, lng: f64) -> [2]f64 {
	location := ll(lat, lng)
	return mln_style.world_mapping_world_from_lat_lng(&mln_style.mercator, &location)
}

@(test)
tile_store__tile_cover__tests__the_covering_zoom_floors_or_rounds_for_the_tile_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		zoom:     f64,
		round:    bool,
		size:     u16,
		covering: i32,
	}
	// (zoom, round, tile size, covering zoom)
	cases := []Case{{4.6, false, 512, 4}, {4.6, true, 512, 5}, {4.4, true, 512, 4}, {4.6, true, 256, 6}}
	for case_ in cases {
		covering := covering_zoom_level(case_.zoom, case_.round, case_.size)
		testing.expectf(
			t,
			case_.covering == covering,
			"%v %v %v: expected %v, got %v",
			case_.zoom,
			case_.round,
			case_.size,
			case_.covering,
			covering,
		)
	}
}

// Equally distant tiles keep the order they were found in.
@(test)
tile_store__tile_cover__tests__sort_by_distance_keeps_ties_in_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Found in order 0, 1, 2, …, with four exactly equal distances.
	tiles, expected: [40]u32
	for i in u32(0) ..< 40 {
		tiles[i] = i
		expected[i] = i
	}
	sort_by_distance(tiles[:], proc(i: ^u32) -> f64 {
		return f64(3 - i^ % 4)
	})
	slice.sort_by(expected[:], proc(a, b: u32) -> bool {
		distance_a, distance_b := 3 - a % 4, 3 - b % 4
		return distance_a < distance_b if distance_a != distance_b else a < b
	})
	testing.expect_value(t, tiles, expected)
}

// A Mercator view's cover, nearest the camera's center first, which the
// focus moves off the middle of the view.
@(test)
tile_store__tile_cover__tests__a_mercator_view_covers_the_tiles_it_shows :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		what:         string,
		size:         [2]u32,
		camera:       Camera_Options,
		z:            u8,
		// The zoom the tiles of a source whose finest zoom is `z` load
		// overscaled at.
		overscaled_z: Maybe(u8),
		tiles:        []Overscaled_Tile_ID,
	}
	// Centers a hair off the tiles' corners, so the order doesn't hang on
	// precision.
	cases := []Case {
		{
			what = "pitched",
			size = {512, 512},
			camera = turned(at(0.1, -0.1, 2.0), bearing = 5.0, pitch = 40.0),
			z = 2,
			overscaled_z = nil,
			tiles = ids({{2, 1, 1}, {2, 2, 1}, {2, 1, 2}, {2, 2, 2}}),
		},
		{
			what = "pitched, turned and tall",
			size = {412, 691},
			camera = turned(
				at(59.116_898_740_996_106, 91.565_660_781_803_62, 2.055_112_674_841_721_4),
				bearing = mln_style.rad2deg(0.749_639_382_565_672_6),
				pitch = mln_style.rad2deg(1.047_197_551_196_597_6),
			),
			z = 2,
			overscaled_z = nil,
			tiles = {os_(2, 3, 1), os_(2, 2, 1), os_(2, 3, 0), os_(2, 2, 0), osw(2, 1, 2, 0, 0), osw(2, 1, 2, 1, 0)},
		},
		{
			what         = "pitched with its center moved down by its focus",
			size         = {512, 512},
			// 444 pixels down.
			camera       = turned(at(0.1, -0.1, 8.0), bearing = 45.0, pitch = 60.0, focus = Focus{0.5, 0.867_187_5}),
			z            = 3,
			overscaled_z = nil,
			tiles        = ids({{3, 3, 3}, {3, 4, 3}, {3, 3, 4}, {3, 4, 4}, {3, 4, 2}, {3, 5, 3}, {3, 5, 2}}),
		},
		{
			what = "across the antimeridian",
			size = {512, 512},
			camera = at(0.1, -180.1, 1.0),
			z = 1,
			overscaled_z = nil,
			tiles = {osw(1, -1, 1, 1, 0), osw(1, 0, 1, 0, 0), osw(1, -1, 1, 1, 1), osw(1, 0, 1, 0, 1)},
		},
		{
			what = "four copies of the world east",
			size = {512, 512},
			camera = at(0.1, f64(1440.0) - f64(180.1), 1.0),
			z = 1,
			overscaled_z = nil,
			tiles = {osw(1, 3, 1, 1, 0), osw(1, 4, 1, 0, 0), osw(1, 3, 1, 1, 1), osw(1, 4, 1, 0, 1)},
		},
		{
			what = "overscaled",
			size = {512, 512},
			camera = at(0.1, -0.1, 2.0),
			z = 2,
			overscaled_z = 3,
			tiles = {osw(3, 0, 2, 1, 1), osw(3, 0, 2, 2, 1), osw(3, 0, 2, 1, 2), osw(3, 0, 2, 2, 2)},
		},
		{
			what = "overscaled and pitched",
			size = {512, 512},
			camera = turned(at(30.0, -10.0, 3.5), pitch = 61.0),
			z = 3,
			overscaled_z = 5,
			tiles = {
				osw(5, 0, 3, 3, 3),
				osw(5, 0, 3, 4, 3),
				osw(5, 0, 3, 3, 2),
				osw(5, 0, 3, 4, 2),
				osw(5, 0, 3, 3, 1),
				osw(5, 0, 3, 4, 1),
				osw(5, 0, 3, 2, 1),
			},
		},
		{
			what = "overscaled across the antimeridian",
			size = {512, 512},
			camera = at(0.1, -180.1, 1.0),
			z = 1,
			overscaled_z = 2,
			tiles = {osw(2, -1, 1, 1, 0), osw(2, 0, 1, 0, 0), osw(2, -1, 1, 1, 1), osw(2, 0, 1, 0, 1)},
		},
	}
	for case_ in cases {
		transform_ := transform(case_.size[0], case_.size[1])
		defer transform_destroy(&transform_)
		jump_to(&transform_, case_.camera)
		// An overscaled source's finest zoom is the cover's.
		range := mln_style.Range(u8){min = 0, max = case_.z} if case_.overscaled_z != nil else ZOOM_RANGE
		parameters := params(&transform_)
		cover := cover_of(&parameters, case_.z, range, case_.overscaled_z)
		expect_tiles(t, case_.tiles, cover, case_.what)
	}
}

// A view's cover holds the tiles that only touch its edges, whose content
// can reach into it, unless the content stays inside its tiles.
@(test)
tile_store__tile_cover__tests__a_cover_holds_the_tiles_that_touch_the_view_when_their_content_overflows :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// Row 1's middle at zoom 2.
	row_1 := math.to_degrees(support.atan(support.sinh(f64(math.PI) / 4.0)))
	one_tile: [9]Overscaled_Tile_ID
	for x in u32(0) ..< 3 {
		for y in u32(0) ..< 3 {
			one_tile[x * 3 + y] = os_(2, x, y)
		}
	}
	Case :: struct {
		what:     string,
		size:     u32,
		camera:   Camera_Options,
		z:        u8,
		touching: []Overscaled_Tile_ID,
	}
	cases := []Case {
		{
			"a view as wide as the world",
			514,
			at(0.0, 0.0, 0.0),
			0,
			{osw(0, -1, 0, 0, 0), osw(0, 0, 0, 0, 0), osw(0, 1, 0, 0, 0)},
		},
		{"a view on one tile", 512, at(row_1, -45.0, 2.0), 2, one_tile[:]},
	}
	for case_ in cases {
		transform_ := transform(case_.size, case_.size)
		defer transform_destroy(&transform_)
		jump_to(&transform_, case_.camera)
		parameters := params(&transform_)
		cover := cover_of(&parameters, case_.z, ZOOM_RANGE)
		slice.sort_by_cmp(cover, overscaled_tile_id_cmp)
		expect_tiles(t, case_.touching, cover, case_.what)
		parameters.content_overflows = false
		inside := cover_of(&parameters, case_.z, ZOOM_RANGE)
		expect_tiles(
			t,
			{case_.touching[len(case_.touching) / 2]},
			inside,
			fmt.tprintf("%s, content inside its tiles", case_.what),
		)
	}
}

// A wide view whose padding moves the camera's center down it lists the
// tiles nearest that center first, on both sides of it.
@(test)
tile_store__tile_cover__tests__a_wide_pitched_view_lists_the_nearest_tiles_first :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform_ := transform(1024, 768)
	defer transform_destroy(&transform_)
	padding := Edge_Insets {
		top    = 400.0,
		left   = 0.0,
		bottom = 0.0,
		right  = 0.0,
	}
	transform_set_padding(&transform_, &padding, .Center)
	jump_to(&transform_, turned(at(0.1, -0.1, 5.0), bearing = -142.263_000_000_352_92, pitch = 60.0))
	parameters := params(&transform_)
	cover := cover_of(&parameters, 5, ZOOM_RANGE)
	nearest := ids(
		{
			{5, 15, 15},
			{5, 16, 15},
			{5, 15, 16},
			{5, 16, 16},
			{5, 14, 15},
			{5, 14, 16},
			{5, 15, 17},
			{5, 16, 17},
			{5, 14, 17},
			{5, 13, 16},
			{5, 15, 18},
			{5, 16, 18},
			{5, 13, 17},
			{5, 14, 18},
			{5, 12, 16},
			{5, 13, 18},
		},
	)
	if !testing.expectf(t, len(cover) >= len(nearest), "the cover holds only %v", cover) {
		return
	}
	expect_tiles(t, nearest, cover[:len(nearest)])
}

@(test)
tile_store__tile_cover__tests__steep_pitch_keeps_the_tiles_whose_buildings_stand_in_view :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform_ := transform(512, 512)
	defer transform_destroy(&transform_)
	set_max_pitch(&transform_, 90.0)
	jump_to(&transform_, turned(at(0.0, 0.0, 14.0), pitch = 80.0))

	// The camera is over the tiles of row 8193. The bottom of the view
	// meets the ground north of them, but tall buildings on them stand
	// in it.
	parameters := params(&transform_)
	cover := cover_of(&parameters, 14, ZOOM_RANGE)
	for tile in ([]Overscaled_Tile_ID{os_(14, 8191, 8193), os_(14, 8192, 8193)}) {
		testing.expectf(t, slice.contains(cover, tile), "%v in %v", tile, cover)
	}
}

// Tiles whose ground has left the bottom of a pitched view stay while the
// source's content, as tall as the view's buildings, still stands in it:
// on a map and a globe, on flat ground, and on terrain whose height is
// known, where the content stands on the ground.
@(test)
tile_store__tile_cover__tests__a_pitched_view_keeps_the_tiles_whose_content_rises_into_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Whether the cover of `parameters` holds the tile `below`.
	covers_below :: proc(
		parameters: ^Tile_Cover_Parameters,
		ranges: ^Elevation_Ranges,
		below: mln_style.Canonical_Tile_ID,
	) -> bool {
		cover := cover_of(parameters, 18, mln_style.Range(u8){min = 0, max = 18}, nil, ranges)
		for tile in cover {
			if tile.canonical == below {
				return true
			}
		}
		return false
	}
	// The tile below the view comes into it with content about 25 m high.
	// On terrain 20 m up, 20 m of content reaches it only from the ground.
	raised := elevation_ranges_default()
	defer elevation_ranges_destroy(&raised)
	elevation_ranges_insert(&raised, cn(0, 0, 0), 20.0, 20.0)
	Ground :: struct {
		ranges:  ^Elevation_Ranges, // Nil for flat ground.
		content: f64,
	}
	for projection in ([]string{"mercator", "vertical-perspective"}) {
		for ground in ([]Ground{{nil, 40.0}, {&raised, 20.0}}) {
			transform_ := transform(1024, 768)
			defer transform_destroy(&transform_)
			transform_set_projection(&transform_, projection_named(projection))
			jump_to(&transform_, turned(at(48.8545, 2.3468, 18.8), pitch = 55.0))
			pixel := Screen_Coordinate{512.0, 768.0}
			bottom := view_tile_at_pixel(&transform_.state.view, &pixel, 18).p
			// The tile south of the one the bottom of the view meets.
			below := cn(18, support.saturating_cast(u32, bottom.x), support.saturating_cast(u32, bottom.y) + 1)

			parameters := params(&transform_)
			parameters.requested_zoom = view_zoom(&transform_.state.view)
			case_ := fmt.tprintf("%s, terrain: %v", projection, ground.ranges != nil)
			testing.expectf(t, !covers_below(&parameters, ground.ranges, below), "%s, no content", case_)
			parameters.max_content_elevation = ground.content
			testing.expectf(
				t,
				covers_below(&parameters, ground.ranges, below),
				"%s, %v m of content",
				case_,
				ground.content,
			)
		}
	}
}

// Below-ground content can enter the top of the view from beyond
// the far edge of the ground visible on screen.
@(test)
tile_store__tile_cover__tests__a_pitched_view_keeps_tiles_whose_content_dips_into_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	covers :: proc(view: ^View, above: mln_style.Canonical_Tile_ID) -> bool {
		parameters := tile_cover_parameters_make(view)
		cover := tile_store_tile_cover(
			&parameters,
			18,
			mln_style.Range(u8){min = 0, max = 18},
			nil,
			context.temp_allocator,
		)
		for tile in cover {
			if tile.canonical == above {
				return true
			}
		}
		return false
	}
	for projection in ([]string{"mercator", "vertical-perspective"}) {
		transform_ := transform(1024, 768)
		defer transform_destroy(&transform_)
		transform_set_projection(&transform_, projection_named(projection))
		jump_to(&transform_, turned(at(48.8545, 2.3468, 18.8), pitch = 45.0))
		view := &transform_.state.view
		pixel := Screen_Coordinate{512.0, 0.0}
		top := view_tile_at_pixel(view, &pixel, 18).p
		above := cn(18, support.saturating_cast(u32, top.x), support.saturating_cast(u32, top.y) - 1)
		testing.expect(t, !covers(view, above), projection)
		dipping := view_with_min_content_elevation(view, -100.0)
		defer view_destroy(&dipping)
		testing.expect(t, covers(&dipping, above), projection)
	}
}

// At the default zoom tolerance, a view pitched as far as 60 degrees, no
// wider than 16:9, shows every tile at one zoom, the nominal one: on a map
// and a globe, on flat ground and over terrain. Turning terrain or the
// globe on changes no tile's zoom.
@(test)
tile_store__tile_cover__tests__the_default_tolerance_keeps_a_view_pitched_60_degrees_at_one_zoom :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	options := Options {
		min_zoom  = 0,
		max_zoom  = 22,
		tile_size = 512,
		overscale = false,
	}
	sea_level := elevation_ranges_default()
	defer elevation_ranges_destroy(&sea_level)
	elevation_ranges_insert(&sea_level, cn(0, 0, 0), 0.0, 0.0)
	for size in ([][2]u32{{390, 844}, {1024, 768}, {2560, 1440}, {800, 2400}}) {
		for zoom in ([]f64{14.0, 14.3, 15.0, 15.9, 16.0}) {
			for projection in ([]string{"mercator", "vertical-perspective"}) {
				for ranges in ([]^Elevation_Ranges{nil, &sea_level}) {
					camera := Camera {
						size   = size,
						center = {-73.9855, 40.758},
						zoom   = zoom,
					}
					camera.pitch = 60.0
					transform_ := camera_transform(&camera)
					defer transform_destroy(&transform_)
					transform_set_projection(&transform_, projection_named(projection))
					by_size_, z, range, _ := source_cover(&transform_, options)
					held := by_size_
					held.zoom_tolerance = DEFAULT_ZOOM_TOLERANCE
					text := strings.builder_make(context.temp_allocator)
					fmt.sbprintf(&text, "%v at zoom ", size)
					support.write_rust_display_f64(&text, zoom)
					fmt.sbprintf(&text, ", %s, terrain: %v", projection, ranges != nil)
					case_ := strings.to_string(text)
					coarser := false
					for tile_zoom in zooms_of(cover_of(&by_size_, z, range, nil, ranges)) {
						coarser ||= tile_zoom < z
					}
					testing.expectf(t, coarser, "%s, by size", case_)
					held_zooms := zooms_of(cover_of(&held, z, range, nil, ranges))
					nominal := true
					for tile_zoom in held_zooms {
						nominal &&= tile_zoom == z
					}
					testing.expectf(t, nominal, "%s: %v", case_, held_zooms)
				}
			}
		}
	}
}

// Past the pitch that the tolerance keeps at one zoom, the tiles far from
// the camera load coarser than the nominal zoom. The more tolerance, the
// more of the view keeps the nominal zoom and the finer its coarsest tile;
// with no limit on it, every tile loads at the nominal zoom.
@(test)
tile_store__tile_cover__tests__a_zoom_tolerance_keeps_more_of_a_steep_view_at_the_nominal_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	Source :: struct {
		by_size: Tile_Cover_Parameters,
		z:       u8,
		range:   mln_style.Range(u8),
	}
	zooms :: proc(source: ^Source, tolerance: f64) -> []u8 {
		parameters := source.by_size
		parameters.zoom_tolerance = tolerance
		return zooms_of(cover_of(&parameters, source.z, source.range))
	}
	// -1 without a tile, which is below every zoom.
	coarsest :: proc(source: ^Source, tolerance: f64) -> i32 {
		lowest, ok := slice.min(zooms(source, tolerance))
		return i32(lowest) if ok else -1
	}
	nominal :: proc(source: ^Source, tolerance: f64) -> int {
		return slice.count(zooms(source, tolerance), source.z)
	}
	options := Options {
		min_zoom  = 0,
		max_zoom  = 22,
		tile_size = 512,
		overscale = false,
	}
	camera := Camera {
		size   = {1024, 768},
		center = {-73.9855, 40.758},
		zoom   = 15.5,
	}
	camera.pitch = 75.0
	transform_ := camera_transform(&camera)
	defer transform_destroy(&transform_)
	source: Source
	source.by_size, source.z, source.range, _ = source_cover(&transform_, options)

	testing.expect_value(t, source.z, 15)
	coarsest_by := [3]i32{coarsest(&source, 0.0), coarsest(&source, 1.0), coarsest(&source, 3.0)}
	testing.expectf(t, coarsest_by[0] <= i32(source.z) - 3, "%v", coarsest_by[0])
	testing.expectf(t, coarsest_by[0] < coarsest_by[1] && coarsest_by[1] <= coarsest_by[2], "%v", coarsest_by)
	nominal_by := [3]int{nominal(&source, 0.0), nominal(&source, 1.0), nominal(&source, 3.0)}
	testing.expectf(t, nominal_by[0] < nominal_by[1] && nominal_by[1] < nominal_by[2], "%v", nominal_by)
	for zoom in zooms(&source, math.INF_F64) {
		testing.expect_value(t, zoom, source.z)
	}
}

// A tile that the camera magnifies loads finer than the nominal zoom, up
// to the source's finest, once its size on screen calls for a zoom more
// than the tolerance above it.
@(test)
tile_store__tile_cover__tests__tiles_near_a_low_camera_load_finer_than_the_nominal_zoom_past_the_tolerance :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// -1 without a tile, which is below every zoom.
	finest :: proc(by_size_: Tile_Cover_Parameters, z: u8, range: mln_style.Range(u8), tolerance: f64) -> i32 {
		parameters := by_size_
		parameters.zoom_tolerance = tolerance
		highest, ok := slice.max(zooms_of(cover_of(&parameters, z, range)))
		return i32(highest) if ok else -1
	}
	options := Options {
		min_zoom  = 0,
		max_zoom  = 22,
		tile_size = 512,
		overscale = false,
	}
	camera := Camera {
		size   = {1024, 768},
		center = {-73.9855, 40.758},
		zoom   = 15.9,
	}
	camera.pitch = 80.0
	transform_ := camera_transform(&camera)
	defer transform_destroy(&transform_)
	by_size_, z, range, _ := source_cover(&transform_, options)
	by_size_finest := finest(by_size_, z, range, 0.0)
	testing.expectf(t, by_size_finest > i32(z) + 1, "%v", by_size_finest)
	testing.expect_value(t, finest(by_size_, z, range, 1.0), by_size_finest - 1)
	testing.expect_value(t, finest(by_size_, z, range, math.INF_F64), i32(z))
	// The source has nothing finer than its finest zoom.
	testing.expect_value(t, finest(by_size_, z, mln_style.Range(u8){min = 0, max = z}, 0.0), i32(z))
}

// The globe's cover, nearest the center first: its level of detail falls
// off with the distance from the camera, and the far side of the planet
// isn't covered.
@(test)
tile_store__tile_cover__tests__a_globe_view_covers_the_tiles_it_shows :: proc(t: ^testing.T) {
	testkit.begin(t)
	pitched :: proc(bearing: f64) -> Camera_Options {
		return turned(at(0.001, -0.002, 8.0), pitch = 80.0, bearing = bearing)
	}
	Case :: struct {
		what:       string,
		size:       u32,
		camera:     Camera_Options,
		z:          u8,
		zoom_range: mln_style.Range(u8),
		tiles:      []Overscaled_Tile_ID,
	}
	// (what, size, camera, cover's zoom, zoom range, tiles)
	cases := []Case {
		{"zoomed out", 128, at(0.0, 0.0, -1.0), 0, ZOOM_RANGE, ids({{0, 0, 0}})},
		{"below zoom 0", 128, at(80.0, 0.0, -0.5), 0, {0, 0}, ids({{0, 0, 0}})},
		{"at zoom 0", 512, at(40.0, 10.0, 0.0), 0, ZOOM_RANGE, ids({{0, 0, 0}})},
		{"zoomed in", 128, at(0.01, -0.02, 3.0), 3, ZOOM_RANGE, ids({{3, 3, 3}, {3, 3, 4}, {3, 4, 3}, {3, 4, 4}})},
		{
			"zoomed in, larger",
			512,
			at(0.01, -0.02, 3.0),
			3,
			ZOOM_RANGE,
			ids({{3, 3, 3}, {3, 3, 4}, {3, 4, 3}, {3, 4, 4}, {3, 2, 3}, {3, 2, 4}, {3, 5, 3}, {3, 5, 4}}),
		},
		{
			"pitched",
			128,
			pitched(0.0),
			8,
			ZOOM_RANGE,
			ids({{10, 511, 512}, {10, 512, 512}, {10, 511, 513}, {10, 512, 513}, {6, 31, 31}, {6, 32, 31}}),
		},
		{
			"pitched and turned",
			128,
			pitched(45.0),
			8,
			ZOOM_RANGE,
			ids({{10, 511, 512}, {7, 63, 63}, {7, 64, 64}, {6, 32, 31}}),
		},
		{
			"east of the antimeridian",
			128,
			at(-0.001, 179.99, 5.0),
			5,
			ZOOM_RANGE,
			{os_(5, 31, 16), os_(5, 31, 15), os_(5, 0, 16), os_(5, 0, 15)},
		},
		{
			"west of the antimeridian",
			128,
			at(0.001, -179.99, 5.0),
			5,
			ZOOM_RANGE,
			{os_(5, 0, 15), os_(5, 0, 16), os_(5, 31, 15), os_(5, 31, 16)},
		},
		{"at the zoom it hands off to Mercator", 128, at(-0.087, -179.73, 11.0), 11, {0, 15}, {os_(11, 1, 1024)}},
	}
	for case_ in cases {
		transform_ := globe(case_.size, case_.camera)
		defer transform_destroy(&transform_)
		parameters := by_size(&transform_)
		expect_tiles(t, case_.tiles, cover_of(&parameters, case_.z, case_.zoom_range), case_.what)
	}

	// Over the south pole, the polar ring stays at the nominal zoom and
	// tiles closer to the equator (wider on the sphere) load finer.
	south_pole := globe(512, at(-90.0, 0.0, 1.6))
	defer transform_destroy(&south_pole)
	parameters := by_size(&south_pole)
	cover := cover_of(&parameters, 5, ZOOM_RANGE)
	polar_ring := 0
	finer := false
	for tile in cover {
		if tile.canonical.z == 5 && tile.canonical.y == 31 {
			polar_ring += 1
		}
		finer ||= tile.canonical.z == 6
	}
	testing.expectf(t, polar_ring == 32, "all 32 tiles of the south polar ring, not %v", polar_ring)
	testing.expectf(t, finer, "wider lower-latitude tiles load finer: %v", cover)
}

// Moving the camera across the latitude of a tile can put the tile under
// the camera or well off center without changing the size of the globe.
@(test)
tile_store__tile_cover__tests__panning_across_florida_keeps_its_detail_at_a_fixed_globe_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		apparent:   f64,
		round_zoom: bool,
	}
	projection := view_projection_vertical_perspective()
	defer view_projection_destroy(&projection)
	for case_ in ([]Case{{4.0, false}, {4.1, false}, {3.5, true}, {3.6, true}}) {
		for lat in ([]f64{10.0, 25.0, 33.0, 45.0, 47.7, 50.0}) {
			zoom := case_.apparent + view_projection_zoom_delta_for_latitudes(&projection, 0.0, lat)
			transform_ := globe(1024, at(lat, -80.0, zoom))
			defer transform_destroy(&transform_)
			parameters := params(&transform_)
			parameters.requested_zoom = view_zoom(&transform_.state.view)
			parameters.round_zoom = case_.round_zoom
			z := u8(covering_zoom_level(zoom, case_.round_zoom, 512))
			cover := cover_of(&parameters, z, ZOOM_RANGE)
			testing.expectf(
				t,
				slice.contains(cover, os_(4, 4, 6)),
				"apparent zoom %v, center %v°: %v",
				case_.apparent,
				lat,
				cover,
			)
		}
	}
}

@(test)
tile_store__tile_cover__tests__local_globe_views_keep_one_level_at_vector_and_raster_zoom_boundaries :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	Case :: struct {
		zoom:       f64,
		round_zoom: bool,
	}
	for case_ in ([]Case{{10.0, false}, {9.5, true}}) {
		transform_ := globe(1024, at(51.5074, -0.1278, case_.zoom))
		defer transform_destroy(&transform_)
		parameters := params(&transform_)
		parameters.requested_zoom = case_.zoom
		parameters.round_zoom = case_.round_zoom
		cover := cover_of(&parameters, 10, ZOOM_RANGE)
		testing.expectf(t, slice.contains(cover, os_(10, 511, 340)), "%v: %v", case_.zoom, cover)
		one_level := true
		for tile in cover {
			one_level &&= tile.canonical.z == 10
		}
		testing.expectf(t, one_level, "%v: %v", case_.zoom, cover)
	}
}

// Panning north/south on the globe at a constant apparent planet size keeps
// consistent tile detail across latitudes instead of collapsing the whole
// visible hemisphere to zoom 0 near the poles, while keeping the polar ring
// bounded at higher zooms.
@(test)
tile_store__tile_cover__tests__the_globe_cover_keeps_consistent_detail_across_latitudes :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A globe at equatorial zoom 3.0 (radius ~652 px), panned from the
	// equator to the north pole at constant apparent size.
	cover_at :: proc(projection: ^View_Projection, lat: f64, tolerance: f64) -> []Overscaled_Tile_ID {
		z_eq := f64(3.0)
		zoom := z_eq + view_projection_zoom_delta_for_latitudes(projection, 0.0, lat)
		transform_ := globe(1024, at(lat, 0.0, zoom))
		defer transform_destroy(&transform_)
		parameters := params(&transform_)
		parameters.zoom_tolerance = tolerance
		parameters.requested_zoom = zoom
		nominal := u8(max(covering_zoom_level(zoom, false, 512), 0))
		return cover_of(&parameters, nominal, ZOOM_RANGE)
	}
	Latitude_Cover :: struct {
		lat:   f64,
		cover: []Overscaled_Tile_ID,
	}
	projection := view_projection_vertical_perspective()
	defer view_projection_destroy(&projection)

	for tolerance in ([]f64{DEFAULT_ZOOM_TOLERANCE, 0.0}) {
		// Mid-latitude tile covering Europe/North Atlantic (40.98°–66.51° N, 0°–45° E).
		europe := mln_style.canonical_tile_id_make(3, 4, 2)
		at_equator := cover_at(&projection, 0.0, tolerance)
		at_60 := cover_at(&projection, 60.0, tolerance)
		at_75 := cover_at(&projection, 75.0, tolerance)
		at_pole := cover_at(&projection, 85.0, tolerance)

		// Even centered at 85° N (where view_zoom is -0.53), the northern
		// hemisphere does not collapse to zoom 0.
		none_collapsed, some_finer := true, false
		for tile in at_pole {
			none_collapsed &&= tile.canonical.z >= 1
			some_finer ||= tile.canonical.z >= 2
		}
		testing.expectf(t, none_collapsed, "tol %v: %v", tolerance, at_pole)
		testing.expectf(t, some_finer, "tol %v: %v", tolerance, at_pole)

		if tolerance == DEFAULT_ZOOM_TOLERANCE {
			// At the default tolerance, Europe stays at zoom 3 whether the
			// camera is centered at 0°, 60° N, 75° N, or 85° N.
			for at_lat in ([]Latitude_Cover{{0.0, at_equator}, {60.0, at_60}, {75.0, at_75}, {85.0, at_pole}}) {
				covered := false
				for tile in at_lat.cover {
					covered ||= tile.canonical == europe
				}
				testing.expectf(t, covered, "expected %v at lat %v°, got %v", europe, at_lat.lat, at_lat.cover)
			}
			// The polar row above 66.5° N stays at zoom 2 rather than
			// crowding at zoom 3.
			polar_row := false
			for tile in at_pole {
				polar_row ||= tile.canonical.z == 2 && tile.canonical.y == 0
			}
			testing.expectf(t, polar_row, "%v", at_pole)
		}
	}

	// At higher equatorial zoom (z_eq = 8.0) over the north pole, the polar
	// tiles stay coarse to match their physical size instead of exploding
	// into 256 zoom-8 slivers.
	high_zoom := 8.0 + view_projection_zoom_delta_for_latitudes(&projection, 0.0, 85.0)
	pole_high := globe(1024, at(85.0, 0.0, high_zoom))
	defer transform_destroy(&pole_high)
	pole_params := params(&pole_high)
	pole_params.requested_zoom = high_zoom
	pole_cover := cover_of(&pole_params, u8(max(covering_zoom_level(high_zoom, false, 512), 0)), ZOOM_RANGE)
	testing.expectf(t, len(pole_cover) < 80, "polar tile count should stay bounded, got %v", len(pole_cover))
	coarse := true
	for tile in pole_cover {
		coarse &&= tile.canonical.z <= 6
	}
	testing.expectf(t, coarse, "%v", pole_cover)
}

@(test)
tile_store__tile_cover__tests__the_globe_hides_its_far_side :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform_ := globe(512, at(0.0, 0.0, 3.0))
	defer transform_destroy(&transform_)
	parameters := by_size(&transform_)
	cover := cover_of(&parameters, 3, ZOOM_RANGE)
	for tile in ([]Overscaled_Tile_ID{os_(3, 3, 3), os_(3, 4, 4)}) {
		testing.expectf(t, slice.contains(cover, tile), "%v", tile)
	}
	// Longitudes 135 to 180 at the equator.
	for tile in ([]Overscaled_Tile_ID{os_(3, 7, 3), os_(3, 0, 4)}) {
		testing.expectf(t, !slice.contains(cover, tile), "%v", tile)
	}
	testing.expect(t, len(cover) < 64)
}

// A center that crosses the antimeridian keeps covering the same tiles.
@(test)
tile_store__tile_cover__tests__the_globe_cover_survives_crossing_the_antimeridian :: proc(t: ^testing.T) {
	testkit.begin(t)
	sorted_cover :: proc(transform_: ^Transform) -> []Overscaled_Tile_ID {
		parameters := params(transform_)
		tiles := cover_of(&parameters, 1, ZOOM_RANGE)
		slice.sort_by_cmp(tiles, overscaled_tile_id_cmp)
		return tiles
	}
	transform_ := globe(512, at(0.0, 179.0, 1.0))
	defer transform_destroy(&transform_)
	east := sorted_cover(&transform_)
	testing.expect_value(t, len(east), 4)
	jump_to(&transform_, at(0.0, -179.0, 1.0))
	expect_tiles(t, east, sorted_cover(&transform_))
}

// A center spun into another world copy stays at wrap 0 on the full globe,
// and moves into that copy while blending into Mercator.
@(test)
tile_store__tile_cover__tests__the_globe_cover_follows_the_center_into_other_world_copies :: proc(t: ^testing.T) {
	testkit.begin(t)
	cover :: proc(transform_: ^Transform, z: u8) -> []Overscaled_Tile_ID {
		parameters := by_size(transform_)
		return cover_of(&parameters, z, ZOOM_RANGE)
	}
	center_longitude :: proc(transform_: ^Transform) -> f64 {
		return view_center(&transform_.state.view, .Unwrapped).lon
	}

	full := globe(512, turned(at(10.0, 20.0, 6.0), pitch = 50.0))
	defer transform_destroy(&full)
	full_home := cover(&full, 6)
	for tile in full_home {
		testing.expect_value(t, tile.wrap, 0)
	}
	for step in 1 ..= 6 {
		jump_to(&full, over(10.0, 20.0 + 120.0 * f64(step)))
	}
	testkit.expect_abs_diff_eq(t, 740.0, center_longitude(&full), epsilon = 1e-9)
	expect_tiles(t, full_home, cover(&full, 6))

	blending := globe(512, turned(at(10.0, 20.0, 6.0), pitch = 50.0))
	defer transform_destroy(&blending)
	transform_set_projection(&blending, blending_projection())
	home := cover(&blending, 6)
	for step in 1 ..= 6 {
		jump_to(&blending, over(10.0, 20.0 + 120.0 * f64(step)))
	}
	testkit.expect_abs_diff_eq(t, 740.0, center_longitude(&blending), epsilon = 1e-9)
	spun := cover(&blending, 6)
	moved := slice.clone(home, context.temp_allocator)
	for &tile in moved {
		tile.wrap += 2
	}
	expect_tiles(t, moved, spun)

	// While blending into Mercator, tiles past the antimeridian wrap into the
	// neighboring world copy so their flat half stays beside the camera.
	antimeridian := globe(128, at(-0.001, 179.99, 5.0))
	defer transform_destroy(&antimeridian)
	transform_set_projection(&antimeridian, blending_projection())
	expect_tiles(
		t,
		{os_(5, 31, 16), os_(5, 31, 15), osw(5, 1, 5, 0, 16), osw(5, 1, 5, 0, 15)},
		cover(&antimeridian, 5),
	)
}

// On the globe, the level of detail falls off from the map's zoom and only
// then meets the source's maximum, and raster sources round their zoom.
@(test)
tile_store__tile_cover__tests__the_globe_cover_of_a_source_falls_off_from_the_maps_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		what:      string,
		zoom:      f64,
		pitch:     f64,
		tile_size: u16,
		max_zoom:  u8,
		raster:    bool,
		expected:  []mln_style.Canonical_Tile_ID,
	}
	cases := []Case {
		{
			what = "overzoomed",
			zoom = 10.5,
			pitch = 60.0,
			tile_size = 512,
			max_zoom = 8,
			raster = false,
			expected = {cn(8, 135, 113), cn(8, 134, 113)},
		},
		{
			what = "overzoomed to the horizon",
			zoom = 10.5,
			pitch = 75.0,
			tile_size = 512,
			max_zoom = 8,
			raster = false,
			expected = {cn(8, 135, 113), cn(8, 134, 113), cn(8, 135, 112), cn(8, 134, 112), cn(5, 16, 13)},
		},
		{
			what = "raster rounding up",
			zoom = 5.6,
			pitch = 60.0,
			tile_size = 256,
			max_zoom = 22,
			raster = true,
			expected = {
				cn(7, 67, 56),
				cn(7, 67, 57),
				cn(7, 68, 56),
				cn(7, 66, 56),
				cn(7, 68, 57),
				cn(7, 66, 57),
				cn(7, 67, 58),
				cn(6, 33, 27),
				cn(7, 69, 56),
				cn(7, 68, 58),
				cn(7, 65, 56),
				cn(7, 66, 58),
				cn(6, 34, 27),
				cn(6, 32, 27),
				cn(6, 33, 26),
				cn(6, 34, 26),
				cn(6, 32, 26),
				cn(6, 35, 26),
				cn(5, 16, 12),
				cn(5, 17, 12),
				cn(5, 15, 12),
			},
		},
		{
			what = "raster rounding down",
			zoom = 5.3,
			pitch = 60.0,
			tile_size = 256,
			max_zoom = 22,
			raster = true,
			expected = {
				cn(6, 33, 28),
				cn(6, 34, 28),
				cn(7, 67, 58),
				cn(6, 33, 27),
				cn(7, 68, 58),
				cn(7, 66, 58),
				cn(6, 34, 27),
				cn(6, 32, 28),
				cn(6, 32, 27),
				cn(6, 33, 26),
				cn(6, 35, 27),
				cn(6, 34, 26),
				cn(6, 32, 26),
				cn(6, 35, 26),
				cn(5, 16, 12),
				cn(5, 17, 12),
				cn(5, 15, 12),
			},
		},
	}
	for case_ in cases {
		transform_ := globe(512, turned(at(20.0, 10.0, case_.zoom), pitch = case_.pitch))
		defer transform_destroy(&transform_)
		// As a source's tiles ask for them.
		covering_zoom := covering_zoom_level(case_.zoom, case_.raster, case_.tile_size)
		ideal_zoom := u8(min(i32(case_.max_zoom), covering_zoom))
		parameters := by_size(&transform_)
		parameters.requested_zoom = case_.zoom + support.log2(512.0 / f64(case_.tile_size))
		parameters.round_zoom = case_.raster
		tiles := cover_of(
			&parameters,
			ideal_zoom,
			mln_style.Range(u8){min = 0, max = case_.max_zoom},
			ideal_zoom if case_.raster else u8(covering_zoom),
		)
		canonical := make([]mln_style.Canonical_Tile_ID, len(tiles), context.temp_allocator)
		unwrapped := true
		for tile, i in tiles {
			unwrapped &&= tile.wrap == 0
			canonical[i] = tile.canonical
		}
		testing.expectf(t, unwrapped, "%s: %v", case_.what, tiles)
		testing.expectf(
			t,
			slice.equal(case_.expected, canonical),
			"%s: expected %v, got %v",
			case_.what,
			case_.expected,
			canonical,
		)
	}
}

// The zoom range and tile size of a source.
Options :: struct {
	min_zoom:  u8,
	max_zoom:  u8,
	tile_size: u16,
	// Whether the source cuts overscaled tiles.
	overscale: bool,
}

DEFAULT_OPTIONS :: Options {
	min_zoom  = 1,
	max_zoom  = 10,
	tile_size = 512,
	overscale = false,
}

// A Mercator camera that pitches up to 85 degrees.
Camera :: struct {
	size:        [2]u32,
	// Longitude, then latitude.
	center:      [2]f64,
	zoom:        f64,
	pitch:       f64,
	bearing:     f64,
	padding_top: f64,
	elevation:   f64,
	fov:         Maybe(f64),
}

// Free the result with `transform_destroy`.
camera_transform :: proc(self: ^Camera) -> Transform {
	transform_ := transform(self.size[0], self.size[1])
	set_max_pitch(&transform_, 85.0)
	padding := Edge_Insets {
		top    = self.padding_top,
		left   = 0.0,
		bottom = 0.0,
		right  = 0.0,
	}
	transform_set_padding(&transform_, &padding, .Center)
	jump_to(
		&transform_,
		Camera_Options {
			center = ll(self.center[1], self.center[0]),
			center_altitude = self.elevation,
			zoom = self.zoom,
			pitch = self.pitch,
			bearing = self.bearing,
			fov = self.fov,
		},
	)
	return transform_
}

// The parameters, the nominal zoom, the zoom range and the overscaled zoom
// of the cover of the view of `transform_` for a source with `options`, as
// a source's tiles ask for it, at a zoom tolerance of 0: each tile at the
// zoom its size on screen calls for.
source_cover :: proc(
	transform_: ^Transform,
	options: Options,
) -> (
	parameters: Tile_Cover_Parameters,
	z: u8,
	range: mln_style.Range(u8),
	overscaled_z: Maybe(u8),
) {
	zoom := view_zoom(&transform_.state.view)
	desired := u8(max(covering_zoom_level(zoom, false, options.tile_size), 0))
	parameters = by_size(transform_)
	parameters.requested_zoom = zoom + support.log2(512.0 / f64(options.tile_size))
	range = mln_style.Range(u8) {
		min = options.min_zoom,
		max = options.max_zoom,
	}
	if options.overscale {
		overscaled_z = desired
	}
	return parameters, min(desired, options.max_zoom), range, overscaled_z
}

// The cover over terrain of the view of `transform_` for a source with
// `options`, culled by `ranges`. In temp memory.
terrain_cover_of :: proc(transform_: ^Transform, options: Options, ranges: ^Elevation_Ranges) -> []Overscaled_Tile_ID {
	parameters, z, range, overscaled_z := source_cover(transform_, options)
	return terrain_tile_cover(&parameters, z, range, overscaled_z, ranges, context.temp_allocator)
}

// In temp memory.
terrain_cover :: proc(camera: Camera, options: Options, ranges: ^Elevation_Ranges) -> []Overscaled_Tile_ID {
	camera := camera
	transform_ := camera_transform(&camera)
	defer transform_destroy(&transform_)
	return terrain_cover_of(&transform_, options, ranges)
}

// Over flat terrain, each tile's zoom falls off with its distance from the
// camera at any pitch, the tiles culled by the view, padded or over a
// raised center, and listed nearest the center first.
@(test)
tile_store__tile_cover__tests__a_mercator_cover_holds_the_tiles_a_source_shows :: proc(t: ^testing.T) {
	testkit.begin(t)
	flat := elevation_ranges_default()
	defer elevation_ranges_destroy(&flat)
	// Centers a hair off the tiles' corners, so the order doesn't hang on
	// precision.
	camera := Camera {
		size   = {200, 200},
		center = {-0.01, 0.01},
		zoom   = 0.0,
	}
	between_zooms := camera
	between_zooms.zoom = 2.4
	past_maximum := camera
	past_maximum.zoom = 11.0
	// The view's top edge a little south of the equator, which padding at
	// the top brings into view, and the bottom edge a little south of the
	// next row of tiles, which it takes out.
	south := Camera {
		size   = {512, 512},
		center = {0.01, -22.75},
		zoom   = 3.0,
	}
	padded_south := south
	padded_south.padding_top = 40.0
	pitched := Camera {
		size   = {1024, 768},
		center = {56.90, 48.20},
		zoom   = 5.1,
	}
	pitched.pitch = 60.0
	pitched.bearing = 32.0
	tall := Camera {
		size   = {50, 1000},
		center = {20.918, 39.232},
		zoom   = 8.0,
	}
	tall.pitch = 85.0
	short := Camera {
		size   = {300, 50},
		center = {25.02, 60.15},
		zoom   = 8.0,
	}
	short.pitch = 60.0
	short.bearing = 45.0
	raised := Camera {
		size   = {128, 128},
		center = {0.03, 0.0915},
		zoom   = 11.0,
	}
	raised.elevation = 20000.0
	overscaled := Options {
		min_zoom  = 1,
		max_zoom  = 15,
		tile_size = 512,
		overscale = true,
	}
	Case :: struct {
		what:    string,
		camera:  Camera,
		options: Options,
		tiles:   []Overscaled_Tile_ID,
	}
	// (what, camera, options, tiles)
	cases := []Case {
		{"below the zoom range", camera, DEFAULT_OPTIONS, {}},
		{"between zooms", between_zooms, DEFAULT_OPTIONS, ids({{2, 1, 1}, {2, 2, 1}, {2, 1, 2}, {2, 2, 2}})},
		{
			"past the maximum zoom",
			past_maximum,
			DEFAULT_OPTIONS,
			ids({{10, 511, 511}, {10, 512, 511}, {10, 511, 512}, {10, 512, 512}}),
		},
		{"unpadded", south, DEFAULT_OPTIONS, ids({{3, 4, 4}, {3, 3, 4}, {3, 4, 5}, {3, 3, 5}})},
		{"padded at the top", padded_south, DEFAULT_OPTIONS, ids({{3, 4, 4}, {3, 3, 4}, {2, 2, 1}, {2, 1, 1}})},
		{
			"pitched and turned",
			pitched,
			DEFAULT_OPTIONS,
			ids(
				{
					{5, 21, 11},
					{5, 20, 11},
					{5, 21, 10},
					{5, 20, 10},
					{5, 21, 12},
					{4, 11, 5},
					{4, 11, 4},
					{4, 10, 4},
					{3, 6, 2},
					{2, 2, 0},
					{6, 41, 24},
				},
			),
		},
		{
			"tall and pitched to the horizon",
			tall,
			DEFAULT_OPTIONS,
			ids({{8, 142, 98}, {7, 71, 48}, {5, 17, 11}, {5, 17, 10}, {9, 285, 198}, {9, 285, 199}}),
		},
		{"short and turned", short, DEFAULT_OPTIONS, ids({{7, 73, 37}, {7, 72, 36}, {9, 291, 148}})},
		{
			"of a source of zoom 0 alone",
			Camera{size = {200, 200}, center = {0.01, 0.01}, zoom = 8.0},
			Options{min_zoom = 0, max_zoom = 0, tile_size = 512, overscale = false},
			ids({{0, 0, 0}}),
		},
		{
			"over sea level",
			Camera{size = {128, 128}, center = {0.03, 0.0915}, zoom = 11.0},
			overscaled,
			ids({{11, 1024, 1023}}),
		},
		{
			"over a raised center, which sees more of the sea-level ground",
			raised,
			overscaled,
			ids({{11, 1024, 1023}, {10, 511, 511}}),
		},
		{
			"at the antimeridian",
			Camera{size = {128, 128}, center = {-179.73, -0.087}, zoom = 11.0},
			overscaled,
			ids({{11, 1, 1024}}),
		},
		{
			"near the pole",
			Camera{size = {128, 128}, center = {-179.73, 85.028}, zoom = 11.0},
			overscaled,
			ids({{11, 1, 1}}),
		},
	}
	for case_ in cases {
		expect_tiles(t, case_.tiles, terrain_cover(case_.camera, case_.options, &flat), case_.what)
	}
}

// A source that cuts overscaled tiles loads the tiles at its maximum zoom
// overscaled.
@(test)
tile_store__tile_cover__tests__a_cover_over_terrain_overscales_the_tiles_at_the_maximum_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := Options {
		min_zoom  = 1,
		max_zoom  = 10,
		tile_size = 256,
		overscale = true,
	}
	camera := Camera {
		size   = {10, 400},
		center = {-0.01, 0.01},
		zoom   = 10.0,
	}
	camera.pitch = 85.0
	camera.fov = 10.0
	flat := elevation_ranges_default()
	defer elevation_ranges_destroy(&flat)
	tiles := terrain_cover(camera, options, &flat)
	testing.expect(t, len(tiles) != 0)
	for tile in tiles {
		testing.expectf(t, tile.overscaled_z >= tile.canonical.z, "%v", tile)
	}
}

@(test)
tile_store__tile_cover__tests__a_coarse_source_tile_covers_visible_ground_in_a_finer_dem :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := Options {
		min_zoom  = 0,
		max_zoom  = 8,
		tile_size = 512,
		overscale = false,
	}
	camera := Camera {
		size   = {512, 512},
		center = {10.0, 45.0},
		zoom   = 14.0,
	}
	camera.pitch = 60.0
	center := world_of(45.0, 10.0)
	fine := cn(13, support.saturating_cast(u32, center.x * 8192.0), support.saturating_cast(u32, center.y * 8192.0))
	ground := elevation_ranges_default()
	defer elevation_ranges_destroy(&ground)
	elevation_ranges_insert(&ground, mln_style.canonical_tile_id_scaled_to(fine, 5), 3000.0, 3000.0)
	elevation_ranges_insert(&ground, fine, 0.0, 0.0)
	covered := false
	for id in terrain_cover(camera, options, &ground) {
		covered ||= id.canonical == mln_style.canonical_tile_id_scaled_to(fine, 8)
	}
	testing.expect(t, covered)
}

@(test)
tile_store__tile_cover__tests__raised_tiles_stay_where_flat_ones_are_culled :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := Options {
		min_zoom  = 0,
		max_zoom  = 22,
		tile_size = 512,
		overscale = false,
	}
	camera := Camera {
		size   = {512, 512},
		center = {10.0, 45.0},
		zoom   = 14.0,
	}
	camera.pitch = 60.0
	unknown := elevation_ranges_default()
	defer elevation_ranges_destroy(&unknown)
	flat := terrain_cover(camera, options, &unknown)

	// Mountains 900 m high everywhere, as far as the DEM's root tile
	// says: 260 px at this zoom, below the camera's 380.
	mountains := elevation_ranges_default()
	defer elevation_ranges_destroy(&mountains)
	elevation_ranges_insert(&mountains, cn(0, 0, 0), 0.0, 900.0)
	raised := terrain_cover(camera, options, &mountains)

	// Raised ground in front of the camera, below the bottom edge of the
	// view, rises into it; the zoom of a tile doesn't hang on its range.
	for tile in flat {
		testing.expectf(t, slice.contains(raised, tile), "%v", tile)
	}
	center_y := world_of(45.0, 10.0).y
	added := tiles_added(raised, flat)
	testing.expect(t, len(added) != 0)
	for tile in added {
		testing.expectf(t, top_of(tile) > center_y, "%v is south of the center", tile)
	}

	// Ground known to be lower than the camera allows near the horizon
	// culls tiles that the flat allowance keeps.
	sea := elevation_ranges_default()
	defer elevation_ranges_destroy(&sea)
	elevation_ranges_insert(&sea, cn(0, 0, 0), 0.0, 0.0)
	horizon := camera
	horizon.pitch = 80.0
	sea_level := terrain_cover(horizon, options, &sea)
	allowance := terrain_cover(horizon, options, &unknown)
	for tile in sea_level {
		testing.expectf(t, slice.contains(allowance, tile), "%v", tile)
	}
}

// A globe view of `camera`. Free it with `transform_destroy`.
globe_of :: proc(camera: Camera) -> Transform {
	camera := camera
	transform_ := camera_transform(&camera)
	transform_set_projection(&transform_, view_projection_vertical_perspective())
	fmt.assertf(view_is_globe(&transform_.state.view), "the view draws no globe")
	return transform_
}

// On the globe, ground 3,000 m up under the bottom edge of a pitched
// view rises into it: the cover keeps the tiles there, which a volume at
// sea level culls.
@(test)
tile_store__tile_cover__tests__the_globe_cover_keeps_tiles_its_ranges_raise :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := Options {
		min_zoom  = 0,
		max_zoom  = 22,
		tile_size = 512,
		overscale = false,
	}
	// The bottom edge of the view sees a row of tiles' north edge,
	// which the ground there raised by 3,000 m brings into view.
	camera := Camera {
		size   = {512, 512},
		center = {10.0, 45.16},
		zoom   = 9.0,
	}
	camera.pitch = 60.0
	transform_ := globe_of(camera)
	defer transform_destroy(&transform_)
	sea := elevation_ranges_default()
	defer elevation_ranges_destroy(&sea)
	elevation_ranges_insert(&sea, cn(0, 0, 0), 0.0, 0.0)
	mountains := elevation_ranges_default()
	defer elevation_ranges_destroy(&mountains)
	elevation_ranges_insert(&mountains, cn(0, 0, 0), 0.0, 3000.0)
	sea_level := terrain_cover_of(&transform_, options, &sea)
	raised := terrain_cover_of(&transform_, options, &mountains)
	testing.expect(t, len(sea_level) != 0)

	for tile in sea_level {
		testing.expectf(t, slice.contains(raised, tile), "%v", tile)
	}
	center_y := world_of(45.16, 10.0).y
	added := tiles_added(raised, sea_level)
	testing.expect(t, len(added) != 0)
	for tile in added {
		testing.expectf(t, top_of(tile) > center_y, "%v is south of the center", tile)
	}
	// Without terrain, the globe's flat allowance culls as before.
	zoom := view_zoom(&transform_.state.view)
	parameters := by_size(&transform_)
	parameters.requested_zoom = zoom
	z := u8(covering_zoom_level(zoom, false, options.tile_size))
	range := mln_style.Range(u8) {
		min = options.min_zoom,
		max = options.max_zoom,
	}
	unknown := elevation_ranges_default()
	defer elevation_ranges_destroy(&unknown)
	expect_tiles(t, cover_of(&parameters, z, range), cover_of(&parameters, z, range, nil, &unknown))
}

// On the globe, mountains past the sea-level horizon rise into a view
// low over the ground, and the terrain draws them: the cover keeps the
// tiles under them.
@(test)
tile_store__tile_cover__tests__the_globe_cover_keeps_mountains_past_the_horizon :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := Options {
		min_zoom  = 0,
		max_zoom  = 22,
		tile_size = 512,
		overscale = false,
	}
	pitched := Camera {
		size   = {512, 512},
		center = {10.0, 45.0},
		zoom   = 10.0,
	}
	pitched.pitch = 80.0
	transform_ := globe_of(pitched)
	defer transform_destroy(&transform_)
	view := &transform_.state.view
	height := f64(3000.0)
	mountains := elevation_ranges_default()
	defer elevation_ranges_destroy(&mountains)
	elevation_ranges_insert(&mountains, cn(0, 0, 0), 0.0, f32(height))
	cover := terrain_cover_of(&transform_, options, &mountains)

	// Peaks north of the center, behind the sea-level horizon, whose
	// line of sight from the camera clears the sea-level sphere and that
	// the view frames.
	camera := view_globe_camera_position(view)
	peaks := make([dynamic]mln_style.Lat_Lng, context.temp_allocator)
	for step in 1 ..< 2000 {
		peak := ll(45.0 + f64(step) / 200.0, 10.0)
		scale := 1.0 + height / VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS
		top := vertical_perspective_projection_surface_vector(&peak) * scale
		// The point of the line of sight nearest the planet's center
		// is above sea level, or past the peak.
		ray := top - camera
		along := support.clamp_nan(-linalg.dot(camera, ray) / linalg.length2(ray), 0.0, 1.0)
		clear := linalg.length(camera + ray * along) > 1.0
		pixel, clip := vertical_perspective_projection_lat_lng_to_screen_coordinate(view, &peak, height)
		framed := clip.w > 0.0 && 0.0 <= pixel.x && pixel.x < 512.0 && 0.0 <= pixel.y && pixel.y < 512.0
		if view_is_location_occluded(view, &peak) && clear && framed {
			append(&peaks, peak)
		}
	}
	testing.expect(t, len(peaks) != 0)
	for &peak in peaks {
		point := mln_style.world_mapping_world_from_lat_lng(&mln_style.mercator, &peak)
		covered := false
		for tile in cover {
			tiles := f64(u32(1) << tile.canonical.z)
			covered ||=
				math.floor(point.x * tiles) == f64(tile.canonical.x) &&
				math.floor(point.y * tiles) == f64(tile.canonical.y)
		}
		testing.expectf(t, covered, "no tile covers %v", peak)
	}
}

// Over terrain, the globe's cover measures tile distance to the raised
// ground shell at `center_altitude` rather than sea level, so a high-zoom
// view over an elevated plateau keeps its nominal zoom.
@(test)
tile_store__tile_cover__tests__the_globe_cover_over_elevated_terrain_keeps_the_nominal_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := Options {
		min_zoom  = 0,
		max_zoom  = 22,
		tile_size = 512,
		overscale = false,
	}
	camera := Camera {
		size   = {512, 512},
		center = {0.0, 0.0},
		zoom   = 18.0,
	}
	camera.elevation = 3000.0
	transform_ := globe_of(camera)
	defer transform_destroy(&transform_)
	plateau := elevation_ranges_default()
	defer elevation_ranges_destroy(&plateau)
	elevation_ranges_insert(&plateau, cn(0, 0, 0), 3000.0, 3000.0)
	by_size_, z, range, _ := source_cover(&transform_, options)
	held := by_size_
	held.zoom_tolerance = DEFAULT_ZOOM_TOLERANCE
	for parameters in ([]^Tile_Cover_Parameters{&by_size_, &held}) {
		cover := cover_of(parameters, z, range, nil, &plateau)
		testing.expect(t, len(cover) != 0)
		nominal := true
		for tile in cover {
			nominal &&= tile.canonical.z == 18
		}
		testing.expectf(t, nominal, "%v", cover)
	}
}

// Without terrain, the globe's cover measures from sea level, where the
// ground is: a center raised 3,000 m covers no tile finer than the view
// shows.
@(test)
tile_store__tile_cover__tests__the_globe_cover_without_terrain_ignores_a_raised_center :: proc(t: ^testing.T) {
	testkit.begin(t)
	camera := turned(at(45.0, 10.0, 12.0), pitch = 60.0)
	camera.center_altitude = 3000.0
	transform_ := globe(512, camera)
	defer transform_destroy(&transform_)
	parameters := by_size(&transform_)
	expect_tiles(
		t,
		ids(
			{
				{12, 2161, 1473},
				{12, 2162, 1473},
				{12, 2161, 1472},
				{12, 2162, 1472},
				{12, 2160, 1472},
				{10, 540, 367},
				{10, 539, 367},
			},
		),
		cover_of(&parameters, 12, mln_style.Range(u8){min = 0, max = 22}),
	)
}

// On the globe, ground wholly below sea level under the camera stays
// in the cover: at zoom 14 straight down, the horizon plane of the
// sea-level sphere passes some 1,800 m below the center, above a sea
// floor 2,500 m down. A tile's volume reaches up to sea level at least.
@(test)
tile_store__tile_cover__tests__the_globe_cover_keeps_the_sea_floor_under_the_camera :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := Options {
		min_zoom  = 0,
		max_zoom  = 22,
		tile_size = 512,
		overscale = false,
	}
	transform_ := globe_of(Camera{size = {256, 256}, center = {0.0, 0.0}, zoom = 14.0})
	defer transform_destroy(&transform_)
	sea_floor := elevation_ranges_default()
	defer elevation_ranges_destroy(&sea_floor)
	elevation_ranges_insert(&sea_floor, cn(0, 0, 0), -2500.0, -2500.0)
	cover := terrain_cover_of(&transform_, options, &sea_floor)
	unknown := elevation_ranges_default()
	defer elevation_ranges_destroy(&unknown)
	expect_tiles(t, terrain_cover_of(&transform_, options, &unknown), cover)
	testing.expect(t, len(cover) != 0)
}

// `visible_world_copies` matches the wraps of a zoom-0 `tile_store_tile_cover`
// across Mercator (normal, wide, shifted, pitched), globe (full and blending),
// non-wrapping planar, and empty views.
@(test)
tile_store__tile_cover__tests__visible_world_copies_matches_root_tile_cover :: proc(t: ^testing.T) {
	testkit.begin(t)
	cover_wraps :: proc(view: ^View) -> []i16 {
		parameters := tile_cover_parameters_make(view)
		parameters.content_overflows = false
		cover := cover_of(&parameters, 0, mln_style.Range(u8){min = 0, max = 0})
		wraps := make([]i16, len(cover), context.temp_allocator)
		for tile, i in cover {
			wraps[i] = tile.wrap
		}
		return wraps
	}

	mercator_normal := transform(512, 512)
	defer transform_destroy(&mercator_normal)
	jump_to(&mercator_normal, at(0.1, -0.1, 2.0))

	mercator_wide := transform(3 * 512, 512)
	defer transform_destroy(&mercator_wide)
	jump_to(&mercator_wide, at(0.0, 0.0, 0.0))

	mercator_shifted := transform(512, 512)
	defer transform_destroy(&mercator_shifted)
	jump_to(&mercator_shifted, at(0.1, f64(1440.0) - f64(180.1), 1.0))

	mercator_pitched := transform(1024, 768)
	defer transform_destroy(&mercator_pitched)
	jump_to(&mercator_pitched, turned(at(40.0, -179.0, 2.0), pitch = 60.0, bearing = 35.0))

	full_globe := globe(512, at(10.0, 20.0, 3.0))
	defer transform_destroy(&full_globe)

	blending_globe := globe(512, at(10.0, 20.0, 6.0))
	defer transform_destroy(&blending_globe)
	transform_set_projection(&blending_globe, blending_projection())
	for step in 1 ..= 6 {
		jump_to(&blending_globe, over(10.0, 20.0 + 120.0 * f64(step)))
	}

	non_wrapping := transform(512, 512)
	defer transform_destroy(&non_wrapping)
	transform_set_projection(&non_wrapping, view_projection_planar(identity()))
	jump_to(&non_wrapping, at(0.0, 0.0, 1.0))

	empty := transform_make(.Height_Only)
	defer transform_destroy(&empty)

	Case :: struct {
		what: string,
		view: ^View,
	}
	cases := []Case {
		{"mercator normal", &mercator_normal.state.view},
		{"mercator wide", &mercator_wide.state.view},
		{"mercator shifted", &mercator_shifted.state.view},
		{"mercator pitched", &mercator_pitched.state.view},
		{"full globe", &full_globe.state.view},
		{"blending globe", &blending_globe.state.view},
		{"non-wrapping planar", &non_wrapping.state.view},
		{"empty view", &empty.state.view},
	}
	for case_ in cases {
		copies := visible_world_copies(case_.view, context.temp_allocator)
		wraps := cover_wraps(case_.view)
		testing.expectf(t, slice.equal(copies[:], wraps), "%s: %v, not %v", case_.what, copies, wraps)
	}
}

// The function-replay oracle's corpora (testdata/replay/<function>.md).

// Calls `replay` with each case of the corpus of `function`, whose corpus has
// `cases`, up to the first that differs. Returns how many `replay` left out.
replay_corpus :: proc(
	t: ^testing.T,
	function: string,
	cases: int,
	replay: proc(t: ^testing.T, at: string, input, output: serde_json.Value) -> (ok, left_out: bool),
) -> (
	left_out: int,
) {
	path := testkit.package_file(strings.concatenate({"testdata/replay/", function, ".jsonl"}, context.temp_allocator))
	text, read_err := os.read_entire_file(path, context.allocator)
	if read_err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(read_err))
		return
	}
	defer delete(text)
	rest := string(text)
	line_number := 0
	for line in strings.split_lines_iterator(&rest) {
		line_number += 1
		doc: serde_json.Document
		defer serde_json.document_destroy(&doc)
		if err := serde_json.document_parse(&doc, line); err != nil {
			testing.expectf(t, false, "line %d is not JSON", line_number)
			return
		}
		at := fmt.tprintf("line %d (%s)", line_number, replay_string(replay_member(doc.root, "test")))
		ok, skipped := replay(t, at, replay_member(doc.root, "in"), replay_member(doc.root, "out"))
		if !ok {
			return
		}
		if skipped {
			left_out += 1
		}
		free_all(context.temp_allocator)
	}
	testing.expect_value(t, line_number, cases)
	return left_out
}

@(test)
port__tile_store__tile_cover__replay_covering_zoom_level :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_corpus(
		t,
		"covering_zoom_level",
		144,
		proc(t: ^testing.T, at: string, input, output: serde_json.Value) -> (ok, left_out: bool) {
			found := covering_zoom_level(
				replay_number(replay_member(input, "zoom")),
				replay_bool(replay_member(input, "round_zoom")),
				u16(replay_int(replay_member(input, "size"))),
			)
			expected := i32(replay_int(output))
			return testing.expectf(t, found == expected, "%s: %d, not %d", at, found, expected), false
		},
	)
}

@(test)
port__tile_store__tile_cover__replay_tile_cover :: proc(t: ^testing.T) {
	testkit.begin(t)
	left_out := replay_corpus(
		t,
		"tile_cover",
		722,
		proc(t: ^testing.T, at: string, input, output: serde_json.Value) -> (ok, left_out: bool) {
			return replay_cover(t, at, input, output, nil)
		},
	)
	testing.expect_value(t, left_out, 7)
}

@(test)
port__tile_store__tile_cover__replay_terrain_tile_cover :: proc(t: ^testing.T) {
	testkit.begin(t)
	left_out := replay_corpus(
		t,
		"terrain_tile_cover",
		900,
		proc(t: ^testing.T, at: string, input, output: serde_json.Value) -> (ok, left_out: bool) {
			ranges := replay_ranges(replay_member(input, "ranges"))
			defer elevation_ranges_destroy(&ranges)
			return replay_cover(t, at, input, output, &ranges)
		},
	)
	testing.expect_value(t, left_out, 0)
}

// Covers the view of a case, over the ground of `ranges` where it has some,
// and compares the tiles and their order. It leaves out a view in the national
// grid, whose converter belongs to tools/render_test.
replay_cover :: proc(
	t: ^testing.T,
	at: string,
	input, output: serde_json.Value,
	ranges: ^Elevation_Ranges,
) -> (
	ok, left_out: bool,
) {
	state := replay_member(input, "state")
	params, known := replay_view_params(replay_member(state, "view"))
	if !known {
		return true, true
	}
	view := view_make(params)
	defer view_destroy(&view)

	parameters := Tile_Cover_Parameters {
		view                  = &view,
		zoom_tolerance        = replay_number(replay_member(state, "zoom_tolerance")),
		requested_zoom        = replay_maybe_number(replay_member(state, "requested_zoom")),
		round_zoom            = replay_bool(replay_member(state, "round_zoom")),
		max_content_elevation = replay_number(replay_member(state, "max_content_elevation")),
		content_overflows     = replay_bool(replay_member(state, "content_overflows")),
	}
	z := u8(replay_int(replay_member(input, "z")))
	zoom_range := replay_zoom_range(replay_member(input, "zoom_range"))
	overscaled_z := replay_maybe_zoom(replay_member(input, "overscaled_z"))
	found: []Overscaled_Tile_ID
	if ranges != nil {
		found = terrain_tile_cover(&parameters, z, zoom_range, overscaled_z, ranges)
	} else {
		found = tile_store_tile_cover(&parameters, z, zoom_range, overscaled_z)
	}
	defer delete(found, context.allocator)

	tiles := replay_array(output)
	expected := make([]Overscaled_Tile_ID, len(tiles), context.temp_allocator)
	for tile, i in tiles {
		id := replay_array(tile)
		expected[i] = overscaled_tile_id_make(
			u8(replay_int(id[0])),
			i16(replay_int(id[1])),
			replay_canonical({id[2], id[3], id[4]}),
		)
	}
	when !testkit.GOLDEN_BITS {
		// The last bit of a distance decides the order of two tiles that are as
		// far, one on each side of the antimeridian.
		slice.sort_by_cmp(found, overscaled_tile_id_cmp)
		slice.sort_by_cmp(expected, overscaled_tile_id_cmp)
	}
	return testing.expectf(t, slice.equal(found, expected), "%s: %v, not %v", at, found, expected), false
}

// The parameters of a view; not ok, with nothing to destroy, for one in the
// national grid.
replay_view_params :: proc(v: serde_json.Value) -> (params: View_Params, ok: bool) {
	projection := replay_member(v, "projection")
	from := replay_string(replay_member(projection, "from"))
	to := replay_string(replay_member(projection, "to"))
	if from == "EPSG:27700" {
		return {}, false
	}
	params = view_params_make()
	view_projection_destroy(&params.projection)
	if from == to {
		params.projection = view_projection_single(replay_projection(to))
	} else {
		between, err := view_projection_between(
			replay_projection(from),
			replay_projection(to),
			replay_number(replay_member(projection, "transition")),
		)
		fmt.assertf(err == nil, "%s to %s blend", from, to)
		params.projection = between
	}

	size := replay_array(replay_member(v, "size"))
	params.size = {u32(replay_int(size[0])), u32(replay_int(size[1]))}
	params.padding = replay_insets(replay_member(v, "padding"))
	params.frustum_offset = replay_insets(replay_member(v, "frustum_offset"))
	north := replay_string(replay_member(v, "north_orientation"))
	fmt.assertf(north == "Upwards", "north is %s", north)
	params.center_clamped_to_ground = replay_bool(replay_member(v, "center_clamped_to_ground"))
	camera_projection := replay_member(v, "camera_projection")
	if offset, oblique := serde_json.value_get(camera_projection, "Oblique"); oblique {
		params.camera_projection = Camera_Projection_Oblique {
			height_offset = replay_pair(offset),
		}
	}
	pose := replay_member(v, "pose")
	focus := replay_pair(replay_member(pose, "focus"))
	center_point := replay_pair(replay_member(pose, "center_point"))
	params.pose = {
		focus           = Focus{focus.x, focus.y},
		center_point    = center_point,
		center_altitude = replay_number(replay_member(pose, "center_altitude")),
		scale           = replay_number(replay_member(pose, "scale")),
		bearing         = replay_number(replay_member(pose, "bearing")),
		pitch           = replay_number(replay_member(pose, "pitch")),
		roll            = replay_number(replay_member(pose, "roll")),
		fov             = replay_number(replay_member(pose, "fov")),
	}
	params.terrain_min_elevation = replay_maybe_number(replay_member(v, "terrain_min_elevation"))
	params.min_content_elevation = replay_number(replay_member(v, "min_content_elevation"))
	return params, true
}

replay_projection :: proc(name: string) -> mln_style.Map_Projection {
	switch name {
	case "mercator":
		return mln_style.map_projection_mercator()
	case "vertical-perspective":
		return mln_style.map_projection_vertical_perspective()
	case "identity":
		return mln_style.map_projection_identity()
	}
	fmt.panicf("no projection %s", name)
}

replay_ranges :: proc(v: serde_json.Value) -> Elevation_Ranges {
	ranges := elevation_ranges_default()
	if made_of := replay_array(replay_member(v, "made_of")); len(made_of) == 2 {
		ranges.made_of = Elevation_Ranges_Made_Of{Source_Key(replay_int(made_of[0])), u64(replay_int(made_of[1]))}
	}
	for tile in replay_array(replay_member(v, "dem_tiles")) {
		entry := replay_array(tile)
		insert_observation(&ranges.dem_tiles, replay_canonical(replay_array(entry[0])), entry[1])
	}
	for tile in replay_array(replay_member(v, "bounds")) {
		entry := replay_array(tile)
		ranges.bounds[replay_canonical(replay_array(entry[0]))] = {
			f32(replay_number(entry[1])),
			f32(replay_number(entry[2])),
		}
	}
	ranges.dem_zooms = replay_zoom_range(replay_member(v, "dem_zooms"))
	ranges.max_overscale = replay_maybe_zoom(replay_member(v, "max_overscale"))
	ranges.exaggeration = replay_number(replay_member(v, "exaggeration"))
	return ranges
}

// `O` is `Elevation_Ranges.dem_tiles`' `Observation`, whose name and variants'
// names render_terrain_cover.odin keeps to itself.
insert_observation :: proc(
	dem_tiles: ^map[mln_style.Canonical_Tile_ID]$O,
	tile: mln_style.Canonical_Tile_ID,
	v: serde_json.Value,
) {
	Heights :: intrinsics.type_variant_type_of(O, 0)
	Missing :: intrinsics.type_variant_type_of(O, 1)
	if heights, ok := serde_json.value_get(v, "heights"); ok {
		range := replay_pair(heights)
		dem_tiles[tile] = Heights{f32(range.x), f32(range.y)}
	} else {
		dem_tiles[tile] = Missing {
			lowest_zoom = replay_maybe_zoom(replay_member(v, "missing")),
		}
	}
}

replay_canonical :: proc(id: []serde_json.Value) -> mln_style.Canonical_Tile_ID {
	return mln_style.canonical_tile_id_make(u8(replay_int(id[0])), u32(replay_int(id[1])), u32(replay_int(id[2])))
}

replay_zoom_range :: proc(v: serde_json.Value) -> mln_style.Range(u8) {
	range := replay_array(v)
	return mln_style.Range(u8){min = u8(replay_int(range[0])), max = u8(replay_int(range[1]))}
}

// Top, left, bottom and right.
replay_insets :: proc(v: serde_json.Value) -> Edge_Insets {
	insets := replay_array(v)
	return {
		top = replay_number(insets[0]),
		left = replay_number(insets[1]),
		bottom = replay_number(insets[2]),
		right = replay_number(insets[3]),
	}
}

// The member `key` of `v`, or null.
replay_member :: proc(v: serde_json.Value, key: string) -> serde_json.Value {
	member, _ := serde_json.value_get(v, key)
	return member
}

replay_array :: proc(v: serde_json.Value) -> []serde_json.Value {
	array, _ := v.(serde_json.Array)
	return array[:]
}

replay_string :: proc(v: serde_json.Value) -> string {
	text, _ := serde_json.value_as_str(v)
	return text
}

replay_bool :: proc(v: serde_json.Value) -> bool {
	value, _ := v.(bool)
	return value
}

replay_int :: proc(v: serde_json.Value) -> i64 {
	i, _ := serde_json.value_as_i64(v)
	return i
}

replay_maybe_zoom :: proc(v: serde_json.Value) -> Maybe(u8) {
	if serde_json.value_is_null(v) {
		return nil
	}
	return u8(replay_int(v))
}

// A float of the corpus: a number, or the name of one that JSON lacks.
replay_number :: proc(v: serde_json.Value) -> f64 {
	switch replay_string(v) {
	case "NaN":
		return math.nan_f64()
	case "inf":
		return math.INF_F64
	case "-inf":
		return math.NEG_INF_F64
	}
	number, _ := serde_json.value_as_f64(v)
	return number
}

replay_maybe_number :: proc(v: serde_json.Value) -> Maybe(f64) {
	if serde_json.value_is_null(v) {
		return nil
	}
	return replay_number(v)
}

replay_pair :: proc(v: serde_json.Value) -> [2]f64 {
	pair := replay_array(v)
	return {replay_number(pair[0]), replay_number(pair[1])}
}

// The generator of the random views, which the oracle draws too.
Rng :: distinct u64

rng_next :: proc(r: ^Rng) -> u64 {
	r^ ~= r^ << 13
	r^ ~= r^ >> 7
	r^ ~= r^ << 17
	return u64(r^)
}

rng_below :: proc(r: ^Rng, n: u64) -> u64 {
	return (rng_next(r) >> 20) % n
}

rng_f64 :: proc(r: ^Rng, lo, hi: f64) -> f64 {
	unit := f64(rng_next(r) >> 11) / f64(u64(1) << 53)
	return lo + unit * (hi - lo)
}

// FNV-1a of a group's results.
Hash :: distinct u64

hash_u64 :: proc(h: ^Hash, value: u64) {
	for i in uint(0) ..< 8 {
		h^ = (h^ ~ Hash(value >> (8 * i) & 0xff)) * 0x100000001b3
	}
}

hash_tiles :: proc(h: ^Hash, tiles: []Overscaled_Tile_ID) {
	hash_u64(h, u64(len(tiles)))
	for tile in tiles {
		hash_u64(h, u64(tile.overscaled_z))
		hash_u64(h, u64(i64(tile.wrap)))
		hash_u64(h, u64(tile.canonical.z))
		hash_u64(h, u64(tile.canonical.x))
		hash_u64(h, u64(tile.canonical.y))
	}
}

// What a random view draws in: Mercator, the globe, the globe blending into
// Mercator, and a flat world that doesn't wrap and is valid in a part of its
// square.
Kind :: enum {
	Mercator,
	Globe,
	Blending,
	Planar,
}

random_projection :: proc(r: ^Rng, kind: Kind) -> View_Projection {
	projection: View_Projection
	switch kind {
	case .Mercator:
		projection = view_projection_mercator()
	case .Globe:
		projection = view_projection_vertical_perspective()
	case .Blending:
		projection, _ = view_projection_between(
			mln_style.map_projection_vertical_perspective(),
			mln_style.map_projection_mercator(),
			rng_f64(r, 0.0, 1.0),
		)
	case .Planar:
		x0 := rng_f64(r, -90.0, 20.0)
		y0 := rng_f64(r, -90.0, 20.0)
		x1 := rng_f64(r, x0 + 5.0, 90.0)
		y1 := rng_f64(r, y0 + 5.0, 90.0)
		part := mln_style.crs_identity()
		part.valid_bounds = {
			min = mln_style.Crs_Point{x0, y0},
			max = mln_style.Crs_Point{x1, y1},
		}
		projection = view_projection_planar(mapping(part))
	}
	return projection
}

random_view :: proc(r: ^Rng, kind: Kind) -> View {
	params := view_params_make()
	view_projection_destroy(&params.projection)
	params.projection = random_projection(r, kind)
	width := u32(1 + rng_below(r, 2000))
	height := u32(1 + rng_below(r, 1500))
	params.size = {0, height} if rng_below(r, 60) == 0 else {width, height}
	if rng_below(r, 3) == 0 {
		top := rng_f64(r, 0.0, 200.0)
		left := rng_f64(r, 0.0, 200.0)
		params.padding = Edge_Insets {
			top    = top,
			left   = left,
			bottom = 0.0,
			right  = 0.0,
		}
	}
	if rng_below(r, 3) == 0 {
		params.min_content_elevation = rng_f64(r, -5000.0, 100.0)
	}
	pose := &params.pose
	pose.center_point.x = rng_f64(r, -1.2, 1.2)
	if rng_below(r, 8) == 0 {
		pose.center_point.y = rng_f64(r, -2.0, 2.0)
	} else {
		pose.center_point.y = rng_f64(r, -0.45, 0.45)
	}
	// Where the world's copies end, as far as tile IDs reach.
	if rng_below(r, 12) == 0 {
		pose.center_point.x += -32766.0 if rng_below(r, 2) == 0 else 32766.0
	}
	if rng_below(r, 3) == 0 {
		pose.center_altitude = rng_f64(r, -300.0, 4000.0)
	}
	pose.scale = zoom_scale(rng_f64(r, -1.0, 5.0) if rng_below(r, 2) == 0 else rng_f64(r, 4.0, 18.0))
	if rng_below(r, 3) != 0 {
		pose.bearing = rng_f64(r, -3.2, 3.2)
	}
	if rng_below(r, 3) != 0 {
		pose.pitch = rng_f64(r, 0.0, 1.5)
	}
	if rng_below(r, 4) == 0 {
		pose.roll = rng_f64(r, -3.2, 3.2)
	}
	if rng_below(r, 3) == 0 {
		pose.fov = rng_f64(r, 0.2, 1.4)
	}
	return view_make(params)
}

// The covers of 4,000 random views, on flat ground and over random terrain, for
// sources of random zoom ranges and content, and their world copies, are the
// oracle's, tile for tile and in order. The hashes are what it printed.
@(test)
port__tile_store__tile_cover__random_views_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	Function :: enum {
		Flat,
		Terrain,
		Level,
		Copies,
	}
	expected := [Kind][Function]Hash {
		.Mercator = {
			.Flat = 0x10612dfa3d7ac125,
			.Terrain = 0xb9785ed9328250d5,
			.Level = 0x24e5c1675338c142,
			.Copies = 0x1d0b43b3711ce889,
		},
		.Globe = {
			.Flat = 0x20530a316d779af8,
			.Terrain = 0x08ed0f9982729a71,
			.Level = 0x69bfdb879e6181ae,
			.Copies = 0x43f03731e0320644,
		},
		.Blending = {
			.Flat = 0x4e2159cc5f506e4b,
			.Terrain = 0x160e3d29c5874cf7,
			.Level = 0x7e0572a03d67b50b,
			.Copies = 0x71acf4368f9cf4b9,
		},
		.Planar = {
			.Flat = 0x1038e708eef7feb8,
			.Terrain = 0xaf1ac2fd7f9f9d4b,
			.Level = 0xff0d049e65cc0d96,
			.Copies = 0xd1798dfb6e25e9a5,
		},
	}
	h: [Kind][Function]Hash
	for &group in h {
		for &hash in group {
			hash = 0xcbf29ce484222325
		}
	}
	r := Rng(0x1234_5678_9abc_def1)
	for n in 0 ..< 4000 {
		defer free_all(context.temp_allocator)
		kind := Kind(n % len(Kind))
		view := random_view(&r, kind)
		defer view_destroy(&view)
		zoom := view_zoom(&view)
		state := tile_cover_parameters_make(&view)
		switch rng_below(&r, 6) {
		case 0:
			state.zoom_tolerance = 0.0
		case 1:
			state.zoom_tolerance = 1.0
		case 2:
			state.zoom_tolerance = math.nan_f64()
		case 3:
			if f64(zoom) < 4.0 && view_params(&view).pose.pitch < 1.0 {
				state.zoom_tolerance = math.INF_F64
			}
		}
		if rng_below(&r, 2) == 0 {
			state.requested_zoom = zoom + rng_f64(&r, -1.0, 1.5)
		}
		state.round_zoom = rng_below(&r, 2) == 0
		if rng_below(&r, 3) == 0 {
			state.max_content_elevation = rng_f64(&r, 0.0, 900.0)
		}
		state.content_overflows = rng_below(&r, 3) != 0
		size := u16(256) if rng_below(&r, 2) == 0 else 512
		z := u8(clamp(covering_zoom_level(zoom, state.round_zoom, size), 0, 18))
		highest := z / 2 if rng_below(&r, 4) == 0 else z + u8(rng_below(&r, 3))
		lowest := u8(rng_below(&r, 8)) if rng_below(&r, 3) == 0 else 0
		zoom_range := mln_style.Range(u8) {
			min = lowest,
			max = highest,
		}
		overscaled_z: Maybe(u8)
		if rng_below(&r, 2) == 0 {
			overscaled_z = z + u8(rng_below(&r, 4))
		}
		terrain := elevation_ranges_default()
		defer elevation_ranges_destroy(&terrain)
		observations := rng_below(&r, 5)
		for _ in 0 ..< observations {
			dem_z := u8(rng_below(&r, 5))
			x := u32(rng_below(&r, u64(1) << dem_z))
			y := u32(rng_below(&r, u64(1) << dem_z))
			low := f32(rng_f64(&r, -500.0, 2000.0))
			high := low + f32(rng_f64(&r, 0.0, 3000.0))
			elevation_ranges_insert(&terrain, cn(dem_z, x, y), low, high)
		}
		level := u8(rng_below(&r, 5))

		g := &h[kind]
		hash_tiles(&g[.Flat], cover_of(&state, min(z, highest), zoom_range, overscaled_z))
		hash_tiles(&g[.Terrain], cover_of(&state, min(z, highest), zoom_range, overscaled_z, &terrain))
		all := globe_level_cover(
			&state,
			level,
			mln_style.Range(u8){min = 0, max = 2},
			overscaled_z,
			context.temp_allocator,
		)
		hash_tiles(&g[.Level], all[:])
		copies := visible_world_copies(&view, context.temp_allocator)
		hash_u64(&g[.Copies], u64(len(copies)))
		for wrap in copies {
			hash_u64(&g[.Copies], u64(i64(wrap)))
		}
	}
	for group, kind in h {
		for hash, function in group {
			testing.expectf(
				t,
				testkit.golden_hash(hash, expected[kind][function]),
				"%v, %v: got %#16x",
				kind,
				function,
				hash,
			)
		}
	}
}

@(test)
tile_store__tile_cover__tests__low_sun_adds_only_sunward_tiles_and_preserves_the_visible_cover :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform_ := transform(256, 256)
	defer transform_destroy(&transform_)
	jump_to(&transform_, at(0.0, 0.00072, 17.0))
	levels := mln_style.Range(u8) {
		min = 0,
		max = 17,
	}
	for max_content_elevation in ([?]f64{0.0, 15.0, 52.0}) {
		state := params(&transform_)
		state.max_content_elevation = max_content_elevation
		ordinary := cover_of(&state, 17, levels)
		extra := make([dynamic]Unwrapped_Tile_ID, context.temp_allocator)
		expanded := shadow_tile_cover(&state, 17, levels, nil, nil, {2.0, 0.0}, &extra, context.temp_allocator)
		testing.expectf(t, len(extra) == 2, "elevation %v: %v", max_content_elevation, extra)
		for tile in extra {
			testing.expect_value(t, tile.canonical.x, (1 << 16) - 1)
		}
		camera := make([dynamic]Overscaled_Tile_ID, context.temp_allocator)
		for id in expanded {
			if !slice.contains(extra[:], overscaled_tile_id_to_unwrapped(id)) {
				append(&camera, id)
			}
		}
		expect_tiles(t, camera[:], ordinary)
	}
}
