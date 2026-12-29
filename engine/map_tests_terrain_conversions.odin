#+test
#+private file
package mln_engine

// How the map converts between screen points and locations over the terrain,
// and fits cameras there: a pixel meets the ground the renderer drew under it,
// a location projects at the height it was drawn at, and where neither is drawn
// the plane through the center stands in for it.

import "core:c/libc"
import "core:fmt"
import "core:math"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// One pixel at zoom 12, in Web Mercator at zoom 0.
PIXEL :: f64(1.0) / (f64(512.0) * f64(4096.0))

// The style of `STYLE` without its terrain.
FLAT_STYLE :: `{
    "version": 8,
    "center": [10, 20],
    "zoom": 3,
    "sources": {"dem": {"type": "raster-dem", "tiles": ["dem/{z}/{x}/{y}.png"]}},
    "layers": []
}`

center :: proc() -> mln_style.Lat_Lng {
	return ll(20.0, 10.0)
}

// A ridge 800 m high running east and west, 100 pixels at zoom 12 south of
// `center` and 60 pixels wide on each side, on sea level. The renderer drew
// it only south of the world's `drawn_from` (Web Mercator at zoom 0).
Ridge :: struct {
	using arc:  support.Arc,
	elevation:  Elevation,
	y:          f64,
	drawn_from: f64,
}

RIDGE_PEAK :: f64(800.0)
RIDGE_HALF_WIDTH :: f64(60.0) * PIXEL

@(rodata)
ridge_vtable := Elevation_VTable {
	at         = ridge_at,
	min_at     = ridge_min_at,
	surface_at = ridge_surface_at,
	range      = ridge_range,
}

// A new strong reference; release it with `elevation_release`.
ridge_drawn_from :: proc(drawn_from: f64) -> ^Elevation {
	middle := center()
	self := support.arc_create(Ridge{y = world(&middle).y + 100.0 * PIXEL, drawn_from = drawn_from})
	self.elevation = {
		owner  = &self.arc,
		vtable = &ridge_vtable,
	}
	return &self.elevation
}

ridge_surface :: proc(self: ^Ridge, world: [2]f64) -> (meters: f64, ok: bool) {
	if !(world.y >= self.drawn_from) {
		return 0, false
	}
	return RIDGE_PEAK * support.max_num(1.0 - abs(world.y - self.y) / RIDGE_HALF_WIDTH, 0.0), true
}

ridge_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	wrapped := mln_style.lat_lng_wrapped(location)
	return ridge_surface(container_of(self, Ridge, "elevation"), world(&wrapped))
}

ridge_min_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	return 0.0, true
}

ridge_surface_at :: proc(self: ^Elevation, world: [2]f64) -> (meters: f64, ok: bool) {
	return ridge_surface(container_of(self, Ridge, "elevation"), world)
}

ridge_range :: proc(self: ^Elevation) -> (low, high: f64, ok: bool) {
	return 0.0, RIDGE_PEAK, true
}

// A 512 by 512 map of `style` at zoom 12 over `center`, unless `camera` gives a
// center, with the rest of `camera`, its center clamped to the ground if
// `clamped`, and `ground` drawn unless it is nil. Borrows `ground`. Free the
// map with `map_destroy`.
map_over :: proc(
	style: string,
	ground: ^Elevation,
	clamped: bool,
	camera: Camera_Options,
	run_loop: ^Queue(struct {}),
) -> Map {
	self := pitchable(style, run_loop)
	map_set_center_clamped_to_ground(&self, clamped)
	jump := camera
	if jump.center == nil {
		jump.center = center()
	}
	if jump.zoom == nil {
		jump.zoom = 12.0
	}
	map_jump_to(&self, &jump)
	if ground != nil {
		report(&self, ground_event(ground))
	}
	return self
}

pitched :: proc(pitch: f64) -> Camera_Options {
	return {pitch = pitch}
}

// The location under `pixel` (y down) of `view` on the plane `height` meters
// above sea level.
on_plane :: proc(view: ^View, pixel: ^Screen_Coordinate, height: f64) -> mln_style.Lat_Lng {
	location, err := view_screen_coordinate_to_lat_lng_at(view, pixel, height, .Unwrapped)
	fmt.assertf(err == nil, "no location under %v", pixel^)
	return location
}

