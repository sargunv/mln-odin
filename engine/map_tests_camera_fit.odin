#+test
#+private file
package mln_engine

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"

// The cameras that fit an area in the map's view: where the focal point
// puts the area, how its margin, maximum zoom and pitch limits frame it,
// and the area that a camera shows.

// Free it with `map_destroy`.
map_ :: proc(run_loop: ^Queue(struct {})) -> Map {
	file_source := stub_file_source_on_queue(run_loop, .Asynchronous)
	options := MAP_OPTIONS_DEFAULT
	options.size = {512, 512}
	return test_map(&file_source.file_source, options)
}

ll :: proc(lat, lon: f64) -> mln_style.Lat_Lng {
	location, err := mln_style.lat_lng_make(lat, lon)
	fmt.assertf(err == nil, "%v, %v is no location", lat, lon)
	return location
}

insets :: proc(top, left, bottom, right: f64) -> Edge_Insets {
	return {top = top, left = left, bottom = bottom, right = right}
}

route :: proc() -> mln_style.Lat_Lng_Bounds {
	return mln_style.lat_lng_bounds_hull(ll(35.0, -125.0), ll(39.0, -115.0))
}

set_padding :: proc(map_: ^Map, padding: Edge_Insets) {
	map_set_viewport_options(map_, &Viewport_Options{padding = padding})
}

MERCATOR :: "mercator"
GLOBE :: "vertical-perspective"

// An error ends the test with its text.
unwrap_none :: proc(t: ^testing.T, err: mln_style.Error, loc := #caller_location) {
	if err != nil {
		testing.fail_now(t, err.message, loc)
	}
}

unwrap_value :: proc(t: ^testing.T, value: $T, err: mln_style.Error, loc := #caller_location) -> T {
	unwrap_none(t, err, loc)
	return value
}

unwrap :: proc {
	unwrap_none,
	unwrap_value,
}

// A box that makes no move ends the test.
camera_for_box :: proc(
	t: ^testing.T,
	converter: ^View_Converter,
	a, b: Screen_Coordinate,
	loc := #caller_location,
) -> (
	center: mln_style.Lat_Lng,
	zoom: f64,
) {
	ok: bool
	center, zoom, ok = view_converter_camera_for_box(converter, a, b)
	if !ok {
		testing.fail_now(t, "the box makes no move", loc)
	}
	return center, zoom
}

map_camera_for_box :: proc(map_: ^Map, a, b: Screen_Coordinate) -> (center: mln_style.Lat_Lng, zoom: f64, ok: bool) {
	converter := map_view_converter(map_)
	defer view_converter_destroy(&converter)
	return view_converter_camera_for_box(&converter, a, b)
}

// The locations of the corners of the box from `a` to `b`, clockwise from `a`.
box_corners :: proc(
	t: ^testing.T,
	converter: ^View_Converter,
	a, b: Screen_Coordinate,
	loc := #caller_location,
) -> (
	corners: [4]mln_style.Lat_Lng,
) {
	pixels := [4]Screen_Coordinate{a, {b.x, a.y}, b, {a.x, b.y}}
	for &pixel, i in pixels {
		corners[i] = unwrap_value(t, view_converter_lat_lng_for_pixel(converter, &pixel, .Unwrapped), loc)
	}
	return corners
}

snapshot_camera :: proc(map_: ^Map) -> Camera {
	snapshot := map_snapshot(map_)
	defer map_snapshot_destroy(&snapshot)
	return snapshot.view.camera
}

snapshot_padding :: proc(map_: ^Map) -> Edge_Insets {
	snapshot := map_snapshot(map_)
	defer map_snapshot_destroy(&snapshot)
	return snapshot.view.viewport.padding
}

// The style of a map in `projection`, in temp memory.
style_in :: proc(projection: string) -> string {
	return strings.concatenate(
		{`{"version":8,"projection":{"type":"`, projection, `"},"sources":{},"layers":[]}`},
		context.temp_allocator,
	)
}

// Where `map_` draws each of `area`, in temp memory.
pixels_of :: proc(map_: ^Map, area: []mln_style.Lat_Lng) -> []Screen_Coordinate {
	pixels := make([]Screen_Coordinate, len(area), context.temp_allocator)
	for &place, i in area {
		pixels[i] = map_pixel_for_lat_lng(map_, &place).point
	}
	return pixels
}

// A map in `projection` whose camera may tilt to 60° and turn freely, with
// a bottom sheet's padding. Free it with `map_destroy`.
map_in :: proc(t: ^testing.T, run_loop: ^Queue(struct {}), projection: string) -> Map {
	map_ := map_(run_loop)
	unwrap(
		t,
		map_set_camera_settings(
			&map_,
			&Camera_Settings_Options{max_pitch = Pitch_Limit(60.0), bearing = Bearing_Limit(Bearing_Limit_Free{})},
		),
	)
	map_load_style_json(&map_, style_in(projection))
	map_process_events(&map_)
	set_padding(&map_, insets(0.0, 0.0, 200.0, 0.0))
	return map_
}

// The corners of `bounds` and the middles of its edges. On the flat map
// its edges draw straight, inside the box of its corners; on the globe, a
// fit keeps these inside its frame.
outline :: proc(bounds: ^mln_style.Lat_Lng_Bounds) -> [8]mln_style.Lat_Lng {
	south, north := bounds.sw.lat, bounds.ne.lat
	west, east := bounds.sw.lon, bounds.ne.lon
	middle_latitude, middle_longitude := support.midpoint(south, north), support.midpoint(west, east)
	return {
		mln_style.lat_lng_bounds_northwest(bounds),
		bounds.ne,
		mln_style.lat_lng_bounds_southeast(bounds),
		bounds.sw,
		ll(north, middle_longitude),
		ll(south, middle_longitude),
		ll(middle_latitude, west),
		ll(middle_latitude, east),
	}
}

// Where `map_` draws its center: its camera's focus of the way across the
// visible area.
focal_point :: proc(map_: ^Map) -> Screen_Coordinate {
	snapshot := map_snapshot(map_)
	defer map_snapshot_destroy(&snapshot)
	padding, focus := snapshot.view.viewport.padding, snapshot.view.camera.focus
	return {
		padding.left + focus.x * (512.0 - padding.left - padding.right),
		padding.top + focus.y * (512.0 - padding.top - padding.bottom),
	}
}

// The middle of the box around `pixels`.
middle :: proc(pixels: []Screen_Coordinate) -> Screen_Coordinate {
	left, right := math.INF_F64, math.NEG_INF_F64
	top, bottom := math.INF_F64, math.NEG_INF_F64
	for pixel in pixels {
		left, right = support.min_num(left, pixel.x), support.max_num(right, pixel.x)
		top, bottom = support.min_num(top, pixel.y), support.max_num(bottom, pixel.y)
	}
	return {support.midpoint(left, right), support.midpoint(top, bottom)}
}

// Asserts that `map_`, moved to `camera`, draws every place of `area` inside
// the visible area less `margin`, and that zoomed in any further it doesn't.
assert_fills_the_frame :: proc(
	t: ^testing.T,
	map_: ^Map,
	camera: ^Camera_Options,
	area: []mln_style.Lat_Lng,
	margin: ^Edge_Insets,
	loc := #caller_location,
) {
	// The frame's sides.
	Frame :: struct {
		left, top, right, bottom: f64,
	}
	outside :: proc(frame: Frame, pixel: Screen_Coordinate) -> f64 {
		most := math.NEG_INF_F64
		for side in ([4]f64{frame.left - pixel.x, pixel.x - frame.right, frame.top - pixel.y, pixel.y - frame.bottom}) {
			most = support.max_num(most, side)
		}
		return most
	}

	padding := snapshot_padding(map_)
	frame := Frame {
		left   = padding.left + margin.left,
		top    = padding.top + margin.top,
		right  = 512.0 - padding.right - margin.right,
		bottom = 512.0 - padding.bottom - margin.bottom,
	}
	closer_camera := camera^
	if zoom, ok := camera.zoom.?; ok {
		closer_camera.zoom = zoom + 1e-4
	}
	map_jump_to(map_, &closer_camera)
	closer := pixels_of(map_, area)
	any_outside := false
	for pixel in closer {
		any_outside ||= outside(frame, pixel) > 1e-6
	}
	testing.expectf(t, any_outside, "%v inside %v", closer, frame, loc = loc)
	map_jump_to(map_, camera)
	pixels := pixels_of(map_, area)
	all_inside := true
	for pixel in pixels {
		all_inside &&= outside(frame, pixel) <= 1e-6
	}
	testing.expectf(t, all_inside, "%v outside %v", pixels, frame, loc = loc)
}

// Asserts that `map_` draws the middle of the box around `area` at its focal
// point.
assert_centered :: proc(
	t: ^testing.T,
	map_: ^Map,
	area: []mln_style.Lat_Lng,
	epsilon := f64(1e-6),
	loc := #caller_location,
) {
	center, focal := middle(pixels_of(map_, area)), focal_point(map_)
	testkit.expect_abs_diff_eq(t, center.x, focal.x, epsilon = epsilon, loc = loc)
	testkit.expect_abs_diff_eq(t, center.y, focal.y, epsilon = epsilon, loc = loc)
}

// Asserts that `map_`, moved to `camera`, fills the visible area less
// `margin` with `bounds` (`assert_fills_the_frame`) around the middle a
// fit gives it: on the flat map, the middle of the box around where it
// draws, at the focal point (`assert_centered`), and on the globe its
// center, which the camera looks at.
assert_framed :: proc(
	t: ^testing.T,
	map_: ^Map,
	camera: ^Camera_Options,
	bounds: ^mln_style.Lat_Lng_Bounds,
	margin: ^Edge_Insets,
	loc := #caller_location,
) {
	places := outline(bounds)
	assert_fills_the_frame(t, map_, camera, places[:], margin, loc)
	if view_is_globe(&map_.transform.state.view) {
		center, bounds_center := camera.center.?, mln_style.lat_lng_bounds_center(bounds)
		testkit.expect_abs_diff_eq(t, center.lat, bounds_center.lat, epsilon = 1e-9, loc = loc)
		testkit.expect_abs_diff_eq(t, center.lon, bounds_center.lon, epsilon = 1e-9, loc = loc)
		return
	}
	assert_centered(t, map_, places[:], loc = loc)
}