// Pixels over the lower half of a 512 by 512 view.
lower_half :: proc() -> (pixels: [9 * 9]Screen_Coordinate) {
	for row in 0 ..= 8 {
		for column in 0 ..= 8 {
			pixels[row * 9 + column] = {16.0 + 60.0 * f64(column), 270.0 + 28.0 * f64(row)}
		}
	}
	return pixels
}

// Asserts that two pixels are within `tolerance` of each other on each axis.
assert_same_pixel :: proc(
	t: ^testing.T,
	expected, actual: Screen_Coordinate,
	tolerance: f64,
	loc := #caller_location,
) {
	testkit.expect_abs_diff_eq(t, expected, actual, epsilon = tolerance, loc = loc)
}

// Asserts that two places are within `tolerance` degrees of each other in
// latitude and in longitude.
assert_same_place :: proc(
	t: ^testing.T,
	expected, actual: mln_style.Lat_Lng,
	tolerance: f64,
	loc := #caller_location,
) {
	testkit.expect_abs_diff_eq(
		t,
		[2]f64{expected.lat, expected.lon},
		[2]f64{actual.lat, actual.lon},
		epsilon = tolerance,
		loc = loc,
	)
}

map_location :: proc(
	t: ^testing.T,
	self: ^Map,
	pixel: ^Screen_Coordinate,
	wrap_mode: mln_style.Wrap_Mode,
	loc := #caller_location,
) -> mln_style.Lat_Lng {
	location, err := map_lat_lng_for_pixel(self, pixel, wrap_mode)
	testing.expectf(t, err == nil, "no location under %v", pixel^, loc = loc)
	return location
}

converter_location :: proc(
	t: ^testing.T,
	self: ^View_Converter,
	pixel: ^Screen_Coordinate,
	wrap_mode: mln_style.Wrap_Mode,
	loc := #caller_location,
) -> mln_style.Lat_Lng {
	location, err := view_converter_lat_lng_for_pixel(self, pixel, wrap_mode)
	testing.expectf(t, err == nil, "no location under %v", pixel^, loc = loc)
	return location
}

// Free it with `view_converter_destroy`.
converter_from_view :: proc(t: ^testing.T, view: ^Map_View, loc := #caller_location) -> View_Converter {
	converter, err := view_converter_from_view(view)
	testing.expect(t, err == nil, loc = loc)
	return converter
}

fit_of :: proc(
	t: ^testing.T,
	self: ^Map,
	area: mln_style.Lat_Lng_Bounds,
	options: Camera_Fit_Options,
	loc := #caller_location,
) -> Camera_Options {
	area, options := area, options
	camera, err := map_camera_for_lat_lng_bounds(self, &area, &options)
	testing.expect(t, err == nil, loc = loc)
	return camera
}

// Checks that two cameras have centers within 1e-9 degrees of each other and
// zooms within 1e-9 levels.
assert_same_fit :: proc(t: ^testing.T, expected, actual: Camera_Options, loc := #caller_location) {
	expected_center, has_expected := expected.center.?
	actual_center, has_actual := actual.center.?
	testing.expect(t, has_expected && has_actual, loc = loc)
	assert_same_place(t, expected_center, actual_center, 1e-9, loc)
	testkit.expect_abs_diff_eq(
		t,
		expected.zoom.? or_else math.nan_f64(),
		actual.zoom.? or_else math.nan_f64(),
		epsilon = 1e-9,
		loc = loc,
	)
}