// The fitted camera has the focus of the options, or else the map's, and
// draws the area's middle at its focal point, with the area in the visible
// area left by a bottom sheet's padding and the margin, off the frame's
// middle when the focus or the margin is, on the flat map, tilted and
// turned, and on the globe.
a_fit_puts_the_area_s_middle_at_the_focal_point_inside_the_visible_area_and_margin :: proc(
	t: ^testing.T,
	projection: string,
	map_focus: Focus,
	focus: Maybe(Focus),
	margin: Edge_Insets,
	bearing: f64,
	pitch: f64,
) {
	margin := margin
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_in(t, &run_loop, projection)
	defer map_destroy(&map_)
	map_jump_to(&map_, &Camera_Options{focus = map_focus})

	options := Camera_Fit_Options {
		margin  = margin,
		focus   = focus,
		bearing = bearing,
		pitch   = pitch,
	}
	area := route()
	camera := unwrap(t, map_camera_for_lat_lng_bounds(&map_, &area, &options))
	testing.expect_value(t, camera.focus, Maybe(Focus)(focus.? or_else map_focus))
	testkit.expect_abs_diff_eq(t, camera.bearing.?, bearing, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, camera.pitch.?, pitch, epsilon = 1e-9)
	assert_framed(t, &map_, &camera, &area, &margin)
}

@(test)
map__tests__camera_fit__a_fit_puts_the_area_s_middle_at_the_focal_point_inside_the_visible_area_and_margin__case_1_the_map_s_focus :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_fit_puts_the_area_s_middle_at_the_focal_point_inside_the_visible_area_and_margin(
		t,
		MERCATOR,
		FOCUS_DEFAULT,
		nil,
		insets(20.0, 20.0, 20.0, 20.0),
		0.0,
		0.0,
	)
}

@(test)
map__tests__camera_fit__a_fit_puts_the_area_s_middle_at_the_focal_point_inside_the_visible_area_and_margin__case_2_an_uneven_margin :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_fit_puts_the_area_s_middle_at_the_focal_point_inside_the_visible_area_and_margin(
		t,
		MERCATOR,
		FOCUS_DEFAULT,
		nil,
		insets(0.0, 80.0, 30.0, 10.0),
		0.0,
		0.0,
	)
}

@(test)
map__tests__camera_fit__a_fit_puts_the_area_s_middle_at_the_focal_point_inside_the_visible_area_and_margin__case_3_the_map_s_focus_off_center :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_fit_puts_the_area_s_middle_at_the_focal_point_inside_the_visible_area_and_margin(
		t,
		MERCATOR,
		Focus{0.25, 0.5},
		nil,
		insets(20.0, 20.0, 20.0, 20.0),
		0.0,
		0.0,
	)
}

@(test)
map__tests__camera_fit__a_fit_puts_the_area_s_middle_at_the_focal_point_inside_the_visible_area_and_margin__case_4_the_options_focus :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_fit_puts_the_area_s_middle_at_the_focal_point_inside_the_visible_area_and_margin(
		t,
		MERCATOR,
		FOCUS_DEFAULT,
		Focus{0.5, 0.75},
		insets(10.0, 0.0, 0.0, 0.0),
		0.0,
		0.0,
	)
}

@(test)
map__tests__camera_fit__a_fit_puts_the_area_s_middle_at_the_focal_point_inside_the_visible_area_and_margin__case_5_tilted_and_turned :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_fit_puts_the_area_s_middle_at_the_focal_point_inside_the_visible_area_and_margin(
		t,
		MERCATOR,
		FOCUS_DEFAULT,
		Focus{0.4, 0.7},
		insets(0.0, 30.0, 10.0, 0.0),
		30.0,
		50.0,
	)
}

@(test)
map__tests__camera_fit__a_fit_puts_the_area_s_middle_at_the_focal_point_inside_the_visible_area_and_margin__case_6_on_the_globe :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_fit_puts_the_area_s_middle_at_the_focal_point_inside_the_visible_area_and_margin(
		t,
		GLOBE,
		FOCUS_DEFAULT,
		Focus{0.4, 0.7},
		insets(0.0, 30.0, 10.0, 0.0),
		30.0,
		0.0,
	)
}

@(test)
map__tests__camera_fit__a_fit_puts_the_area_s_middle_at_the_focal_point_inside_the_visible_area_and_margin__case_7_tilted_on_the_globe :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_fit_puts_the_area_s_middle_at_the_focal_point_inside_the_visible_area_and_margin(
		t,
		GLOBE,
		FOCUS_DEFAULT,
		Focus{0.5, 0.6},
		insets(20.0, 20.0, 20.0, 20.0),
		-20.0,
		40.0,
	)
}

// A town deeper than it is wide: 2 km from south to north and 530 m across.
town :: proc() -> mln_style.Lat_Lng_Bounds {
	return mln_style.lat_lng_bounds_hull(ll(47.0, 8.0), ll(47.018, 8.007))
}

// A tilted camera draws the nearer half of an area larger. Its fit still
// draws the middle of the box around the area at the focal point and fills
// the frame, whether the frame's top and bottom or its sides stop the area,
// and whichever way the camera is turned.
a_tilted_fit_centers_the_area_s_picture_and_fills_the_frame :: proc(
	t: ^testing.T,
	area: mln_style.Lat_Lng_Bounds,
	bearing: f64,
	pitch: f64,
) {
	area := area
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_in(t, &run_loop, MERCATOR)
	defer map_destroy(&map_)

	options := Camera_Fit_Options {
		bearing = bearing,
		pitch   = pitch,
	}
	camera := unwrap(t, map_camera_for_lat_lng_bounds(&map_, &area, &options))
	testkit.expect_abs_diff_eq(t, camera.pitch.?, pitch, epsilon = 1e-9)
	assert_framed(t, &map_, &camera, &area, &Edge_Insets{})
}

@(test)
map__tests__camera_fit__a_tilted_fit_centers_the_area_s_picture_and_fills_the_frame__case_1_deeper_than_the_frame :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_tilted_fit_centers_the_area_s_picture_and_fills_the_frame(t, town(), 0.0, 60.0)
}

@(test)
map__tests__camera_fit__a_tilted_fit_centers_the_area_s_picture_and_fills_the_frame__case_2_less_tilted :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_tilted_fit_centers_the_area_s_picture_and_fills_the_frame(t, town(), 0.0, 45.0)
}

@(test)
map__tests__camera_fit__a_tilted_fit_centers_the_area_s_picture_and_fills_the_frame__case_3_wider_than_the_frame :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_tilted_fit_centers_the_area_s_picture_and_fills_the_frame(
		t,
		mln_style.lat_lng_bounds_hull(ll(47.0, 8.0), ll(47.006, 8.03)),
		0.0,
		60.0,
	)
}

@(test)
map__tests__camera_fit__a_tilted_fit_centers_the_area_s_picture_and_fills_the_frame__case_4_turned :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_tilted_fit_centers_the_area_s_picture_and_fills_the_frame(
		t,
		mln_style.lat_lng_bounds_hull(ll(47.0, 8.0), ll(47.01, 8.0147)),
		30.0,
		50.0,
	)
}

// A fit centers the picture along the screen's axes, also where the
// nearer half of the area isn't the lower one: with the camera rolled, and
// with north to a side of the screen or down it.
a_tilted_fit_centers_the_picture_of_a_rolled_or_reoriented_view :: proc(
	t: ^testing.T,
	roll: f64,
	north: North_Orientation,
) {
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_in(t, &run_loop, MERCATOR)
	defer map_destroy(&map_)
	map_set_viewport_options(&map_, &Viewport_Options{north_orientation = north})
	map_jump_to(&map_, &Camera_Options{roll = roll})

	area := town()
	camera := unwrap(t, map_camera_for_lat_lng_bounds(&map_, &area, &Camera_Fit_Options{bearing = 20.0, pitch = 60.0}))
	assert_framed(t, &map_, &camera, &area, &Edge_Insets{})
}

@(test)
map__tests__camera_fit__a_tilted_fit_centers_the_picture_of_a_rolled_or_reoriented_view__case_1_rolled :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_tilted_fit_centers_the_picture_of_a_rolled_or_reoriented_view(t, 25.0, .Upwards)
}

@(test)
map__tests__camera_fit__a_tilted_fit_centers_the_picture_of_a_rolled_or_reoriented_view__case_2_rolled_past_a_quarter_turn :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_tilted_fit_centers_the_picture_of_a_rolled_or_reoriented_view(t, -110.0, .Upwards)
}

@(test)
map__tests__camera_fit__a_tilted_fit_centers_the_picture_of_a_rolled_or_reoriented_view__case_3_north_to_the_right :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_tilted_fit_centers_the_picture_of_a_rolled_or_reoriented_view(t, 0.0, .Rightwards)
}

@(test)
map__tests__camera_fit__a_tilted_fit_centers_the_picture_of_a_rolled_or_reoriented_view__case_4_north_down :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_tilted_fit_centers_the_picture_of_a_rolled_or_reoriented_view(t, 0.0, .Downwards)
}

// A tilted fit that the maximum zoom stops short of filling the frame
// still draws the middle of the area's picture at the focal point, at that
// zoom, rolled too.
a_tilted_fit_stopped_by_the_maximum_zoom_centers_the_area_s_picture :: proc(t: ^testing.T, roll: f64) {
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_in(t, &run_loop, MERCATOR)
	defer map_destroy(&map_)
	map_jump_to(&map_, &Camera_Options{roll = roll})

	area := town()
	options := Camera_Fit_Options {
		pitch    = 60.0,
		max_zoom = 13.0,
	}
	camera := unwrap(t, map_camera_for_lat_lng_bounds(&map_, &area, &options))
	testing.expect_value(t, camera.zoom, Maybe(f64)(13.0))
	map_jump_to(&map_, &camera)
	places := outline(&area)
	assert_centered(t, &map_, places[:])
}

@(test)
map__tests__camera_fit__a_tilted_fit_stopped_by_the_maximum_zoom_centers_the_area_s_picture__case_1_upright :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_tilted_fit_stopped_by_the_maximum_zoom_centers_the_area_s_picture(t, 0.0)
}

@(test)
map__tests__camera_fit__a_tilted_fit_stopped_by_the_maximum_zoom_centers_the_area_s_picture__case_2_rolled :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_tilted_fit_stopped_by_the_maximum_zoom_centers_the_area_s_picture(t, 25.0)
}

// A fit with a center, as a navigation camera follows its location with
// the route ahead in view, draws that location at the focal point and the
// area around it inside the visible area less the margin, at the highest
// zoom that keeps it there, on the flat map, tilted and turned, on the
// globe, and with the focal point on the frame's edge and the area ahead.
a_fit_with_a_center_draws_it_at_the_focal_point_with_the_area_inside :: proc(
	t: ^testing.T,
	projection: string,
	focus: Focus,
	margin: Edge_Insets,
	bearing: f64,
	pitch: f64,
	center: mln_style.Lat_Lng,
) {
	margin, center := margin, center
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_in(t, &run_loop, projection)
	defer map_destroy(&map_)
	fit := Camera_Fit_Options {
		margin  = margin,
		focus   = focus,
		center  = center,
		bearing = bearing,
		pitch   = pitch,
	}

	bounds := route()
	area := Camera_Fit_Area(bounds)
	_ = unwrap(t, map_fit_camera(&map_, &area, &Camera_Fit_Update{fit = fit}))
	camera := snapshot_camera(&map_)
	testing.expect_value(t, camera.focus, focus)
	testkit.expect_abs_diff_eq(t, camera.center.lat, center.lat, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, camera.center.lon, center.lon, epsilon = 1e-9)
	pixel, focal := map_pixel_for_lat_lng(&map_, &center).point, focal_point(&map_)
	testkit.expect_abs_diff_eq(t, pixel.x, focal.x, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, pixel.y, focal.y, epsilon = 1e-6)
	fitted := camera_options_from_camera(camera)
	places := outline(&bounds)
	assert_fills_the_frame(t, &map_, &fitted, places[:], &margin)
}

@(test)
map__tests__camera_fit__a_fit_with_a_center_draws_it_at_the_focal_point_with_the_area_inside__case_1_flat :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_fit_with_a_center_draws_it_at_the_focal_point_with_the_area_inside(
		t,
		MERCATOR,
		FOCUS_DEFAULT,
		Edge_Insets{},
		0.0,
		0.0,
		ll(35.5, -124.0),
	)
}

@(test)
map__tests__camera_fit__a_fit_with_a_center_draws_it_at_the_focal_point_with_the_area_inside__case_2_low_in_the_margin :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_fit_with_a_center_draws_it_at_the_focal_point_with_the_area_inside(
		t,
		MERCATOR,
		Focus{0.5, 0.75},
		insets(40.0, 10.0, 0.0, 10.0),
		0.0,
		0.0,
		ll(35.5, -124.0),
	)
}

@(test)
map__tests__camera_fit__a_fit_with_a_center_draws_it_at_the_focal_point_with_the_area_inside__case_3_following :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_fit_with_a_center_draws_it_at_the_focal_point_with_the_area_inside(
		t,
		MERCATOR,
		Focus{0.5, 0.75},
		insets(40.0, 10.0, 0.0, 10.0),
		30.0,
		50.0,
		ll(35.5, -124.0),
	)
}

@(test)
map__tests__camera_fit__a_fit_with_a_center_draws_it_at_the_focal_point_with_the_area_inside__case_4_on_the_globe :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_fit_with_a_center_draws_it_at_the_focal_point_with_the_area_inside(
		t,
		GLOBE,
		Focus{0.5, 0.75},
		insets(40.0, 10.0, 0.0, 10.0),
		30.0,
		0.0,
		ll(35.5, -124.0),
	)
}

@(test)
map__tests__camera_fit__a_fit_with_a_center_draws_it_at_the_focal_point_with_the_area_inside__case_5_following_on_the_globe :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_fit_with_a_center_draws_it_at_the_focal_point_with_the_area_inside(
		t,
		GLOBE,
		Focus{0.5, 0.75},
		insets(40.0, 10.0, 0.0, 10.0),
		-20.0,
		40.0,
		ll(35.5, -124.0),
	)
}

@(test)
map__tests__camera_fit__a_fit_with_a_center_draws_it_at_the_focal_point_with_the_area_inside__case_6_on_the_frame_s_edge :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_fit_with_a_center_draws_it_at_the_focal_point_with_the_area_inside(
		t,
		MERCATOR,
		Focus{0.5, 1.0},
		insets(40.0, 10.0, 0.0, 10.0),
		0.0,
		40.0,
		ll(34.0, -120.0),
	)
}

// An empty area, a focus or a margin that isn't valid, and a margin that
// leaves no frame or the focal point outside it, with a center or without,
// fit no camera, and a fit of them leaves the camera where it is.
@(test)
map__tests__camera_fit__a_fit_of_no_area_or_into_no_room_fails :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		area:    Camera_Fit_Area,
		options: Camera_Fit_Options,
	}

	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(&run_loop)
	defer map_destroy(&map_)
	set_padding(&map_, insets(0.0, 256.0, 0.0, 0.0))
	crowded := Camera_Fit_Options {
		margin = insets(0.0, 0.0, 0.0, 256.0),
	}
	crowded_around := crowded
	crowded_around.center = ll(37.0, -120.0)
	past_the_margin := Camera_Fit_Options {
		focus  = Focus{0.1, 0.5},
		margin = insets(0.0, 30.0, 0.0, 0.0),
	}
	past_the_margin_around := past_the_margin
	past_the_margin_around.center = ll(37.0, -120.0)
	outside := Camera_Fit_Options {
		focus = Focus{0.5, 1.5},
	}
	no_margin := Camera_Fit_Options {
		margin = insets(math.nan_f64(), 0.0, 0.0, 0.0),
	}
	no_coordinates: [dynamic]mln_style.Lat_Lng
	empty_geometry := Camera_Fit_Area_Geometry{geo_types.Geometry(f64)(geo_types.Geometry_Collection(f64){})}
	before := snapshot_camera(&map_)
	cases := [8]Case {
		{route(), crowded},
		{route(), crowded_around},
		{route(), past_the_margin},
		{route(), past_the_margin_around},
		{route(), outside},
		{route(), no_margin},
		{no_coordinates, {}},
		{empty_geometry, {}},
	}
	for &case_ in cases {
		what := fmt.tprintf("%v %v", case_.area, case_.options)
		_, err := map_camera_for(&map_, &case_.area, &case_.options)
		testing.expectf(t, err != nil && err.kind == .Invalid_Argument, "%s", what)
		_, fit_err := map_fit_camera(&map_, &case_.area, &Camera_Fit_Update{fit = case_.options})
		testing.expectf(t, fit_err != nil && fit_err.kind == .Invalid_Argument, "%s", what)
		testing.expectf(t, snapshot_camera(&map_) == before, "%s", what)
	}
}

// A fit without a focus leaves the running changes of the focus alone,
// also one that goes with an anchored zoom, whose center the fit takes.
a_fit_without_a_focus_leaves_a_running_change_of_the_focus_running :: proc(
	t: ^testing.T,
	anchor: Maybe(Screen_Coordinate),
) {
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(&run_loop)
	defer map_destroy(&map_)
	focus := Focus{0.5, 0.75}
	zoom: Maybe(f64)
	if anchor != nil {
		zoom = 4.0
	}
	camera := Camera_Options {
		focus  = focus,
		zoom   = zoom,
		anchor = anchor,
	}
	animation := Animation_Options {
		duration = 60 * time.Second,
	}
	sliding := map_update_camera(&map_, &Camera_Update{mode = .Ease, camera = camera, animation = animation})

	area := Camera_Fit_Area(slice.clone_to_dynamic([]mln_style.Lat_Lng{ll(37.0, -120.0), ll(38.0, -119.0)}))
	defer camera_fit_area_destroy(&area)
	_ = unwrap(t, map_fit_camera(&map_, &area, &Camera_Fit_Update{}))
	for end in map_drain_command_ends(&map_) {
		testing.expect(t, end.command != sliding)
	}
	map_cancel_transitions(&map_)
	ended := false
	for end in map_drain_command_ends(&map_) {
		ended ||= end.command == sliding
	}
	testing.expect(t, ended)
}

@(test)
map__tests__camera_fit__a_fit_without_a_focus_leaves_a_running_change_of_the_focus_running__case_1_an_ease :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_fit_without_a_focus_leaves_a_running_change_of_the_focus_running(t, nil)
}

@(test)
map__tests__camera_fit__a_fit_without_a_focus_leaves_a_running_change_of_the_focus_running__case_2_an_anchored_zoom :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_fit_without_a_focus_leaves_a_running_change_of_the_focus_running(t, Screen_Coordinate{10.0, 10.0})
}

// The fitted camera sets every field that decides what it shows, so that
// moving to it later shows the same view.
@(test)
map__tests__camera_fit__a_fit_sets_the_focus_bearing_and_pitch_it_fits_at :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(&run_loop)
	defer map_destroy(&map_)
	unwrap(
		t,
		map_set_camera_settings(
			&map_,
			&Camera_Settings_Options{max_pitch = Pitch_Limit(60.0), bearing = Bearing_Limit(Bearing_Limit_Free{})},
		),
	)
	focus := Focus{0.4, 0.7}
	map_jump_to(&map_, &Camera_Options{focus = focus, bearing = 30.0, pitch = 10.0})

	area := route()
	camera := unwrap(t, map_camera_for_lat_lng_bounds(&map_, &area, &Camera_Fit_Options{}))
	testkit.expect_abs_diff_eq(t, camera.bearing.?, 30.0, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, camera.pitch.?, 10.0, epsilon = 1e-9)
	testing.expect_value(t, camera.focus, Maybe(Focus)(focus))
}