// A pixel converts to where its line of sight meets the ground the
// renderer drew, on the ridge as on the sea level around it, and that
// location converts back to the pixel at the height it was drawn at. On
// the ridge, sea level under the pixel lies elsewhere on the screen.
@(test)
map__tests__terrain_conversions__a_pixel_meets_the_drawn_ground_and_its_location_stands_on_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	ridge := ridge_drawn_from(0.0)
	defer elevation_release(ridge)
	map_ := map_over(STYLE, ridge, true, pitched(60.0), &run_loop)
	defer map_destroy(&map_)
	view := &map_.transform.state.view
	testing.expect_value(t, view_center_altitude(view), 0.0)

	pixels := lower_half()
	on_the_ridge := 0
	for &pixel in pixels {
		location := map_location(t, &map_, &pixel, .Unwrapped)
		height, drawn := elevation_surface_at(ridge, world(&location))
		testing.expect(t, drawn)
		assert_same_pixel(t, pixel, map_pixel_for_lat_lng(&map_, &location).point, 0.01)
		if height > 100.0 {
			on_the_ridge += 1
			sea_level := view_lat_lng_to_screen_coordinate(view, &location)
			testing.expectf(t, abs(sea_level.y - pixel.y) > 1.0, "%v meets the ridge at %v m", pixel, height)
		}
	}
	testing.expectf(t, on_the_ridge > 9, "%v pixels of the ridge", on_the_ridge)
	together, err := map_lat_lngs_for_pixels(&map_, pixels[:], .Wrapped)
	defer delete(together)
	testing.expect(t, err == nil)
	if testing.expect_value(t, len(together), len(pixels)) {
		for &pixel, i in pixels {
			testing.expect_value(t, together[i], map_location(t, &map_, &pixel, .Wrapped))
		}
	}
}

// Where the line of sight meets no ground the renderer drew, as past the
// ground drawn and in the sky, a pixel converts on the plane at the
// center's altitude, and the location converts back there: the center's
// pixel converts to the center, whatever ground was drawn.
@(test)
map__tests__terrain_conversions__where_no_ground_was_drawn_the_plane_through_the_center_stands_in :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	// Drawn only from the center south: the top of a pitched view looks
	// over ground that wasn't drawn.
	middle_location := center()
	ridge := ridge_drawn_from(world(&middle_location).y)
	defer elevation_release(ridge)
	for pitch in ([2]f64{60.0, 85.0}) {
		camera := pitched(pitch)
		camera.center_altitude = 1500.0
		map_ := map_over(STYLE, ridge, false, camera, &run_loop)
		defer map_destroy(&map_)
		view := &map_.transform.state.view
		testing.expect_value(t, view_center_altitude(view), 1500.0)

		pixels := [2]Screen_Coordinate{{40.0, 0.0}, {256.0, 30.0}}
		for &pixel in pixels {
			actual := map_location(t, &map_, &pixel, .Unwrapped)
			testing.expectf(t, on_plane(view, &pixel, 1500.0) == actual, "%v at pitch %v", pixel, pitch)
			// Above the plane's horizon, at pitch 85, the line of sight meets
			// it nowhere.
			if pitch < 80.0 {
				assert_same_pixel(t, pixel, map_pixel_for_lat_lng(&map_, &actual).point, 1e-6)
				sea_level := on_plane(view, &pixel, 0.0)
				testing.expectf(t, abs(sea_level.lat - actual.lat) > 1e-3, "%v meets sea level", pixel)
			}
		}
		middle := sc(256.0, 256.0)
		assert_same_place(t, center(), map_location(t, &map_, &middle, .Unwrapped), 1e-9)
		nan := sc(math.nan_f64(), 0.0)
		_, err := map_lat_lng_for_pixel(&map_, &nan, .Wrapped)
		testing.expect(t, err != nil)
	}
}

// Until the renderer draws the terrain, the map draws flat, and converts
// there, at sea level, as without terrain: here under a center 1500 m up.
@(test)
map__tests__terrain_conversions__before_the_terrain_draws_the_map_converts_on_the_flat_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	camera := pitched(60.0)
	camera.center_altitude = 1500.0
	map_ := map_over(STYLE, nil, false, camera, &run_loop)
	defer map_destroy(&map_)
	ground := map_ground(&map_)
	defer elevation_release(ground)
	testing.expect(t, ground == nil)
	view := &map_.transform.state.view
	pixels := lower_half()
	for &pixel in pixels {
		location := map_location(t, &map_, &pixel, .Unwrapped)
		testing.expect_value(t, location, on_plane(view, &pixel, 0.0))
		converter := view_converter_make(&map_)
		defer view_converter_destroy(&converter)
		testing.expect_value(t, converter_location(t, &converter, &pixel, .Unwrapped), location)
	}
}