// One point has no extent to fill the view with, so its fit stops at the
// maximum zoom of the options, or else of the map, also with the point as
// its center.
a_fit_of_one_point_stops_at_the_maximum_zoom :: proc(t: ^testing.T, center: Maybe(mln_style.Lat_Lng), pitch: f64) {
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(&run_loop)
	defer map_destroy(&map_)
	point := [1]mln_style.Lat_Lng{ll(37.0, -120.0)}
	fit := Camera_Fit_Options {
		center = center,
		pitch  = pitch,
	}

	unbounded := unwrap(t, map_camera_for_lat_lngs(&map_, point[:], &fit))
	max_zoom := map_.transform.state.limits.max_zoom
	testing.expect_value(t, unbounded.zoom, Maybe(f64)(max_zoom))

	options := fit
	options.max_zoom = 15.0
	capped := unwrap(t, map_camera_for_lat_lngs(&map_, point[:], &options))
	testing.expect_value(t, capped.zoom, Maybe(f64)(15.0))
	fitted := capped.center.?
	testkit.expect_abs_diff_eq(t, fitted.lat, 37.0, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, fitted.lon, -120.0, epsilon = 1e-9)

	// The map's limits still apply.
	below := fit
	below.max_zoom = -5.0
	lowest := unwrap(t, map_camera_for_lat_lngs(&map_, point[:], &below))
	testing.expect_value(t, lowest.zoom.?, transform_state_min_zoom(&map_.transform.state))
}

@(test)
map__tests__camera_fit__a_fit_of_one_point_stops_at_the_maximum_zoom__case_1_its_middle :: proc(t: ^testing.T) {
	testkit.begin(t)
	a_fit_of_one_point_stops_at_the_maximum_zoom(t, nil, 0.0)
}

@(test)
map__tests__camera_fit__a_fit_of_one_point_stops_at_the_maximum_zoom__case_2_its_middle_tilted :: proc(t: ^testing.T) {
	testkit.begin(t)
	a_fit_of_one_point_stops_at_the_maximum_zoom(t, nil, 50.0)
}

@(test)
map__tests__camera_fit__a_fit_of_one_point_stops_at_the_maximum_zoom__case_3_a_center_on_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	a_fit_of_one_point_stops_at_the_maximum_zoom(t, ll(37.0, -120.0), 0.0)
}

// An area that needs a lower zoom than the map's limits allow, whether it
// spans the world, lies far from the fit's center, or reaches past a center
// on the frame's edge, as its own middle is there, gets the lowest zoom
// they do, tilted too.
a_fit_that_needs_a_zoom_below_the_limits_gets_the_lowest :: proc(
	t: ^testing.T,
	area: mln_style.Lat_Lng_Bounds,
	center: Maybe(mln_style.Lat_Lng),
	focus: Focus,
	pitch: f64,
) {
	area := area
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(&run_loop)
	defer map_destroy(&map_)
	unwrap(t, map_set_camera_settings(&map_, &Camera_Settings_Options{min_zoom = 5.0, max_pitch = Pitch_Limit(60.0)}))

	options := Camera_Fit_Options {
		center = center,
		focus  = focus,
		pitch  = pitch,
	}
	camera := unwrap(t, map_camera_for_lat_lng_bounds(&map_, &area, &options))
	testkit.expect_abs_diff_eq(t, camera.zoom.?, 5.0, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, camera.pitch.?, pitch, epsilon = 1e-9)
	if center != nil {
		testing.expect_value(t, camera.center, center)
	}
}

@(test)
map__tests__camera_fit__a_fit_that_needs_a_zoom_below_the_limits_gets_the_lowest__case_1_its_middle :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_fit_that_needs_a_zoom_below_the_limits_gets_the_lowest(
		t,
		mln_style.lat_lng_bounds_hull(ll(-60.0, -170.0), ll(70.0, 170.0)),
		nil,
		FOCUS_DEFAULT,
		0.0,
	)
}

@(test)
map__tests__camera_fit__a_fit_that_needs_a_zoom_below_the_limits_gets_the_lowest__case_2_its_middle_tilted :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_fit_that_needs_a_zoom_below_the_limits_gets_the_lowest(
		t,
		mln_style.lat_lng_bounds_hull(ll(-60.0, -170.0), ll(70.0, 170.0)),
		nil,
		FOCUS_DEFAULT,
		50.0,
	)
}

@(test)
map__tests__camera_fit__a_fit_that_needs_a_zoom_below_the_limits_gets_the_lowest__case_3_its_middle_on_the_frame_s_edge :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_fit_that_needs_a_zoom_below_the_limits_gets_the_lowest(t, route(), nil, Focus{0.0, 0.5}, 0.0)
}

@(test)
map__tests__camera_fit__a_fit_that_needs_a_zoom_below_the_limits_gets_the_lowest__case_4_its_middle_on_the_frame_s_edge_tilted :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_fit_that_needs_a_zoom_below_the_limits_gets_the_lowest(t, route(), nil, Focus{0.0, 0.5}, 50.0)
}

@(test)
map__tests__camera_fit__a_fit_that_needs_a_zoom_below_the_limits_gets_the_lowest__case_5_a_center_far_from_it :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_fit_that_needs_a_zoom_below_the_limits_gets_the_lowest(t, route(), ll(-30.0, 100.0), FOCUS_DEFAULT, 0.0)
}

@(test)
map__tests__camera_fit__a_fit_that_needs_a_zoom_below_the_limits_gets_the_lowest__case_6_past_a_center_on_the_frame_s_edge :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_fit_that_needs_a_zoom_below_the_limits_gets_the_lowest(t, route(), ll(37.0, -120.0), Focus{0.5, 1.0}, 0.0)
}

// A tilted fit frames an area behind the camera, also where the map's
// minimum zoom is above the zoom that would bring the area in front of the
// camera where it stands.
@(test)
map__tests__camera_fit__a_tilted_fit_frames_an_area_behind_the_camera :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_in(t, &run_loop, MERCATOR)
	defer map_destroy(&map_)
	unwrap(t, map_set_camera_settings(&map_, &Camera_Settings_Options{min_zoom = 10.0}))
	map_jump_to(&map_, &Camera_Options{center = ll(45.0, 0.0), zoom = 14.0, pitch = 60.0})
	// A town 150 km south of the center, which at zoom 10 is behind the
	// camera.
	area := mln_style.lat_lng_bounds_hull(ll(43.56, -0.13), ll(43.74, 0.13))

	camera := unwrap(t, map_camera_for_lat_lng_bounds(&map_, &area, &Camera_Fit_Options{}))
	testkit.expect_abs_diff_eq(t, camera.pitch.?, 60.0, epsilon = 1e-9)
	assert_framed(t, &map_, &camera, &area, &Edge_Insets{})
}

// A fit at a pitch outside the map's pitch limits is the fit at the nearest
// limit.
@(test)
map__tests__camera_fit__a_fit_takes_the_pitch_within_the_maps_limits :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		min_, max_, asked, limit: f64,
	}

	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(&run_loop)
	defer map_destroy(&map_)
	area := route()
	for case_ in ([2]Case{{0.0, 0.0, 45.0, 0.0}, {20.0, 60.0, 0.0, 20.0}}) {
		unwrap(
			t,
			map_set_camera_settings(
				&map_,
				&Camera_Settings_Options{min_pitch = case_.min_, max_pitch = Pitch_Limit(case_.max_)},
			),
		)
		camera := unwrap(t, map_camera_for_lat_lng_bounds(&map_, &area, &Camera_Fit_Options{pitch = case_.asked}))
		testing.expect_value(t, camera.pitch, Maybe(f64)(case_.limit))
		at_limit := unwrap(t, map_camera_for_lat_lng_bounds(&map_, &area, &Camera_Fit_Options{pitch = case_.limit}))
		testing.expect_value(t, camera, at_limit)
	}
}

// A geometry fits as its points do, wherever they sit in it, and one with a
// point past the pole fits nowhere.
@(test)
map__tests__camera_fit__a_geometry_fits_as_its_points :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(&run_loop)
	defer map_destroy(&map_)
	points := [3]mln_style.Lat_Lng{ll(40.7, 74.0), ll(15.7, 73.5), ll(30.8, 83.4)}
	line: [3][2]f64
	for point, i in points {
		line[i] = {point.lon, point.lat}
	}
	triangle := geo_types.line_string_from_iter([][2]f64{line[1], line[2], line[1]})
	parts := [3]geo_types.Geometry(f64) {
		geo_types.Point(f64){line[0]},
		geo_types.polygon_make(triangle, nil),
		geo_types.Geometry_Collection(f64){},
	}
	collection := geo_types.Geometry_Collection(f64){slice.clone_to_dynamic(parts[:])}
	geometry := geo_types.Geometry(f64)(collection)
	defer geo_types.geometry_destroy(&geometry)
	options := Camera_Fit_Options {
		bearing = 23.0,
		pitch   = 20.0,
	}
	of_points := unwrap(t, map_camera_for_lat_lngs(&map_, points[:], &options))
	of_geometry := unwrap(t, map_camera_for_geometry(&map_, &geometry, &options))
	testing.expect_value(t, of_geometry, of_points)

	past_the_pole := geo_types.Geometry(f64)(geo_types.multi_point_from_dynamic([][2]f64{{0.0, 0.0}, {0.0, 91.0}}))
	defer geo_types.geometry_destroy(&past_the_pole)
	_, err := map_camera_for_geometry(&map_, &past_the_pole, &options)
	testing.expect(t, err != nil && err.kind == .Invalid_Argument)
}