// A projection made from the map converts as the map does, on its ground;
// one made from a view converts on the flat map, and on the map's ground
// once given it, to within rounding.
@(test)
map__tests__terrain_conversions__a_projection_converts_on_the_ground_it_is_given :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	ridge := ridge_drawn_from(0.0)
	defer elevation_release(ridge)
	map_ := map_over(STYLE, ridge, true, pitched(60.0), &run_loop)
	defer map_destroy(&map_)
	ground := map_ground(&map_)
	defer elevation_release(ground)
	testing.expect(t, ground == ridge)

	snapshot := map_snapshot(&map_)
	defer map_snapshot_destroy(&snapshot)
	from_map := view_converter_make(&map_)
	defer view_converter_destroy(&from_map)
	flat_ := converter_from_view(t, &snapshot.view)
	defer view_converter_destroy(&flat_)
	grounded := view_converter_with_ground(converter_from_view(t, &snapshot.view), map_ground(&map_))
	defer view_converter_destroy(&grounded)
	state_view := &map_.transform.state.view
	on_the_ridge := 0
	pixels := lower_half()
	for &pixel in pixels {
		expected := map_location(t, &map_, &pixel, .Unwrapped)
		testing.expect_value(t, converter_location(t, &from_map, &pixel, .Unwrapped), expected)
		testing.expect_value(
			t,
			view_converter_pixel_for_lat_lng(&from_map, &expected).point,
			map_pixel_for_lat_lng(&map_, &expected).point,
		)
		on_ground := converter_location(t, &grounded, &pixel, .Unwrapped)
		assert_same_place(t, expected, on_ground, 1e-9)
		assert_same_pixel(t, pixel, view_converter_pixel_for_lat_lng(&grounded, &expected).point, 0.01)

		sea_level := on_plane(state_view, &pixel, 0.0)
		assert_same_place(t, sea_level, converter_location(t, &flat_, &pixel, .Unwrapped), 1e-9)
		if abs(sea_level.lat - expected.lat) > 1e-6 {
			on_the_ridge += 1
		}
	}
	testing.expectf(t, on_the_ridge > 9, "%v pixels meet the ridge", on_the_ridge)
}

// A projection reads the height of its ground where the ground was drawn,
// and none where it wasn't, or on the flat map.
@(test)
map__tests__terrain_conversions__a_projection_reads_the_height_of_its_ground :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	middle := center()
	ridge := ridge_drawn_from(world(&middle).y)
	defer elevation_release(ridge)
	map_ := map_over(STYLE, ridge, true, pitched(60.0), &run_loop)
	defer map_destroy(&map_)
	from_map := view_converter_make(&map_)
	defer view_converter_destroy(&from_map)
	snapshot := map_snapshot(&map_)
	defer map_snapshot_destroy(&snapshot)
	flat_ := converter_from_view(t, &snapshot.view)
	defer view_converter_destroy(&flat_)

	at :: proc(t: ^testing.T, pixels_south: f64, loc := #caller_location) -> mln_style.Lat_Lng {
		middle := center()
		place := world(&middle) + {0.0, pixels_south * PIXEL}
		location, err := mln_style.world_mapping_lat_lng_from_world(&mln_style.mercator, &place)
		testing.expect(t, err == nil, loc = loc)
		return mln_style.lat_lng_wrapped(location)
	}
	south, farther, north := at(t, 100.0), at(t, 130.0), at(t, -10.0)
	peak := view_converter_elevation(&from_map, &south) or_else math.nan_f64()
	testkit.expect_abs_diff_eq(t, RIDGE_PEAK, peak, epsilon = 1e-6)
	flank := view_converter_elevation(&from_map, &farther) or_else math.nan_f64()
	testkit.expect_abs_diff_eq(t, RIDGE_PEAK / 2.0, flank, epsilon = 1e-6)
	_, on_ground := view_converter_elevation(&from_map, &north)
	testing.expectf(t, !on_ground, "north of the drawn ground")
	_, on_flat := view_converter_elevation(&flat_, &south)
	testing.expectf(t, !on_flat, "the flat map")
}

// Ground the camera stands on under its center, at 500 m, that the
// renderer didn't draw, as when the camera is below every tile's range.
Undrawn_Under_Center :: struct {
	using arc: support.Arc,
	elevation: Elevation,
}

@(rodata)
undrawn_under_center_vtable := Elevation_VTable {
	at         = undrawn_under_center_at,
	min_at     = undrawn_under_center_min_at,
	surface_at = undrawn_under_center_surface_at,
	range      = undrawn_under_center_range,
}

undrawn_under_center_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	return 500.0, true
}