// The area that a globe's camera shows, near the poles too, and looking
// away from a pole behind the camera with the top of the view in the sky.
@(test)
map__tests__camera_fit__the_globe_gives_the_area_a_camera_shows :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The center's longitude and latitude, the zoom, bearing and pitch, and
	// the west, south, east and north of the area.
	cases := [9][9]f64 {
		{0.0, 0.0, 1.0, 0.0, 0.0, -79.917_960, -79.917_960, 79.917_960, 79.917_960},
		{30.0, 20.0, 1.5, 30.0, 30.0, -56.805_976, -56.895_025, 94.307_727, 73.433_065},
		{0.0, 75.0, 1.0, 0.0, 0.0, -180.0, 32.709_225, 180.0, 90.0},
		{0.0, 75.0, 2.5, 0.0, 0.0, -54.890_623, 64.728_839, 54.890_623, 83.474_994},
		{10.0, 10.0, 3.0, 0.0, 0.0, -25.902_645, -19.587_774, 45.902_645, 36.437_840},
		{170.0, -10.0, 2.0, 45.0, 40.0, 90.751_539, -71.205_726, 267.178_009, 42.321_226},
		{0.0, 80.0, 3.0, 180.0, 75.0, -27.136_825, 69.572_707, 27.136_825, 86.227_340},
		{0.0, 84.5, 5.0, 180.0, 84.0, -9.769_091, 81.424_541, 9.769_091, 85.708_481},
		{0.0, 85.0, 6.0, 180.0, 85.0, -7.124_132, 82.925_903, 7.124_132, 85.578_001},
	}

	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(&run_loop)
	defer map_destroy(&map_)
	unwrap(
		t,
		map_set_camera_settings(
			&map_,
			&Camera_Settings_Options{max_pitch = Pitch_Limit(85.0), bearing = Bearing_Limit(Bearing_Limit_Free{})},
		),
	)
	map_load_style_json(&map_, `{"version":8,"projection":{"type":"vertical-perspective"},"sources":{},"layers":[]}`)
	map_process_events(&map_)
	for case_ in cases {
		lng, lat, zoom, bearing, pitch := case_[0], case_[1], case_[2], case_[3], case_[4]
		west, south, east, north := case_[5], case_[6], case_[7], case_[8]
		camera := Camera_Options {
			center  = ll(lat, lng),
			zoom    = zoom,
			bearing = bearing,
			pitch   = pitch,
		}
		area := unwrap(t, map_lat_lng_bounds_for_camera_unwrapped(&map_, &camera))
		testkit.expect_abs_diff_eq(t, west, area.sw.lon, epsilon = 1e-5)
		testkit.expect_abs_diff_eq(t, south, area.sw.lat, epsilon = 1e-5)
		testkit.expect_abs_diff_eq(t, east, area.ne.lon, epsilon = 1e-5)
		testkit.expect_abs_diff_eq(t, north, area.ne.lat, epsilon = 1e-5)
	}
}

// Box zoom draws the box's middle at the focal point, as large as the
// visible area's edge nearer the focal point allows on each axis, and makes
// no move where the focal point is on the visible area's edge.
@(test)
map__tests__camera_fit__a_box_zoom_fits_the_box_around_the_focal_point :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(&run_loop)
	defer map_destroy(&map_)
	// The visible area runs from x = 112 to 512, so the focal point is 100
	// px from its left edge.
	set_padding(&map_, insets(0.0, 112.0, 0.0, 0.0))
	map_jump_to(&map_, &Camera_Options{center = ll(0.0, 0.0), zoom = 4.0, focus = Focus{0.25, 0.5}})
	a, b := Screen_Coordinate{180.0, 231.0}, Screen_Coordinate{230.0, 281.0}
	_, zoom, moves := map_camera_for_box(&map_, a, b)
	testing.expect(t, moves)
	testkit.expect_abs_diff_eq(t, 6.0, zoom, epsilon = 1e-9)

	map_jump_to(&map_, &Camera_Options{focus = Focus{0.0, 0.5}})
	_, _, still_moves := map_camera_for_box(&map_, a, b)
	testing.expect(t, !still_moves)
}

// Box zoom at extreme tilt ignores boxes drawn entirely in the sky (never
// falling back to the near plane), clips boxes straddling the horizon to
// visible ground, accounts for perspective foreshortening between distant and
// foreground boxes, and respects roll and globe projection.
@(test)
map__tests__camera_fit__camera_for_box_handles_extreme_tilt_sky_and_globe :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Whether `pixel` lies in the 800 by 600 viewport, or a pixel past it.
	in_viewport :: proc(pixel: Screen_Coordinate) -> bool {
		return pixel.x >= -1.0 && pixel.x <= 801.0 && pixel.y >= -1.0 && pixel.y <= 601.0
	}
	GLOBE_STYLE :: `{"version":8,"projection":{"type":"globe"},"sources":{},"layers":[]}`

	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(&run_loop)
	defer map_destroy(&map_)
	unwrap(t, map_resize(&map_, Logical_Extent{size = {800, 600}, scale_factor = 1.0}))
	unwrap(
		t,
		map_set_camera_settings(
			&map_,
			&Camera_Settings_Options{max_pitch = Pitch_Limit(85.0), bearing = Bearing_Limit(Bearing_Limit_Free{})},
		),
	)
	map_jump_to(&map_, &Camera_Options{center = ll(35.0, 139.0), zoom = 12.0, pitch = 85.0})

	// At 85° pitch on 800×600 (`d = 900`), the horizon sits around `y ≈ 221`.
	// A box drawn entirely in the sky produces no move instead of jumping to
	// the near plane behind the view center.
	proj := map_view_converter(&map_)
	defer view_converter_destroy(&proj)
	_, _, sky_moves := view_converter_camera_for_box(&proj, {200.0, 20.0}, {600.0, 150.0})
	testing.expect(t, !sky_moves)

	// A box straddling the horizon clips to visible ground ahead of center
	// (north of 35°) with finite zoom.
	straddle_center, straddle_zoom := camera_for_box(t, &proj, {300.0, 100.0}, {500.0, 320.0})
	testing.expectf(t, straddle_center.lat > 35.0, "center=%v", straddle_center)
	testing.expect(t, !math.is_nan(straddle_zoom) && !math.is_inf(straddle_zoom))

	// Two equal-sized 100×80 screen boxes: foreground covers far less ground
	// than near-horizon, so perspective-aware box zoom zooms deeper on the
	// foreground box and keeps the boxed corners inside the viewport.
	fg_box := [2]Screen_Coordinate{{350.0, 460.0}, {450.0, 540.0}}
	far_box := [2]Screen_Coordinate{{350.0, 240.0}, {450.0, 320.0}}
	fg_center, fg_zoom := camera_for_box(t, &proj, fg_box[0], fg_box[1])
	far_center, far_zoom := camera_for_box(t, &proj, far_box[0], far_box[1])
	testing.expect(t, fg_center.lat < 35.0)
	testing.expect(t, far_center.lat > 35.0)
	testing.expectf(t, fg_zoom > far_zoom + 1.5, "fg_zoom=%v, far_zoom=%v", fg_zoom, far_zoom)

	// Verify the foreground boxed ground corners land inside the viewport after
	// applying the returned camera.
	fg_corners := box_corners(t, &proj, fg_box[0], fg_box[1])
	map_jump_to(&map_, &Camera_Options{center = fg_center, zoom = fg_zoom})
	after := map_view_converter(&map_)
	defer view_converter_destroy(&after)
	for &corner in fg_corners {
		px := view_converter_pixel_for_lat_lng(&after, &corner).point
		testing.expectf(t, in_viewport(px), "corner %v outside viewport", px)
	}

	// Rolled 90° at 85° pitch puts the sky on one side of the viewport.
	map_jump_to(&map_, &Camera_Options{center = ll(35.0, 139.0), zoom = 12.0, pitch = 85.0, roll = 90.0})
	rolled := map_view_converter(&map_)
	defer view_converter_destroy(&rolled)
	left_center, left_zoom, left_moves := view_converter_camera_for_box(&rolled, {10.0, 200.0}, {120.0, 400.0})
	right_center, right_zoom, right_moves := view_converter_camera_for_box(&rolled, {680.0, 200.0}, {790.0, 400.0})
	testing.expectf(
		t,
		!left_moves ~ !right_moves,
		"rolled horizon should reject sky side and accept ground side: %v %v %v, %v %v %v",
		left_moves,
		left_center,
		left_zoom,
		right_moves,
		right_center,
		right_zoom,
	)

	// On the globe, a box in empty space (at whole-planet zoom or above the
	// horizon at city zoom / 85° pitch) produces no move, while a ground box fits.
	map_load_style_json(&map_, GLOBE_STYLE)
	map_process_events(&map_)
	map_jump_to(&map_, &Camera_Options{center = ll(35.0, 139.0), zoom = 1.0, pitch = 0.0, roll = 0.0})
	_, _, space_moves := map_camera_for_box(&map_, {5.0, 5.0}, {60.0, 60.0})
	testing.expect(t, !space_moves)

	map_jump_to(&map_, &Camera_Options{center = ll(35.0, 139.0), zoom = 12.0, pitch = 85.0})
	globe_proj := map_view_converter(&map_)
	defer view_converter_destroy(&globe_proj)
	_, _, globe_sky_moves := view_converter_camera_for_box(&globe_proj, {200.0, 20.0}, {600.0, 140.0})
	testing.expect(t, !globe_sky_moves)
	g_fg_center, g_fg_zoom := camera_for_box(t, &globe_proj, fg_box[0], fg_box[1])
	g_far_center, g_far_zoom := camera_for_box(t, &globe_proj, far_box[0], far_box[1])
	testing.expect(t, g_fg_center.lat < 35.0)
	testing.expect(t, g_far_center.lat > 35.0)
	testing.expectf(t, g_fg_zoom > g_far_zoom + 1.5, "g_fg_zoom=%v, g_far_zoom=%v", g_fg_zoom, g_far_zoom)

	// Non-right-angle roll (45°) at 60° pitch fits every selected corner inside
	// the actual rotated viewport rather than its axis-aligned bounding box.
	map_load_style_json(&map_, `{"version":8,"sources":{},"layers":[]}`)
	map_process_events(&map_)
	map_jump_to(&map_, &Camera_Options{center = ll(35.0, 139.0), zoom = 12.0, pitch = 60.0, roll = 45.0})
	diag_proj := map_view_converter(&map_)
	defer view_converter_destroy(&diag_proj)
	diag_box := [2]Screen_Coordinate{{350.0, 250.0}, {450.0, 350.0}}
	diag_corners := box_corners(t, &diag_proj, diag_box[0], diag_box[1])
	diag_center, diag_zoom := camera_for_box(t, &diag_proj, diag_box[0], diag_box[1])
	map_jump_to(&map_, &Camera_Options{center = diag_center, zoom = diag_zoom})
	after_diag := map_view_converter(&map_)
	defer view_converter_destroy(&after_diag)
	for &corner in diag_corners {
		px := view_converter_pixel_for_lat_lng(&after_diag, &corner).point
		testing.expectf(t, in_viewport(px), "rolled corner %v outside", px)
	}

	// Whole-planet globe disk contained inside a box where all four corners and
	// edge midpoints miss still detects the planet and fits it.
	map_load_style_json(&map_, GLOBE_STYLE)
	map_process_events(&map_)
	map_jump_to(&map_, &Camera_Options{center = ll(0.0, 0.0), zoom = 0.0, pitch = 0.0, roll = 0.0})
	disk_center, disk_zoom, disk_moves := map_camera_for_box(&map_, {300.0, 200.0}, {600.0, 500.0})
	testing.expect(t, disk_moves)
	testing.expectf(t, abs(disk_center.lat) < 5.0 && abs(disk_center.lon) < 5.0, "center=%v", disk_center)
	testing.expectf(t, disk_zoom > 0.5, "disk_zoom=%v", disk_zoom)

	// Regional tilted globe preserves spherical depth so foreground box corners
	// stay inside the viewport after applying the returned camera.
	for roll in ([2]f64{0.0, 45.0}) {
		map_jump_to(&map_, &Camera_Options{center = ll(0.0, 0.0), zoom = 3.0, pitch = 60.0, roll = roll})
		tilted_proj := map_view_converter(&map_)
		defer view_converter_destroy(&tilted_proj)
		box_min, box_max := Screen_Coordinate{300.0, 300.0}, Screen_Coordinate{500.0, 500.0}
		tilted_corners := box_corners(t, &tilted_proj, box_min, box_max)
		tilted_center, tilted_zoom := camera_for_box(t, &tilted_proj, box_min, box_max)
		map_jump_to(&map_, &Camera_Options{center = tilted_center, zoom = tilted_zoom})
		after_tilted := map_view_converter(&map_)
		defer view_converter_destroy(&after_tilted)
		for &corner in tilted_corners {
			px := view_converter_pixel_for_lat_lng(&after_tilted, &corner).point
			testing.expectf(t, in_viewport(px), "roll=%v: tilted globe corner %v outside viewport", roll, px)
		}
	}

	// High-zoom globe (zoom 24) preserves small angular separations cleanly.
	map_jump_to(&map_, &Camera_Options{center = ll(0.0, 0.0), zoom = 24.0, pitch = 0.0, roll = 0.0})
	_, z24_zoom, z24_moves := map_camera_for_box(&map_, {390.0, 290.0}, {410.0, 310.0})
	testing.expect(t, z24_moves)
	testing.expectf(t, z24_zoom > 24.5, "z24_zoom=%v", z24_zoom)
}

// Fitting a wide area clamps pitch and bearing to the dynamic limits at the
// fitted zoom, and still frames the entire area under the clamped orientation.
@(test)
map__tests__camera_fit__camera_fit_clamps_pitch_and_bearing_at_fitted_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Whether `pixel` lies in the 512 by 512 viewport.
	in_viewport :: proc(pixel: Screen_Coordinate) -> bool {
		return pixel.x >= -1e-3 && pixel.x <= 512.0 + 1e-3 && pixel.y >= -1e-3 && pixel.y <= 512.0 + 1e-3
	}

	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(&run_loop)
	defer map_destroy(&map_)
	continent := mln_style.lat_lng_bounds_hull(ll(25.0, -125.0), ll(50.0, -65.0))
	options := Camera_Fit_Options {
		bearing = 45.0,
		pitch   = 55.0,
	}
	camera := unwrap(t, map_camera_for_lat_lng_bounds(&map_, &continent, &options))
	zoom := camera.zoom.?
	testing.expectf(t, zoom < 5.5, "continental fit should land at low zoom, got %v", zoom)
	testkit.expect_abs_diff_eq(t, camera.bearing.?, 0.0, epsilon = 1e-9)
	testing.expectf(
		t,
		camera.pitch.? <= pitch_limit_at(PITCH_LIMIT_DEFAULT, zoom) + 1e-6,
		"pitch %v exceeded ceiling at z=%v",
		camera.pitch,
		zoom,
	)
	assert_framed(t, &map_, &camera, &continent, &Edge_Insets{})

	// A pitched north-south segment whose flattening lowers the fitted zoom
	// still returns a pitch legal at the returned zoom, is a fixed point of
	// fitting at its returned orientation, and isn't clamped further on jump.
	north_south := mln_style.lat_lng_bounds_hull(ll(37.0, -122.0), ll(39.0, -122.0))
	ns_fit := unwrap(t, map_camera_for_lat_lng_bounds(&map_, &north_south, &Camera_Fit_Options{pitch = 58.0}))
	ns_zoom := ns_fit.zoom.?
	testing.expectf(
		t,
		ns_fit.pitch.? <= pitch_limit_at(PITCH_LIMIT_DEFAULT, ns_zoom) + 1e-6,
		"pitch %v exceeded ceiling at z=%v",
		ns_fit.pitch,
		ns_zoom,
	)
	refit := unwrap(
		t,
		map_camera_for_lat_lng_bounds(
			&map_,
			&north_south,
			&Camera_Fit_Options{pitch = ns_fit.pitch, bearing = ns_fit.bearing},
		),
	)
	testkit.expect_abs_diff_eq(t, refit.zoom.?, ns_zoom, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, refit.center.?.lat, ns_fit.center.?.lat, epsilon = 1e-6)
	map_jump_to(&map_, &ns_fit)
	landed := snapshot_camera(&map_)
	testkit.expect_abs_diff_eq(t, landed.pitch, ns_fit.pitch.?, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, landed.zoom, ns_zoom, epsilon = 1e-6)

	// A steep curve where flattening a pitched north-south segment lowers the
	// fitted zoom all the way into the flat band: the returned camera must
	// refit at the clamped orientation so the segment projects inside the view.
	steep_curve := Pitch_Limit_Curve {
		low_zoom   = 7.2,
		high_zoom  = 9.0,
		low_pitch  = 0.0,
		high_pitch = 60.0,
		curve      = mln_style.CUBIC_BEZIER_INTERPOLATOR_EASE_IN_OUT,
	}
	unwrap(t, map_set_camera_settings(&map_, &Camera_Settings_Options{max_pitch = Pitch_Limit(steep_curve)}))
	steep_fit := unwrap(t, map_camera_for_lat_lng_bounds(&map_, &north_south, &Camera_Fit_Options{pitch = 58.0}))
	testkit.expect_abs_diff_eq(t, steep_fit.pitch.?, 0.0, epsilon = 1e-6)
	assert_framed(t, &map_, &steep_fit, &north_south, &Edge_Insets{})
	landed = snapshot_camera(&map_)
	testkit.expect_abs_diff_eq(t, landed.pitch, steep_fit.pitch.?, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, landed.zoom, steep_fit.zoom.?, epsilon = 1e-6)

	// On the globe at a zoom where nonzero pitch is legal, a pitched north-
	// south fit solves containment at the returned nonzero pitch so every
	// corner projects inside the viewport after `map_jump_to`.
	unwrap(t, map_set_camera_settings(&map_, &Camera_Settings_Options{max_pitch = PITCH_LIMIT_DEFAULT}))
	map_load_style_json(&map_, `{"version":8,"projection":{"type":"vertical-perspective"},"sources":{},"layers":[]}`)
	map_process_events(&map_)
	globe_pitched := unwrap(t, map_camera_for_lat_lng_bounds(&map_, &north_south, &Camera_Fit_Options{pitch = 58.0}))
	globe_pitch := globe_pitched.pitch.?
	testing.expectf(t, globe_pitch > 1.0, "expected nonzero clamped pitch on tight globe fit, got %v", globe_pitch)
	map_jump_to(&map_, &globe_pitched)
	landed = snapshot_camera(&map_)
	testkit.expect_abs_diff_eq(t, landed.pitch, globe_pitch, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, landed.zoom, globe_pitched.zoom.?, epsilon = 1e-6)
	ns_corners := [2]mln_style.Lat_Lng{mln_style.lat_lng_bounds_northwest(&north_south), north_south.sw}
	for &corner in ns_corners {
		px := map_pixel_for_lat_lng(&map_, &corner).point
		testing.expectf(t, in_viewport(px), "globe pitched corner %v projected outside viewport: %v", corner, px)
	}

	// On the globe, a wide pitched north-south fit flattens and locks bearing,
	// and projects inside the viewport after `map_jump_to`.
	wide_ns := mln_style.lat_lng_bounds_hull(ll(0.0, -122.0), ll(60.0, -122.0))
	globe_ns := unwrap(
		t,
		map_camera_for_lat_lng_bounds(&map_, &wide_ns, &Camera_Fit_Options{bearing = 45.0, pitch = 58.0}),
	)
	testkit.expect_abs_diff_eq(t, globe_ns.bearing.?, 0.0, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, globe_ns.pitch.?, 0.0, epsilon = 1e-6)
	map_jump_to(&map_, &globe_ns)
	landed = snapshot_camera(&map_)
	testkit.expect_abs_diff_eq(t, landed.bearing, globe_ns.bearing.?, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, landed.pitch, globe_ns.pitch.?, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, landed.zoom, globe_ns.zoom.?, epsilon = 1e-6)
	wide_corners := [2]mln_style.Lat_Lng{mln_style.lat_lng_bounds_northwest(&wide_ns), wide_ns.sw}
	for &corner in wide_corners {
		px := map_pixel_for_lat_lng(&map_, &corner).point
		testing.expectf(t, in_viewport(px), "globe corner %v projected outside viewport: %v", corner, px)
	}
}

@(test)
map__tests__camera_fit__bounds_predict_the_view_across_the_globe_transition :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(&run_loop)
	defer map_destroy(&map_)
	style_err := map_set_style_json(&map_, `{"version":8,"projection":{"type":"globe"},"sources":{},"layers":[]}`)
	testing.expect(t, style_err == nil)
	map_jump_to(&map_, &Camera_Options{center = ll(40.0, 0.0), zoom = 0.0})
	for zoom in ([4]f64{13.0, 2.0, 11.5, 12.0}) {
		destination := Camera_Options {
			zoom = zoom,
		}
		predicted := unwrap(t, map_lat_lng_bounds_for_camera(&map_, &destination))
		map_jump_to(&map_, &destination)
		testkit.expect_abs_diff_eq(t, 40.0, snapshot_camera(&map_).center.lat, epsilon = 1e-9)
		shown := unwrap(t, map_lat_lng_bounds_for_camera(&map_, &Camera_Options{}))
		testing.expect_value(t, shown, predicted)
	}
}