undrawn_under_center_min_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	return 500.0, true
}

undrawn_under_center_surface_at :: proc(self: ^Elevation, world: [2]f64) -> (meters: f64, ok: bool) {
	return 0, false
}

undrawn_under_center_range :: proc(self: ^Elevation) -> (low, high: f64, ok: bool) {
	return 500.0, 500.0, true
}

// A projection reads no height from ground the camera stands on but the
// renderer didn't draw.
@(test)
map__tests__terrain_conversions__a_projection_reads_no_height_of_ground_not_drawn :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	ground := support.arc_create(Undrawn_Under_Center{})
	defer support.arc_release(ground)
	ground.elevation = {
		owner  = &ground.arc,
		vtable = &undrawn_under_center_vtable,
	}
	map_ := map_over(STYLE, &ground.elevation, true, pitched(60.0), &run_loop)
	defer map_destroy(&map_)
	converter := view_converter_make(&map_)
	defer view_converter_destroy(&converter)
	middle := center()
	expect_absent(t, view_converter_elevation(&converter, &middle))
}

// A projection given the map's ground fits its view's planes to it as the
// map does, so the far rows of a camera at sea level over ground 1000 m
// below it meet that ground, past the flat map's far plane.
@(test)
map__tests__terrain_conversions__a_projection_sees_as_far_as_its_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	camera := pitched(60.0)
	camera.center_altitude = 0.0
	sunken := flat(-1000.0, -1000.0)
	defer elevation_release(sunken)
	map_ := map_over(STYLE, sunken, false, camera, &run_loop)
	defer map_destroy(&map_)
	view := &map_.transform.state.view
	testing.expect_value(t, view_terrain_min_elevation(view), Maybe(f64)(-1000.0))

	snapshot := map_snapshot(&map_)
	defer map_snapshot_destroy(&snapshot)
	projection := view_converter_with_ground(converter_from_view(t, &snapshot.view), map_ground(&map_))
	defer view_converter_destroy(&projection)
	for row in 0 ..< 8 {
		pixel := sc(256.0, 5.0 * f64(row))
		expected := map_location(t, &map_, &pixel, .Unwrapped)
		actual := converter_location(t, &projection, &pixel, .Unwrapped)
		assert_same_place(t, expected, actual, 1e-9)
		assert_same_place(t, on_plane(view, &pixel, -1000.0), actual, 1e-9)
	}
}

// Without terrain, the map and its projections convert on the flat map,
// to the bit, at any pitch, bearing, focus, center altitude and copy of
// the world.
@(test)
map__tests__terrain_conversions__without_terrain_conversions_are_unchanged :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	cameras := [5]Camera_Options {
		{},
		{pitch = 45.0, bearing = 30.0},
		{pitch = 60.0, bearing = -120.0, focus = Focus{0.4, 0.7}},
		{pitch = 30.0, center_altitude = 1200.0},
		{center = ll(-10.0, 179.9), pitch = 20.0},
	}
	for camera in cameras {
		map_ := map_over(FLAT_STYLE, nil, true, camera, &run_loop)
		defer map_destroy(&map_)
		ground := map_ground(&map_)
		defer elevation_release(ground)
		testing.expect(t, ground == nil)
		view := &map_.transform.state.view
		from_map := view_converter_make(&map_)
		defer view_converter_destroy(&from_map)
		lower := lower_half()
		pixels: [len(lower) + 2]Screen_Coordinate
		copy(pixels[:], lower[:])
		pixels[len(lower)] = {0.0, 0.0}
		pixels[len(lower) + 1] = {500.0, 120.0}
		for &pixel in pixels {
			for wrap_mode in ([2]mln_style.Wrap_Mode{.Wrapped, .Unwrapped}) {
				expected, err := view_screen_coordinate_to_lat_lng(view, &pixel, wrap_mode)
				testing.expect(t, err == nil)
				testing.expectf(t, expected == map_location(t, &map_, &pixel, wrap_mode), "%v", camera)
				testing.expectf(t, expected == converter_location(t, &from_map, &pixel, wrap_mode), "%v", camera)
				location := mln_style.lat_lng_wrapped(expected)
				near := view_lat_lng_near_center(view, &location)
				drawn := view_lat_lng_to_screen_coordinate_at(view, &near, 0.0)
				testing.expectf(t, drawn == map_pixel_for_lat_lng(&map_, &location).point, "%v", camera)
				testing.expectf(t, drawn == view_converter_pixel_for_lat_lng(&from_map, &location).point, "%v", camera)
			}
		}
	}
}