// Where `map_` draws `place`: its pixel, and whether the view draws the
// ground there, in front of the camera, nearer than the far plane, and on
// the globe on the side of the planet the camera sees.
drawn :: proc(map_: ^Map, place: ^mln_style.Lat_Lng) -> (pixel: Screen_Coordinate, is_drawn: bool) {
	view := &map_.transform.state.view
	clip: [4]f64
	pixel, clip = view_lat_lng_to_screen_coordinate_with_clip(view, place)
	return pixel, clip.w > 0.0 && clip.z / clip.w <= 1.0 + 1e-9 && !view_is_location_occluded(view, place)
}

// A map in `projection` whose camera may tilt to 85°. Free it with
// `map_destroy`.
steep_map_in :: proc(t: ^testing.T, run_loop: ^Queue(struct {}), projection: string) -> Map {
	map_ := map_(run_loop)
	unwrap(t, map_set_camera_settings(&map_, &Camera_Settings_Options{max_pitch = Pitch_Limit(85.0)}))
	map_load_style_json(&map_, style_in(projection))
	map_process_events(&map_)
	return map_
}

// A tilted fit with a center low in the view, as a navigation camera
// follows its location, with the horizon inside the frame, puts a place
// far ahead on the horizon, where the view draws it, from any zoom.
a_tilted_fit_keeps_the_area_under_the_horizon :: proc(t: ^testing.T, from: f64) {
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := steep_map_in(t, &run_loop, MERCATOR)
	defer map_destroy(&map_)
	map_jump_to(&map_, &Camera_Options{zoom = from})
	ahead := [1]mln_style.Lat_Lng{ll(1.0, 0.0)}
	options := Camera_Fit_Options {
		center = ll(0.0, 0.0),
		focus  = Focus{0.5, 0.9},
		pitch  = 60.0,
	}

	camera := unwrap(t, map_camera_for_lat_lngs(&map_, ahead[:], &options))
	map_jump_to(&map_, &camera)
	pixel, is_drawn := drawn(&map_, &ahead[0])
	testing.expectf(t, is_drawn, "not drawn by %v", camera)
	horizon := focal_point(&map_).y - view_sea_level_reach(&map_.transform.state.view)
	testing.expectf(t, horizon > 0.0, "the horizon is above the view")
	testkit.expect_abs_diff_eq(t, pixel.y, horizon, epsilon = 1e-6)
}

@(test)
map__tests__camera_fit__a_tilted_fit_keeps_the_area_under_the_horizon__case_1_from_afar :: proc(t: ^testing.T) {
	testkit.begin(t)
	a_tilted_fit_keeps_the_area_under_the_horizon(t, 2.0)
}

@(test)
map__tests__camera_fit__a_tilted_fit_keeps_the_area_under_the_horizon__case_2_from_near_the_ground :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_tilted_fit_keeps_the_area_under_the_horizon(t, 20.0)
}

// Whether `pixel` lies in the 512 by 512 viewport, within 1e-6 pixels.
in_the_frame :: proc(pixel: Screen_Coordinate) -> bool {
	return pixel.x >= -1e-6 && pixel.x <= 512.000_001 && pixel.y >= -1e-6 && pixel.y <= 512.000_001
}

// A fit without a center, with the flat map's horizon inside the frame,
// draws every point inside the frame and nearer than the far plane.
@(test)
map__tests__camera_fit__a_fit_under_the_horizon_draws_every_point_inside_the_frame :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := steep_map_in(t, &run_loop, MERCATOR)
	defer map_destroy(&map_)
	points := [2]mln_style.Lat_Lng{ll(30.0, 0.0), ll(45.0, 0.0)}

	camera := unwrap(t, map_camera_for_lat_lngs(&map_, points[:], &Camera_Fit_Options{pitch = 85.0}))
	map_jump_to(&map_, &camera)
	for &point in points {
		pixel, is_drawn := drawn(&map_, &point)
		testing.expectf(t, is_drawn, "%v not drawn by %v", point, camera)
		testing.expectf(t, in_the_frame(pixel), "%v at %v", point, pixel)
	}
}

// A steep fit of an area that reaches the horizon before it fills the
// frame draws the area's far end on the horizon and the middle of its
// picture at the focal point, rolled too.
a_steep_fit_centers_the_area_s_picture_under_the_horizon :: proc(t: ^testing.T, roll: f64) {
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := steep_map_in(t, &run_loop, MERCATOR)
	defer map_destroy(&map_)
	map_jump_to(&map_, &Camera_Options{roll = roll})
	points := [2]mln_style.Lat_Lng{ll(0.0, 0.0), ll(1.0, 0.0)}

	camera := unwrap(t, map_camera_for_lat_lngs(&map_, points[:], &Camera_Fit_Options{pitch = 75.0}))
	map_jump_to(&map_, &camera)
	assert_centered(t, &map_, points[:])
	view, focal := &map_.transform.state.view, focal_point(&map_)
	farthest := math.NEG_INF_F64
	for pixel in pixels_of(&map_, points[:]) {
		up_the_map := linalg.dot(view_up_the_map(view), [2]f64{pixel.x - focal.x, focal.y - pixel.y})
		farthest = support.max_num(farthest, up_the_map)
	}
	testkit.expect_abs_diff_eq(t, farthest, view_sea_level_reach(view), epsilon = 1e-6)
}

@(test)
map__tests__camera_fit__a_steep_fit_centers_the_area_s_picture_under_the_horizon__case_1_upright :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_steep_fit_centers_the_area_s_picture_under_the_horizon(t, 0.0)
}

@(test)
map__tests__camera_fit__a_steep_fit_centers_the_area_s_picture_under_the_horizon__case_2_rolled :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_steep_fit_centers_the_area_s_picture_under_the_horizon(t, 20.0)
}

// A steep fit whose focal point is near the top of the view still has room
// under the horizon, which moves up with the focal point.
@(test)
map__tests__camera_fit__a_steep_fit_with_a_high_focal_point_draws_every_point :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := steep_map_in(t, &run_loop, MERCATOR)
	defer map_destroy(&map_)
	points := [2]mln_style.Lat_Lng{ll(0.0, 0.0), ll(1.0, 0.0)}

	options := Camera_Fit_Options {
		pitch = 85.0,
		focus = Focus{0.5, 0.05},
	}
	camera := unwrap(t, map_camera_for_lat_lngs(&map_, points[:], &options))
	testing.expectf(
		t,
		(camera.zoom.? or_else 0.0) > transform_state_min_zoom(&map_.transform.state),
		"at the lowest zoom: %v",
		camera,
	)
	map_jump_to(&map_, &camera)
	for &point in points {
		pixel, is_drawn := drawn(&map_, &point)
		testing.expectf(t, is_drawn, "%v not drawn by %v", point, camera)
		testing.expectf(t, in_the_frame(pixel), "%v at %v", point, pixel)
	}
}

// A fit around a center on the frame's edge fits a route that starts at
// the center as it fits the rest of the route: the center itself needs no
// room.
a_fit_around_a_center_on_the_frame_s_edge_fits_a_route_from_the_center :: proc(t: ^testing.T, projection: string) {
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_in(t, &run_loop, projection)
	defer map_destroy(&map_)
	set_padding(&map_, Edge_Insets{})
	map_jump_to(&map_, &Camera_Options{zoom = 10.0})
	// Here, and ahead.
	places := [2]mln_style.Lat_Lng{ll(2.1, -122.0), ll(2.2, -122.0)}
	options := Camera_Fit_Options {
		center = places[0],
		focus  = Focus{0.5, 1.0},
	}

	from_here := unwrap(t, map_camera_for_lat_lngs(&map_, places[:], &options))
	ahead_alone := unwrap(t, map_camera_for_lat_lngs(&map_, places[1:], &options))
	testkit.expect_abs_diff_eq(t, from_here.zoom.?, ahead_alone.zoom.?, epsilon = 1e-6)
	testing.expectf(t, from_here.zoom.? > 10.0, "%v", from_here)
}

@(test)
map__tests__camera_fit__a_fit_around_a_center_on_the_frame_s_edge_fits_a_route_from_the_center__case_1_flat :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_fit_around_a_center_on_the_frame_s_edge_fits_a_route_from_the_center(t, MERCATOR)
}

@(test)
map__tests__camera_fit__a_fit_around_a_center_on_the_frame_s_edge_fits_a_route_from_the_center__case_2_on_the_globe :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_fit_around_a_center_on_the_frame_s_edge_fits_a_route_from_the_center(t, GLOBE)
}

// A fit around a center at the bottom of a visible area that fractional
// padding leaves, as a sheet sliding up does, has its focal point inside the
// frame.
@(test)
map__tests__camera_fit__a_fit_around_a_center_on_the_edge_of_a_fractional_visible_area_fits :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(&run_loop)
	defer map_destroy(&map_)
	set_padding(&map_, insets(100.1, 0.0, 50.2, 0.0))
	options := Camera_Fit_Options {
		center = ll(34.0, -120.0),
		focus  = Focus{0.5, 1.0},
	}

	area := route()
	camera := unwrap(t, map_camera_for_lat_lng_bounds(&map_, &area, &options))
	places := outline(&area)
	assert_fills_the_frame(t, &map_, &camera, places[:], &Edge_Insets{})
}

// A fit on the globe looks at points spread over one side of the planet
// from the middle of them, which shows them all, though most of them crowd
// at one end, the middle of their latitudes and longitudes looks away from
// one, or one between the ends lies off their middle.
a_globe_fit_shows_points_spread_over_one_side_of_the_planet :: proc(t: ^testing.T, points: []mln_style.Lat_Lng) {
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_in(t, &run_loop, GLOBE)
	defer map_destroy(&map_)

	camera := unwrap(t, map_camera_for_lat_lngs(&map_, points, &Camera_Fit_Options{}))
	map_jump_to(&map_, &camera)
	for &point in points {
		_, is_drawn := drawn(&map_, &point)
		testing.expectf(t, is_drawn, "%v not drawn by %v", point, camera)
	}
}

@(test)
map__tests__camera_fit__a_globe_fit_shows_points_spread_over_one_side_of_the_planet__case_1_crowded_at_one_end :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_globe_fit_shows_points_spread_over_one_side_of_the_planet(
		t,
		{ll(0.0, 0.0), ll(0.0, 1.0), ll(0.0, 2.0), ll(0.0, 120.0)},
	)
}

@(test)
map__tests__camera_fit__a_globe_fit_shows_points_spread_over_one_side_of_the_planet__case_2_far_apart_across_latitudes :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_globe_fit_shows_points_spread_over_one_side_of_the_planet(t, {ll(-40.0, -75.0), ll(80.0, 75.0)})
}

@(test)
map__tests__camera_fit__a_globe_fit_shows_points_spread_over_one_side_of_the_planet__case_3_one_off_the_middle :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_globe_fit_shows_points_spread_over_one_side_of_the_planet(t, {ll(0.0, -45.0), ll(0.0, 0.0), ll(0.0, 115.0)})
}

// A fit of a place at sea level above a center under it, which no side of
// the frame keeps from the camera, keeps the place where the view draws
// it, past its near plane.
a_fit_over_a_center_under_sea_level_keeps_the_area_in_front_of_the_near_plane :: proc(
	t: ^testing.T,
	projection: string,
) {
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_in(t, &run_loop, projection)
	defer map_destroy(&map_)
	map_jump_to(&map_, &Camera_Options{center_altitude = -100.0})
	above := [1]mln_style.Lat_Lng{ll(0.0, 0.0)}

	camera := unwrap(t, map_camera_for_lat_lngs(&map_, above[:], &Camera_Fit_Options{}))
	map_jump_to(&map_, &camera)
	view := &map_.transform.state.view
	_, clip := view_lat_lng_to_screen_coordinate_with_clip(view, &above[0])
	testing.expectf(t, clip.w > 0.0 && clip.z >= -1e-6, "%v at %v", clip, camera)
}

@(test)
map__tests__camera_fit__a_fit_over_a_center_under_sea_level_keeps_the_area_in_front_of_the_near_plane__case_1_flat :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_fit_over_a_center_under_sea_level_keeps_the_area_in_front_of_the_near_plane(t, MERCATOR)
}

@(test)
map__tests__camera_fit__a_fit_over_a_center_under_sea_level_keeps_the_area_in_front_of_the_near_plane__case_2_on_the_globe :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_fit_over_a_center_under_sea_level_keeps_the_area_in_front_of_the_near_plane(t, GLOBE)
}

// A tilted fit over a center under sea level that the near plane stops
// short of filling the frame still keeps every point in front of the near
// plane and draws the middle of their picture at the focal point.
@(test)
map__tests__camera_fit__a_tilted_fit_stopped_by_the_near_plane_centers_the_area_s_picture :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_in(t, &run_loop, MERCATOR)
	defer map_destroy(&map_)
	set_padding(&map_, Edge_Insets{})
	map_jump_to(&map_, &Camera_Options{center_altitude = -100.0})
	points := [2]mln_style.Lat_Lng{ll(-3e-6, 0.0), ll(3e-6, 0.0)}

	camera := unwrap(t, map_camera_for_lat_lngs(&map_, points[:], &Camera_Fit_Options{pitch = 60.0}))
	testing.expect(t, camera.zoom.? < map_.transform.state.limits.max_zoom)
	map_jump_to(&map_, &camera)
	for &point in points {
		view := &map_.transform.state.view
		_, clip := view_lat_lng_to_screen_coordinate_with_clip(view, &point)
		testing.expectf(t, clip.w > 0.0 && clip.z >= -1e-6, "%v at %v", clip, camera)
	}
	assert_centered(t, &map_, points[:], epsilon = 1e-4)
}

// A tilted fit whose zoom lowers the pitch that the map's limits allow,
// which changes the zoom that fits, settles at the pitch its own zoom
// allows, as a navigation camera's does with its location low in the view
// and the route far ahead.
a_tilted_fit_settles_at_the_pitch_its_zoom_allows :: proc(t: ^testing.T, focus: Focus, ahead: f64) {
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(&run_loop)
	defer map_destroy(&map_)
	options := Camera_Fit_Options {
		center = ll(0.0, 0.0),
		focus  = focus,
		pitch  = 60.0,
	}

	places := [1]mln_style.Lat_Lng{ll(ahead, 0.0)}
	camera := unwrap(t, map_camera_for_lat_lngs(&map_, places[:], &options))
	limit := pitch_limit_at(PITCH_LIMIT_DEFAULT, camera.zoom.?)
	testing.expectf(t, limit > 30.0, "%v", camera)
	testkit.expect_abs_diff_eq(t, camera.pitch.?, limit, epsilon = 1e-3)
}

@(test)
map__tests__camera_fit__a_tilted_fit_settles_at_the_pitch_its_zoom_allows__case_1_a_place_ahead :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_tilted_fit_settles_at_the_pitch_its_zoom_allows(t, FOCUS_DEFAULT, 0.1)
}

@(test)
map__tests__camera_fit__a_tilted_fit_settles_at_the_pitch_its_zoom_allows__case_2_a_route_far_ahead_of_a_location_low_in_the_view :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_tilted_fit_settles_at_the_pitch_its_zoom_allows(t, Focus{0.5, 0.75}, 0.25)
}

// A fit under a center raised above the ground fills the frame as one at
// sea level does.
@(test)
map__tests__camera_fit__a_fit_under_a_raised_center_fills_the_frame :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(&run_loop)
	defer map_destroy(&map_)
	map_jump_to(&map_, &Camera_Options{center_altitude = 100.0})
	points := [2]mln_style.Lat_Lng{ll(0.0, -0.0004), ll(0.0, 0.0004)}

	camera := unwrap(t, map_camera_for_lat_lngs(&map_, points[:], &Camera_Fit_Options{}))
	assert_fills_the_frame(t, &map_, &camera, points[:], &Edge_Insets{})
}

// A tilted fit under a raised center fills the frame too, and draws the
// middle of the area's picture within a twentieth of a pixel of the focal
// point: a center's altitude is more pixels the nearer the pole it stands,
// so the map doesn't move quite rigidly under a camera that moves north.
@(test)
map__tests__camera_fit__a_tilted_fit_under_a_raised_center_fills_the_frame :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_in(t, &run_loop, MERCATOR)
	defer map_destroy(&map_)
	map_jump_to(&map_, &Camera_Options{center_altitude = 300.0})

	area := town()
	camera := unwrap(t, map_camera_for_lat_lng_bounds(&map_, &area, &Camera_Fit_Options{pitch = 60.0}))
	places := outline(&area)
	assert_fills_the_frame(t, &map_, &camera, places[:], &Edge_Insets{})
	assert_centered(t, &map_, places[:], epsilon = 0.05)
}

// A fit on the globe of an area more than half way around the planet looks
// at its middle, not at the middle of the rest of the planet, wherever on
// the planet the area is. Takes ownership of `area`.
a_globe_fit_of_an_area_more_than_half_way_around_looks_at_its_middle :: proc(
	t: ^testing.T,
	area: Camera_Fit_Area,
	longitude: f64,
) {
	area := area
	defer camera_fit_area_destroy(&area)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_in(t, &run_loop, GLOBE)
	defer map_destroy(&map_)

	camera := unwrap(t, map_camera_for(&map_, &area, &Camera_Fit_Options{}))
	center := camera.center.?
	testkit.expect_abs_diff_eq(t, center.lat, 0.0, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, center.lon, longitude, epsilon = 1e-9)
}

@(test)
map__tests__camera_fit__a_globe_fit_of_an_area_more_than_half_way_around_looks_at_its_middle__case_1_coordinates :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_globe_fit_of_an_area_more_than_half_way_around_looks_at_its_middle(
		t,
		slice.clone_to_dynamic([]mln_style.Lat_Lng{ll(0.0, -100.0), ll(0.0, 0.0), ll(0.0, 100.0)}),
		0.0,
	)
}

@(test)
map__tests__camera_fit__a_globe_fit_of_an_area_more_than_half_way_around_looks_at_its_middle__case_2_coordinates_farther_east :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_globe_fit_of_an_area_more_than_half_way_around_looks_at_its_middle(
		t,
		slice.clone_to_dynamic([]mln_style.Lat_Lng{ll(0.0, -55.0), ll(0.0, 45.0), ll(0.0, 145.0)}),
		45.0,
	)
}

@(test)
map__tests__camera_fit__a_globe_fit_of_an_area_more_than_half_way_around_looks_at_its_middle__case_3_bounds :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_globe_fit_of_an_area_more_than_half_way_around_looks_at_its_middle(
		t,
		mln_style.lat_lng_bounds_hull(ll(-10.0, -100.0), ll(10.0, 100.0)),
		0.0,
	)
}

// A fit on the globe keeps every point it is given inside the frame, not
// only the corners of their bounds.
@(test)
map__tests__camera_fit__a_globe_fit_keeps_every_point_inside_the_frame :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(&run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, style_in(GLOBE))
	map_process_events(&map_)
	map_jump_to(&map_, &Camera_Options{center = ll(0.0, 0.0), focus = Focus{0.75, 0.5}})
	points := [3]mln_style.Lat_Lng{ll(-20.0, 30.0), ll(0.0, 30.0), ll(60.0, 30.0)}

	camera := unwrap(t, map_camera_for_lat_lngs(&map_, points[:], &Camera_Fit_Options{}))
	assert_fills_the_frame(t, &map_, &camera, points[:], &Edge_Insets{})
}

@(test)
map__tests__camera_fit__a_fit_from_mercator_to_the_globe_contains_both_points :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(&run_loop)
	defer map_destroy(&map_)
	style_err := map_set_style_json(&map_, `{"version":8,"projection":{"type":"globe"},"sources":{},"layers":[]}`)
	testing.expect(t, style_err == nil)
	map_jump_to(&map_, &Camera_Options{zoom = 13.0})
	points := [2]mln_style.Lat_Lng{ll(40.0, -10.0), ll(50.0, 10.0)}
	area := Camera_Fit_Area(slice.clone_to_dynamic(points[:]))
	defer camera_fit_area_destroy(&area)
	_ = unwrap(t, map_fit_camera(&map_, &area, &Camera_Fit_Update{}))
	for pixel in pixels_of(&map_, points[:]) {
		testing.expectf(t, in_the_frame(pixel), "%v", pixel)
	}
}