// A globe's view converts on the ground it is given, as on Mercator: a
// pixel meets the ground 1000 m up, away from where the sea-level sphere
// meets its line of sight, and that location converts back to the pixel.
@(test)
map__tests__terrain_conversions__a_globe_view_converts_on_its_ground :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	globe_style := `{"version": 8, "center": [10, 20], "zoom": 3, "sources": {}, "layers": [],
        "projection": {"type": "globe"}}`
	camera := pitched(30.0)
	camera.zoom = 3.0
	map_ := map_over(globe_style, nil, true, camera, &run_loop)
	defer map_destroy(&map_)
	snapshot := map_snapshot(&map_)
	defer map_snapshot_destroy(&snapshot)
	testing.expect(t, snapshot.globe_rendering)

	flat_globe := converter_from_view(t, &snapshot.view)
	defer view_converter_destroy(&flat_globe)
	raised_globe := view_converter_with_ground(converter_from_view(t, &snapshot.view), flat(1000.0, 1000.0))
	defer view_converter_destroy(&raised_globe)
	pixels := lower_half()
	for &pixel in pixels {
		on_ground := converter_location(t, &raised_globe, &pixel, .Unwrapped)
		at_sea_level := converter_location(t, &flat_globe, &pixel, .Unwrapped)
		moved := libc.hypot(on_ground.lat - at_sea_level.lat, on_ground.lon - at_sea_level.lon)
		testing.expectf(t, moved > 1e-4, "%v meets the ground %v degrees from sea level", pixel, moved)
		assert_same_pixel(t, pixel, view_converter_pixel_for_lat_lng(&raised_globe, &on_ground).point, 0.01)
	}
}

// On the globe, the polar caps past the Mercator range draw at sea level,
// whatever the ground: a pixel on the northern cap converts to where the
// sea-level sphere meets its line of sight, and back, though the ground
// around stands 1000 m high and the center with it.
@(test)
map__tests__terrain_conversions__a_pixel_on_a_polar_cap_converts_on_sea_level :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_ignored(
		t,
		"the globe's ground_under doesn't meet the polar caps where the ground's heights leave out sea level",
	) {
		return
	}
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	globe_style := `{"version": 8, "center": [10, 80], "zoom": 2, "sources": {}, "layers": [],
        "projection": {"type": "globe"}}`
	camera := pitched(0.0)
	camera.center = ll(80.0, 10.0)
	camera.zoom = 2.0
	map_ := map_over(globe_style, nil, false, camera, &run_loop)
	defer map_destroy(&map_)
	map_jump_to(&map_, &Camera_Options{center_altitude = 1000.0})
	snapshot := map_snapshot(&map_)
	defer map_snapshot_destroy(&snapshot)
	testing.expect(t, snapshot.globe_rendering)
	flat_globe := converter_from_view(t, &snapshot.view)
	defer view_converter_destroy(&flat_globe)
	raised_globe := view_converter_with_ground(converter_from_view(t, &snapshot.view), flat(1000.0, 1000.0))
	defer view_converter_destroy(&raised_globe)

	on_the_cap := 0
	for row in 0 ..< 16 {
		for column in 0 ..< 16 {
			pixel := sc(16.0 + 32.0 * f64(column), 16.0 + 32.0 * f64(row))
			sea_level, err := view_converter_lat_lng_for_pixel(&flat_globe, &pixel, .Unwrapped)
			if err != nil {
				continue
			}
			if sea_level.lat < mln_style.LATITUDE_MAX + 0.5 ||
			   view_converter_is_location_occluded(&flat_globe, &sea_level) {
				continue
			}
			on_the_cap += 1
			location := converter_location(t, &raised_globe, &pixel, .Unwrapped)
			assert_same_place(t, sea_level, location, 1e-9)
			assert_same_pixel(t, pixel, view_converter_pixel_for_lat_lng(&raised_globe, &location).point, 0.01)
		}
	}
	testing.expectf(t, on_the_cap > 4, "%v pixels on the cap", on_the_cap)
}

// Bounds 0.1° on a side north east of the center.
bounds :: proc() -> mln_style.Lat_Lng_Bounds {
	return mln_style.lat_lng_bounds_hull(ll(20.02, 10.03), ll(20.12, 10.13))
}

set_padding :: proc(self: ^Map, padding: Edge_Insets) {
	map_set_viewport_options(self, &Viewport_Options{padding = padding})
}

// Over terrain, a fit doesn't depend on the altitude the camera stands at:
// from a camera on ground 2000 m high, it is the fit from one at sea level,
// at any bearing and pitch. Once a camera that looks straight down moves
// there and stands on that ground, the bounds' corners, as high as the
// center, touch the viewport's padding and stay inside it; and the bounds
// the camera shows fit back to it.
@(test)
map__tests__terrain_conversions__a_fit_over_terrain_shows_the_locations_as_high_as_the_center_inside_the_padding :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	padding := Edge_Insets {
		top    = 40.0,
		left   = 30.0,
		bottom = 20.0,
		right  = 10.0,
	}
	high := flat(2000.0, 2000.0)
	defer elevation_release(high)
	Case :: struct {
		from:           f64,
		bearing, pitch: Maybe(f64),
	}
	for c in ([4]Case{{0.0, nil, nil}, {40.0, 30.0, 0.0}, {40.0, nil, nil}, {0.0, -20.0, 50.0}}) {
		what := fmt.tprintf("from pitch %v, bearing %v, pitch %v", c.from, c.bearing, c.pitch)
		map_ := map_over(STYLE, high, true, pitched(c.from), &run_loop)
		defer map_destroy(&map_)
		set_padding(&map_, padding)
		testing.expect_value(t, view_center_altitude(&map_.transform.state.view), 2000.0)
		sea := flat(0.0, 0.0)
		defer elevation_release(sea)
		at_sea_level := map_over(STYLE, sea, true, pitched(c.from), &run_loop)
		defer map_destroy(&at_sea_level)
		set_padding(&at_sea_level, padding)
		options := Camera_Fit_Options {
			bearing = c.bearing,
			pitch   = c.pitch,
		}
		fit := fit_of(t, &map_, bounds(), options)
		expected := fit_of(t, &at_sea_level, bounds(), options)
		assert_same_fit(t, expected, fit)

		map_jump_to(&map_, &fit)
		view := &map_.transform.state.view
		testing.expectf(t, view_center_altitude(view) == 2000.0, "%s", what)
		// A pitched view's fit is the flat map's estimate.
		if view_pitch(view) != 0.0 {
			continue
		}
		area := bounds()
		corners := [4]mln_style.Lat_Lng {
			mln_style.lat_lng_bounds_northwest(&area),
			area.ne,
			mln_style.lat_lng_bounds_southeast(&area),
			area.sw,
		}
		pixels: [4]Screen_Coordinate
		for &corner, i in corners {
			pixels[i] = map_pixel_for_lat_lng(&map_, &corner).point
		}
		left, top := padding.left, padding.top
		right, bottom := 512.0 - padding.right, 512.0 - padding.bottom
		for pixel in pixels {
			inside :=
				(left - 1e-6 <= pixel.x && pixel.x <= right + 1e-6) &&
				(top - 1e-6 <= pixel.y && pixel.y <= bottom + 1e-6)
			testing.expectf(t, inside, "%s: %v outside the padding", what, pixel)
		}
		touches :: proc(value, edge: f64) -> bool {
			return abs(value - edge) < 1e-6
		}
		touching := 0
		for pixel in pixels {
			if touches(pixel.x, left) || touches(pixel.x, right) || touches(pixel.y, top) || touches(pixel.y, bottom) {
				touching += 1
			}
		}
		testing.expectf(t, touching > 0, "%s: no corner touches the padding: %v", what, pixels)
	}

	map_ := map_over(STYLE, high, true, Camera_Options{}, &run_loop)
	defer map_destroy(&map_)
	camera := transform_state_camera_options(&map_.transform.state)
	shown, err := map_lat_lng_bounds_for_camera(&map_, &camera)
	testing.expect(t, err == nil)
	fit := fit_of(t, &map_, shown, Camera_Fit_Options{})
	assert_same_fit(t, camera, fit)
}
