#+test
#+private file
package mln_engine

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:testing"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import glam "mln:third_party/glam"

// Gestures on the globe: drags with the bearing held or free, flings, and
// zooms and turns around an anchor.

latitude_of :: proc(transform: ^Transform) -> f64 {
	return center(transform).lat
}

longitude_of :: proc(transform: ^Transform) -> f64 {
	return center(transform).lon
}

zoom_of :: proc(transform: ^Transform) -> f64 {
	return view_zoom(&transform.state.view)
}

apparent_zoom_of :: proc(transform: ^Transform) -> f64 {
	return f64(view_apparent_zoom(&transform.state.view))
}

location_at_point :: proc(
	transform: ^Transform,
	point: Screen_Coordinate,
	wrap_mode: mln_style.Wrap_Mode,
) -> mln_style.Lat_Lng {
	point := point
	location, err := transform_screen_coordinate_to_lat_lng(transform, &point, wrap_mode)
	fmt.assertf(err == nil, "%v has no location", point)
	return location
}

point_of :: proc(transform: ^Transform, location: mln_style.Lat_Lng) -> Screen_Coordinate {
	location := location
	return transform_lat_lng_to_screen_coordinate(transform, &location)
}

move :: proc(transform: ^Transform, offset: Screen_Coordinate, animation: Animation_Options = {}) {
	offset, animation := offset, animation
	_, err := transform_move_by(transform, &offset, &animation)
	fmt.assertf(err == nil, "a move by %v fails", offset)
}

drag :: proc(transform: ^Transform, offset, anchor: Screen_Coordinate) {
	offset := offset
	_, err := transform_move_by_with_anchor(transform, &offset, anchor, &Animation_Options{})
	fmt.assertf(err == nil, "a drag by %v at %v fails", offset, anchor)
}

// Pans with `.Trackball` or `.Turntable`, and frees the bearing.
free_the_bearing :: proc(t: ^testing.T, transform: ^Transform, trackball: bool, loc := #caller_location) {
	transform_set_globe_pan_mode(transform, .Trackball if trackball else .Turntable)
	err := limit(transform, proc(limits: ^Camera_Limits) {
		limits.bearing = Bearing_Limit_Free{}
	})
	testing.expect(t, err == nil, loc = loc)
}

surface_vector :: proc(location: mln_style.Lat_Lng) -> [3]f64 {
	location := location
	return vertical_perspective_projection_surface_vector(&location)
}

@(test)
camera__transform__tests__globe_gestures__move_by_puts_the_dragged_point_at_the_center :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := globe(ll(10.0, 20.0), 3.0, 0.0, 0.0)
	defer transform_destroy(&transform)
	for i in 0 ..< 8 {
		offset := sc(60.0 if i % 2 != 0 else -45.0, 30.0 if i % 3 != 0 else -50.0)
		expected := location_at_point(&transform, sc(400.0 - offset.x, 300.0 - offset.y), .Wrapped)
		zoom_before := apparent_zoom_of(&transform)
		move(&transform, offset)
		testkit.expect_abs_diff_eq(t, expected.lat, latitude_of(&transform), epsilon = 1e-6)
		testkit.expect_abs_diff_eq(t, expected.lon, longitude_of(&transform), epsilon = 1e-6)
		// The planet keeps its apparent size: zoom follows the latitude.
		testkit.expect_abs_diff_eq(t, zoom_before, apparent_zoom_of(&transform), epsilon = 1e-6)
	}
}

@(test)
camera__transform__tests__globe_gestures__anchored_zoom_keeps_the_anchor_in_place :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := globe(ll(30.0, 15.0), 3.0, 0.0, 0.0)
	defer transform_destroy(&transform)
	anchor := sc(250.0, 180.0)
	anchor_lat_lng := location_at_point(&transform, anchor, .Wrapped)
	transform_jump_to(&transform, &Camera_Options{zoom = 4.5, anchor = anchor})
	testing.expect(t, latitude_of(&transform) != 30.0)
	after := point_of(&transform, anchor_lat_lng)
	testkit.expect_abs_diff_eq(t, anchor.x, after.x, epsilon = 0.5)
	testkit.expect_abs_diff_eq(t, anchor.y, after.y, epsilon = 0.5)
}

@(test)
camera__transform__tests__globe_gestures__zooming_out_around_an_anchor_near_the_horizon_stays_continuous :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// A fast pinch-out with the focal point drifting off the planet: near the
	// horizon a damped heuristic takes over from the exact re-anchoring, so
	// no frame jumps the center by degrees of latitude or the planet's size.
	transform := globe(ll(48.0, 10.0), 6.0, 0.0, 0.0)
	defer transform_destroy(&transform)
	anchor := sc(600.0, 200.0)
	last_radius := view_globe_radius(&transform.state.view)
	last_latitude := latitude_of(&transform)
	for i in 1 ..= 60 {
		transform_ease_to(
			&transform,
			&Camera_Options{zoom = 6.0 - f64(i) * 0.1, anchor = anchor},
			&Animation_Options{},
		)
		if i % 3 == 0 {
			move(&transform, sc(-7.0, 4.0))
		}
		radius := view_globe_radius(&transform.state.view)
		latitude := latitude_of(&transform)
		testing.expectf(t, radius <= last_radius * 1.005, "step %v", i)
		testing.expectf(t, abs(latitude - last_latitude) < 5.0, "step %v", i)
		last_radius = radius
		last_latitude = latitude
	}
}

// Zooming out around a point off the center with the whole planet in view,
// as a scroll wheel does at the cursor, shrinks the planet in place: the
// center stays where it is rather than turning towards the point.
@(test)
camera__transform__tests__globe_gestures__zooming_out_around_a_point_at_whole_planet_scale_shrinks_the_planet_in_place :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	for free_bearing in ([?]bool{false, true}) {
		start := ll(20.0, 10.0)
		start_latitude, start_longitude := start.lat, start.lon
		transform := globe(start, 2.0, 0.0, 0.0)
		defer transform_destroy(&transform)
		free_the_bearing(t, &transform, free_bearing)
		anchor := sc(400.0, 150.0)
		last_zoom := zoom_of(&transform)
		for step in 1 ..= 8 {
			transform_jump_to(&transform, &Camera_Options{zoom = 2.0 - f64(step) * 0.25, anchor = anchor})
			testkit.expect_abs_diff_eq(t, start_latitude, latitude_of(&transform), epsilon = 0.05)
			testkit.expect_abs_diff_eq(t, start_longitude, longitude_of(&transform), epsilon = 0.05)
			testing.expectf(t, zoom_of(&transform) < last_zoom, "free bearing %v, step %v", free_bearing, step)
			last_zoom = zoom_of(&transform)
		}

		// Animated, with each frame drawn twice: a frame that leaves the zoom
		// as it was keeps the center too.
		animated := globe(start, 2.0, 0.0, 0.0)
		defer transform_destroy(&animated)
		free_the_bearing(t, &animated, free_bearing)
		clock := start_clock(&animated)
		animation := linear_second()
		transform_ease_to(&animated, &Camera_Options{zoom = 0.0, anchor = anchor}, &animation)
		for frame in 1 ..= 10 {
			for _ in 0 ..< 2 {
				run_to(&animated, clock, f64(frame) / 10.0)
				testkit.expect_abs_diff_eq(t, start_latitude, latitude_of(&animated), epsilon = 0.05)
				testkit.expect_abs_diff_eq(t, start_longitude, longitude_of(&animated), epsilon = 0.05)
			}
		}
	}
}

// Zooming out around a point across a city, pitched or not, holds the
// location under the point.
@(test)
camera__transform__tests__globe_gestures__zooming_out_around_a_point_at_city_scale_holds_the_location_under_it :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	Case :: struct {
		pitch:  f64,
		anchor: Screen_Coordinate,
	}
	for c in ([?]Case{{0.0, sc(250.0, 180.0)}, {60.0, sc(400.0, 100.0)}}) {
		for free_bearing in ([?]bool{false, true}) {
			transform := globe(ll(48.0, 10.0), 12.0, 0.0, c.pitch)
			defer transform_destroy(&transform)
			free_the_bearing(t, &transform, free_bearing)
			location := location_at_point(&transform, c.anchor, .Wrapped)
			transform_jump_to(&transform, &Camera_Options{zoom = 11.0, anchor = c.anchor})
			after := point_of(&transform, location)
			testkit.expect_abs_diff_eq(t, c.anchor.x, after.x, epsilon = 0.5)
			testkit.expect_abs_diff_eq(t, c.anchor.y, after.y, epsilon = 0.5)
		}
	}
}

// Near the limb the zoom around a point leans on a damped heuristic, which
// adds up step by step: an animated zoom moves the center about as far
// as the same zoom in one jump.
@(test)
camera__transform__tests__globe_gestures__animated_zoom_around_a_point_near_the_limb_moves_like_a_jump :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	anchor := sc(256.0 + 159.0, 256.0)
	jumped := square_globe(ll(0.0, 0.0), 1.0)
	defer transform_destroy(&jumped)
	transform_jump_to(&jumped, &Camera_Options{zoom = 2.0, anchor = anchor})
	jump_move := longitude_of(&jumped)
	testing.expectf(t, jump_move > 1.0, "%v", jump_move)

	animated := square_globe(ll(0.0, 0.0), 1.0)
	defer transform_destroy(&animated)
	start := start_clock(&animated)
	animation := linear_second()
	transform_ease_to(&animated, &Camera_Options{zoom = 2.0, anchor = anchor}, &animation)
	for frame in 1 ..= 10 {
		run_to(&animated, start, f64(frame) / 10.0)
	}
	testkit.expect_abs_diff_eq(t, 2.0, zoom_of(&animated), epsilon = 1e-9)
	animated_move := longitude_of(&animated)
	testing.expectf(t, animated_move > 0.75 * jump_move, "%v %v", animated_move, jump_move)
	testing.expectf(t, animated_move < 1.25 * jump_move, "%v %v", animated_move, jump_move)
}

// An animation around an anchor ends where the same change in one jump does,
// zoom included: the planet keeps its size as the anchor carries the center
// to another latitude.
@(test)
camera__transform__tests__globe_gestures__animations_around_an_anchor_end_like_a_jump :: proc(t: ^testing.T) {
	testkit.begin(t)
	anchor := sc(256.0, 256.0 - 150.0)
	for rotate in ([?]bool{false, true}) {
		change := Camera_Options {
			anchor = anchor,
		}
		if rotate {
			change.bearing = 60.0
		} else {
			change.zoom = 4.0
		}
		jumped := square_globe(ll(45.0, 0.0), 3.0)
		defer transform_destroy(&jumped)
		transform_jump_to(&jumped, &change)
		testing.expect(t, abs(latitude_of(&jumped) - 45.0) > 0.5)

		animated := square_globe(ll(45.0, 0.0), 3.0)
		defer transform_destroy(&animated)
		start := start_clock(&animated)
		animation := linear_second()
		transform_ease_to(&animated, &change, &animation)
		for frame in 1 ..= 10 {
			run_to(&animated, start, f64(frame) / 10.0)
		}
		testkit.expect_abs_diff_eq(t, latitude_of(&jumped), latitude_of(&animated), epsilon = 1e-6)
		testkit.expect_abs_diff_eq(t, longitude_of(&jumped), longitude_of(&animated), epsilon = 1e-6)
		testkit.expect_abs_diff_eq(t, zoom_of(&jumped), zoom_of(&animated), epsilon = 1e-6)
	}
}

@(test)
camera__transform__tests__globe_gestures__a_globe_fling_turns_the_planet_by_degrees_per_pixel__case_1_northern_hemisphere :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_globe_fling_turns_the_planet_by_degrees_per_pixel(
		t,
		ll(30.0, -20.0),
		4.0,
		30.0,
		sc(120.0, -80.0),
		ll(29.646_746_670_134_75, -26.324_743_340_269_5),
	)
}

@(test)
camera__transform__tests__globe_gestures__a_globe_fling_turns_the_planet_by_degrees_per_pixel__case_2_southern_hemisphere :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_globe_fling_turns_the_planet_by_degrees_per_pixel(
		t,
		ll(-45.0, 170.0),
		8.0,
		-100.0,
		sc(-50.0, 25.0),
		ll(-44.912_800_093_917_55, 169.908_531_669_806_56),
	)
}

@(test)
camera__transform__tests__globe_gestures__a_globe_fling_turns_the_planet_by_degrees_per_pixel__case_3_along_a_parallel :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_globe_fling_turns_the_planet_by_degrees_per_pixel(
		t,
		ll(70.0, 0.0),
		5.0,
		0.0,
		sc(200.0, 0.0),
		ll(70.0, -4.237_578_154_240_85),
	)
}

// A fling turns the planet by degrees per pixel at the center's latitude,
// and the zoom follows the latitude to keep the planet's size.
a_globe_fling_turns_the_planet_by_degrees_per_pixel :: proc(
	t: ^testing.T,
	start_center: mln_style.Lat_Lng,
	zoom, bearing: f64,
	offset: Screen_Coordinate,
	expected: mln_style.Lat_Lng,
) {
	transform := globe(start_center, zoom, bearing, 0.0)
	defer transform_destroy(&transform)
	start := start_clock(&transform)
	move(&transform, offset, linear_second())
	transform_update_transitions(&transform, time.tick_add(start, 1000 * time.Millisecond))
	testkit.expect_abs_diff_eq(t, expected.lat, latitude_of(&transform), epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, expected.lon, longitude_of(&transform), epsilon = 1e-9)
	perspective := view_projection_vertical_perspective()
	defer view_projection_destroy(&perspective)
	testkit.expect_abs_diff_eq(
		t,
		f64(view_projection_apparent_zoom(&perspective, Mercator_Zoom(zoom), start_center.lat)),
		apparent_zoom_of(&transform),
		epsilon = 1e-9,
	)
}

@(test)
camera__transform__tests__globe_gestures__globe_fling_toward_a_pole_stays_on_its_meridian__case_1_pole_below_zoom_zero :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	globe_fling_toward_a_pole_stays_on_its_meridian(
		t,
		1.5,
		{{75.0, 0.550_015_686_523_503_5}, {90.0, -1.035_051_843_768_116_9}},
	)
}

@(test)
camera__transform__tests__globe_gestures__globe_fling_toward_a_pole_stays_on_its_meridian__case_2_pole_above_zoom_zero :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	globe_fling_toward_a_pole_stays_on_its_meridian(
		t,
		3.0,
		{{75.0, 2.050_015_686_523_504}, {90.0, 0.464_948_220_262_958_7}},
	)
}

@(test)
camera__transform__tests__globe_gestures__globe_fling_toward_a_pole_stays_on_its_meridian__case_3_stops_short_of_pole :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	globe_fling_toward_a_pole_stays_on_its_meridian(
		t,
		5.0,
		{{73.898_018_144_871_06, 4.149_768_636_135_303}, {87.796_036_289_742_13, 2.464_948_220_262_959}},
	)
}

// The polar cap fits in the view at apparent zoom 4. At apparent zoom 6
// it overflows, so a fling stops short of the pole on the same meridian.
// `halves` has the latitude and the zoom at half time and at the end.
globe_fling_toward_a_pole_stays_on_its_meridian :: proc(t: ^testing.T, zoom: f64, halves: [2][2]f64) {
	halves := halves
	transform := globe(ll(60.0, 10.0), zoom, 0.0, 0.0)
	defer transform_destroy(&transform)
	start := start_clock(&transform)
	move(&transform, sc(0.0, 3000.0), linear_second())
	latitude := 60.0
	for frame in 1 ..= 20 {
		transform_update_transitions(&transform, time.tick_add(start, time.Duration(50 * frame) * time.Millisecond))
		testkit.expect_abs_diff_eq(t, 10.0, longitude_of(&transform), epsilon = 1e-9)
		testing.expectf(t, latitude_of(&transform) >= latitude - 1e-9, "frame %v", frame)
		latitude = latitude_of(&transform)
		if frame % 10 == 0 {
			half := halves[frame / 10 - 1]
			testkit.expect_abs_diff_eq(t, half[0], latitude, epsilon = 1e-6)
			testkit.expect_abs_diff_eq(t, half[1], zoom_of(&transform), epsilon = 1e-6)
		}
	}
}

// A fling worth more than half a turn stops at 179.5° the way it was going,
// rather than easing the shorter way round, against the fling.
@(test)
camera__transform__tests__globe_gestures__globe_fling_stops_short_of_half_a_turn :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := globe(ll(0.0, 0.0), 0.5, 0.0, 0.0)
	defer transform_destroy(&transform)
	start := start_clock(&transform)
	move(&transform, sc(-5000.0, 0.0), linear_second())
	longitude := 0.0
	for frame in 1 ..= 20 {
		transform_update_transitions(&transform, time.tick_add(start, time.Duration(50 * frame) * time.Millisecond))
		now := unwrapped_center(&transform).lon
		testing.expectf(t, now >= longitude - 1e-9, "frame %v", frame)
		longitude = now
	}
	testkit.expect_abs_diff_eq(t, 179.5, longitude, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, 0.0, latitude_of(&transform), epsilon = 1e-9)
}

@(test)
camera__transform__tests__globe_gestures__a_bearing_held_drag_step_moves_the_center__case_01_east_at_center :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_bearing_held_drag_step_moves_the_center(
		t,
		ll(20.0, 10.0),
		1.0,
		0.0,
		0.0,
		sc(330.0, 240.0),
		sc(10.0, 0.0),
		ll(19.965_282_208_712_78, 6.481_528_881_844_27),
	)
}

@(test)
camera__transform__tests__globe_gestures__a_bearing_held_drag_step_moves_the_center__case_02_off_center :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_bearing_held_drag_step_moves_the_center(
		t,
		ll(16.074_405_186_537_916, 4.212_860_800_653_175),
		1.032_201_791_216_781_6,
		0.0,
		0.0,
		sc(400.0, 180.0),
		sc(6.0, -4.0),
		ll(14.115_311_037_321_156, 1.360_949_627_755_758_2),
	)
}

@(test)
camera__transform__tests__globe_gestures__a_bearing_held_drag_step_moves_the_center__case_03_toward_north_pole :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_bearing_held_drag_step_moves_the_center(
		t,
		ll(70.0, -100.0),
		1.0,
		0.0,
		0.0,
		sc(320.0, 300.0),
		sc(0.0, 6.0),
		ll(70.737_287_200_838_54, -100.000_000_000_002_05),
	)
}

@(test)
camera__transform__tests__globe_gestures__a_bearing_held_drag_step_moves_the_center__case_04_at_north_pole :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_bearing_held_drag_step_moves_the_center(
		t,
		ll(90.0, -100.000_000_000_000_68),
		-0.987_205_044_226_623_8,
		0.0,
		0.0,
		sc(320.0, 300.0),
		sc(0.0, 6.0),
		ll(90.0, -100.000_000_000_000_68),
	)
}

@(test)
camera__transform__tests__globe_gestures__a_bearing_held_drag_step_moves_the_center__case_05_sideways_at_mercator_limit :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_bearing_held_drag_step_moves_the_center(
		t,
		ll(85.051_128_779_806_6, -100.0),
		1.0,
		0.0,
		0.0,
		sc(380.0, 240.0),
		sc(6.0, 0.0),
		ll(85.047_765_611_396_3, -101.871_378_175_903_71),
	)
}

@(test)
camera__transform__tests__globe_gestures__a_bearing_held_drag_step_moves_the_center__case_06_off_axis_near_north_pole :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_bearing_held_drag_step_moves_the_center(
		t,
		ll(89.0, 0.0),
		0.5,
		0.0,
		0.0,
		sc(340.0, 200.0),
		sc(0.0, 8.0),
		ll(89.344_388_290_579_13, 13.508_337_366_700_857),
	)
}

@(test)
camera__transform__tests__globe_gestures__a_bearing_held_drag_step_moves_the_center__case_07_off_globe :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_bearing_held_drag_step_moves_the_center(
		t,
		ll(10.0, 5.0),
		1.0,
		0.0,
		0.0,
		sc(620.0, 240.0),
		sc(20.0, 0.0),
		ll(9.982_236_219_514_714, 1.549_461_030_267_593_7),
	)
}

@(test)
camera__transform__tests__globe_gestures__a_bearing_held_drag_step_moves_the_center__case_08_turned_and_pitched :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_bearing_held_drag_step_moves_the_center(
		t,
		ll(40.0, 30.0),
		2.5,
		30.0,
		40.0,
		sc(300.0, 330.0),
		sc(-7.0, 5.0),
		ll(40.100_686_468_998_106, 30.988_488_451_527_928),
	)
}

@(test)
camera__transform__tests__globe_gestures__a_bearing_held_drag_step_moves_the_center__case_09_toward_antimeridian :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_bearing_held_drag_step_moves_the_center(
		t,
		ll(0.0, 175.0),
		1.5,
		0.0,
		0.0,
		sc(300.0, 240.0),
		sc(-12.0, 0.0),
		ll(0.0, 177.994_624_839_919_3),
	)
}

@(test)
camera__transform__tests__globe_gestures__a_bearing_held_drag_step_moves_the_center__case_10_toward_south_pole :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_bearing_held_drag_step_moves_the_center(
		t,
		ll(-80.0, 40.0),
		0.8,
		0.0,
		0.0,
		sc(320.0, 200.0),
		sc(0.0, -7.0),
		ll(-80.493_057_112_485_56, 40.000_000_000_001_48),
	)
}

@(test)
camera__transform__tests__globe_gestures__a_bearing_held_drag_step_moves_the_center__case_11_onto_south_pole :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_bearing_held_drag_step_moves_the_center(
		t,
		ll(-89.861_142_249_709_03, 40.000_000_000_001_93),
		-0.209_291_019_464_406_45,
		0.0,
		0.0,
		sc(320.0, 200.0),
		sc(0.0, -7.0),
		ll(-90.0, 40.000_000_000_001_93),
	)
}

// Where one step of a drag with the bearing held takes the center of a 640
// by 480 globe: around its middle, off center, into, at and around a pole,
// off the planet, pitched and turned, and across the antimeridian.
a_bearing_held_drag_step_moves_the_center :: proc(
	t: ^testing.T,
	start: mln_style.Lat_Lng,
	zoom, bearing, pitch: f64,
	anchor, pan_delta: Screen_Coordinate,
	expected: mln_style.Lat_Lng,
) {
	anchor, pan_delta := anchor, pan_delta
	transform := globe_of(640, 480, start, zoom, bearing, pitch)
	defer transform_destroy(&transform)
	center_ := vertical_perspective_projection_drag_center(&transform.state.view, &anchor, &pan_delta, 0.0)
	testing.expectf(t, abs(expected.lat - center_.lat) < 1e-7, "%v", center_)
	testkit.expect_abs_diff_eq(
		t,
		0.0,
		vertical_perspective_projection_difference_of_angles_degrees(expected.lon, center_.lon),
		epsilon = 1e-4,
	)
}

// Dragging sideways at the pole turns the globe around it with the latitude
// held: the center doesn't slide away from the pole, nor the planet spin.
@(test)
camera__transform__tests__globe_gestures__drag_around_the_pole_holds_its_latitude :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(640, 480)
	defer transform_destroy(&transform)
	transform_set_projection(&transform, view_projection_vertical_perspective())
	transform_jump_to(&transform, &Camera_Options{center = ll(mln_style.LATITUDE_MAX, -100.0), zoom = 1.0})
	for _ in 0 ..< 60 {
		drag(&transform, sc(6.0, 0.0), sc(380.0, 240.0))
	}
	testkit.expect_abs_diff_eq(t, 84.853_246_506_926_23, latitude_of(&transform), epsilon = 1e-6)
	testkit.expect_abs_diff_eq(
		t,
		0.0,
		vertical_perspective_projection_difference_of_angles_degrees(149.332_807_102_710_83, longitude_of(&transform)),
		epsilon = 1e-6,
	)
	testkit.expect_abs_diff_eq(t, 1.056_416_783_971_354_3, zoom_of(&transform), epsilon = 1e-6)
}

// Dragging north over the pole stops on it, the zoom holding the planet's
// size from the edge of the Mercator range on.
@(test)
camera__transform__tests__globe_gestures__drag_over_the_pole_stops_on_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(640, 480)
	defer transform_destroy(&transform)
	transform_set_projection(&transform, view_projection_vertical_perspective())
	transform_jump_to(&transform, &Camera_Options{center = ll(70.0, -100.0), zoom = 1.0})
	for _ in 0 ..< 40 {
		drag(&transform, sc(0.0, 6.0), sc(320.0, 300.0))
	}
	testing.expect_value(t, latitude_of(&transform), 90.0)
	testkit.expect_abs_diff_eq(t, -100.0, longitude_of(&transform), epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, -0.987_205_044_226_623_8, zoom_of(&transform), epsilon = 1e-6)
}

@(test)
camera__transform__tests__globe_gestures__a_free_bearing_drag_step_moves_the_center_and_the_bearing__case_1_east_at_center :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_free_bearing_drag_step_moves_the_center_and_the_bearing(
		t,
		ll(20.0, 10.0),
		1.0,
		0.0,
		0.0,
		sc(340.0, 240.0),
		sc(10.0, 0.0),
		{ll(19.964_831_035_703_163, 6.458_738_472_277_901), -1.210_501_841_080_827_3},
	)
}

@(test)
camera__transform__tests__globe_gestures__a_free_bearing_drag_step_moves_the_center_and_the_bearing__case_2_approaching_north_pole :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_free_bearing_drag_step_moves_the_center_and_the_bearing(
		t,
		ll(79.415_519_352_724_37, -99.999_999_999_999_89),
		0.103_153_326_393_601_52,
		3.410_605_131_648_481e-13,
		0.0,
		sc(320.0, 284.0),
		sc(0.0, 6.0),
		{ll(80.146_390_714_591_33, -99.999_999_999_998_07), 2.046_363_078_989_088_5e-12},
	)
}

@(test)
camera__transform__tests__globe_gestures__a_free_bearing_drag_step_moves_the_center_and_the_bearing__case_3_past_north_pole :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_free_bearing_drag_step_moves_the_center_and_the_bearing(
		t,
		ll(78.968_703_400_624_05, 79.999_999_999_992_84),
		0.162_096_112_429_317_93,
		179.999_999_999_995,
		0.0,
		sc(320.0, 440.0),
		sc(0.0, 6.0),
		{ll(77.908_291_660_738_7, 79.999_999_999_991_59), 179.999_999_999_993_63},
	)
}

@(test)
camera__transform__tests__globe_gestures__a_free_bearing_drag_step_moves_the_center_and_the_bearing__case_4_crossing_north_pole :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_free_bearing_drag_step_moves_the_center_and_the_bearing(
		t,
		ll(89.838_065_021_078_38, -100.000_000_000_077_14),
		-0.009_291_019_464_406_594,
		-7.651_124_178_664_759e-11,
		0.0,
		sc(320.0, 328.0),
		sc(0.0, 8.0),
		{ll(89.661_755_795_874_2, 80.000_000_000_030_92), -179.999_999_999_966_58},
	)
}

@(test)
camera__transform__tests__globe_gestures__a_free_bearing_drag_step_moves_the_center_and_the_bearing__case_5_beside_north_pole :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_free_bearing_drag_step_moves_the_center_and_the_bearing(
		t,
		ll(85.05, -100.0),
		1.0,
		0.0,
		0.0,
		sc(386.0, 240.0),
		sc(6.0, 0.0),
		{ll(85.046_622_784_836_69, -102.121_158_153_155_76), -2.113_243_435_839_649},
	)
}

@(test)
camera__transform__tests__globe_gestures__a_free_bearing_drag_step_moves_the_center_and_the_bearing__case_6_off_globe :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_free_bearing_drag_step_moves_the_center_and_the_bearing(
		t,
		ll(59.631_823_345_711_61, 0.0),
		0.015_938_893_735_801_596,
		0.0,
		0.0,
		sc(320.0, 240.0),
		sc(0.0, 25.0),
		{ll(68.485_536_141_423_99, 0.0), 0.0},
	)
}

@(test)
camera__transform__tests__globe_gestures__a_free_bearing_drag_step_moves_the_center_and_the_bearing__case_7_back_onto_globe :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_free_bearing_drag_step_moves_the_center_and_the_bearing(
		t,
		ll(84.953_325_471_447_43, 180.0),
		-2.506_889_874_048_112_3,
		180.0,
		0.0,
		sc(320.0, 240.0),
		sc(0.0, -25.0),
		{ll(86.192_961_732_847_01, 0.0), 0.0},
	)
}

@(test)
camera__transform__tests__globe_gestures__a_free_bearing_drag_step_moves_the_center_and_the_bearing__case_8_turned_and_pitched :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_free_bearing_drag_step_moves_the_center_and_the_bearing(
		t,
		ll(40.0, 30.0),
		1.5,
		30.0,
		20.0,
		sc(308.0, 255.0),
		sc(8.0, -5.0),
		{ll(39.905_229_314_899_54, 27.677_367_870_127_796), 28.548_889_585_142_32},
	)
}

// Where one step of a drag with a free bearing takes the center and the
// bearing of a 640 by 480 globe with a 45 degree field of view, the anchor
// the cursor while it is on the planet and the center otherwise: around its
// middle, over and beside the pole, off the planet and back, pitched and
// turned.
a_free_bearing_drag_step_moves_the_center_and_the_bearing :: proc(
	t: ^testing.T,
	start: mln_style.Lat_Lng,
	zoom, bearing, pitch: f64,
	anchor, pan_delta: Screen_Coordinate,
	expected: Center_And_Bearing,
) {
	anchor, pan_delta := anchor, pan_delta
	transform := fixed_sized(640, 480)
	defer transform_destroy(&transform)
	transform_set_projection(&transform, view_projection_vertical_perspective())
	transform_jump_to(
		&transform,
		&Camera_Options{center = start, zoom = zoom, bearing = bearing, pitch = pitch, fov = 45.0},
	)
	dragged := vertical_perspective_projection_drag_camera(&transform.state.view, &anchor, &pan_delta, 0.0)
	testing.expectf(t, abs(expected.center.lat - dragged.center.lat) < 1e-6, "%v", dragged.center)
	testkit.expect_abs_diff_eq(
		t,
		0.0,
		vertical_perspective_projection_difference_of_angles_degrees(expected.center.lon, dragged.center.lon),
		epsilon = 1e-6,
	)
	testkit.expect_abs_diff_eq(
		t,
		0.0,
		vertical_perspective_projection_difference_of_angles_degrees(expected.bearing, dragged.bearing),
		epsilon = 1e-6,
	)
}

// With a free bearing the location under the cursor stays under it, over the
// pole too, where the bearing turns round; with the bearing held the drag
// stops on the pole and the location stays behind.
@(test)
camera__transform__tests__globe_gestures__free_bearing_drag_keeps_the_location_under_the_cursor :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	for free_bearing in ([?]bool{true, false}) {
		transform := globe(ll(80.0, -100.0), 1.0, 0.0, 0.0)
		defer transform_destroy(&transform)
		free_the_bearing(t, &transform, free_bearing)
		cursor := sc(400.0, 220.0)
		max_slip := 0.0
		for _ in 0 ..< 40 {
			grabbed := location_at_point(&transform, cursor, .Wrapped)
			cursor.y += 8.0
			drag(&transform, sc(0.0, 8.0), cursor)
			point := point_of(&transform, grabbed)
			max_slip = support.max_num(max_slip, support.hypot(point.x - cursor.x, point.y - cursor.y))
		}
		if free_bearing {
			testing.expectf(t, max_slip < 1e-6, "%v", max_slip)
			testkit.expect_abs_diff_eq(t, 80.0, longitude_of(&transform), epsilon = 1e-6)
			testkit.expect_abs_diff_eq(t, 180.0, abs(bearing_degrees(&transform)), epsilon = 1e-6)
		} else {
			testing.expectf(t, max_slip > 4.0, "%v", max_slip)
			testing.expect_value(t, latitude_of(&transform), 90.0)
		}
	}
}

// With the bearing held, the steps of a drag hold the location
// the first of them grabbed, until something else moves the camera. The step
// after that grabs the location then under the cursor, and doesn't bring the
// first one back.
@(test)
camera__transform__tests__globe_gestures__bearing_held_drag_holds_its_location_until_the_camera_moves :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := globe(ll(30.0, 20.0), 2.0, 0.0, 0.0)
	defer transform_destroy(&transform)
	slip :: proc(transform: ^Transform, location: mln_style.Lat_Lng, cursor: Screen_Coordinate) -> f64 {
		point := point_of(transform, location)
		return support.hypot(point.x - cursor.x, point.y - cursor.y)
	}
	cursor := sc(300.0, 200.0)
	grabbed := location_at_point(&transform, cursor, .Unwrapped)
	for _ in 0 ..< 40 {
		cursor = sc(cursor.x + 5.0, cursor.y + 3.0)
		drag(&transform, sc(5.0, 3.0), cursor)
		testing.expect(t, slip(&transform, grabbed, cursor) < 1e-6)
	}

	transform_jump_to(&transform, &Camera_Options{center = ll(10.0, 60.0)})
	regrabbed := location_at_point(&transform, cursor, .Unwrapped)
	for _ in 0 ..< 10 {
		cursor = sc(cursor.x - 5.0, cursor.y)
		drag(&transform, sc(-5.0, 0.0), cursor)
		testing.expect(t, slip(&transform, regrabbed, cursor) < 1e-6)
	}
	testing.expect(t, slip(&transform, grabbed, cursor) > 50.0)
}

// A zoom around a point beside the pole: with the bearing held the center's
// longitude swings towards the point's and the planet turns about the pole;
// with a free bearing the planet only grows around the
// point.
@(test)
camera__transform__tests__globe_gestures__free_bearing_zoom_around_the_pole_keeps_the_views_orientation :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	for free_bearing in ([?]bool{true, false}) {
		transform := globe(ll(89.0, 0.0), 1.0, 0.0, 0.0)
		defer transform_destroy(&transform)
		free_the_bearing(t, &transform, free_bearing)
		anchor := sc(520.0, 220.0)
		location := location_at_point(&transform, anchor, .Wrapped)
		beside := location_at_point(&transform, sc(anchor.x + 20.0, anchor.y), .Wrapped)
		transform_jump_to(&transform, &Camera_Options{zoom = 1.6, anchor = anchor})
		point := point_of(&transform, location)
		beside_point := point_of(&transform, beside)
		turn := mln_style.rad2deg(support.atan2(beside_point.y - point.y, beside_point.x - point.x))
		if free_bearing {
			testkit.expect_abs_diff_eq(t, anchor.x, point.x, epsilon = 1e-6)
			testkit.expect_abs_diff_eq(t, anchor.y, point.y, epsilon = 1e-6)
			testkit.expect_abs_diff_eq(t, 0.0, turn, epsilon = 0.5)
		} else {
			testing.expectf(t, abs(turn) > 10.0, "%v", turn)
		}
	}
}

// A fling over the pole with the bearing free turns the planet on about one
// axis: the center moves away from where it started at every frame, over the
// pole and down the far side, and the bearing turns round. With the bearing
// held it stops on the pole.
@(test)
camera__transform__tests__globe_gestures__free_bearing_fling_carries_on_over_the_pole :: proc(t: ^testing.T) {
	testkit.begin(t)
	for free_bearing in ([?]bool{true, false}) {
		transform := globe(ll(85.0, -100.0), 1.0, 0.0, 0.0)
		defer transform_destroy(&transform)
		free_the_bearing(t, &transform, free_bearing)
		start := surface_vector(center(&transform))
		begin := start_clock(&transform)
		move(&transform, sc(0.0, 400.0), linear_second())
		previous := 0.0
		for frame in 1 ..= 20 {
			transform_update_transitions(
				&transform,
				time.tick_add(begin, time.Duration(50 * frame) * time.Millisecond),
			)
			now := surface_vector(center(&transform))
			distance := support.acos(support.clamp_nan(linalg.dot(start, now), -1.0, 1.0))
			testing.expectf(t, distance >= previous - 1e-9, "frame %v", frame)
			previous = distance
		}
		if free_bearing {
			testing.expect(t, latitude_of(&transform) < 85.0)
			testkit.expect_abs_diff_eq(t, 80.0, longitude_of(&transform), epsilon = 1e-6)
			testkit.expect_abs_diff_eq(t, 180.0, abs(bearing_degrees(&transform)), epsilon = 1e-6)
		} else {
			testing.expect_value(t, latitude_of(&transform), 90.0)
			testkit.expect_abs_diff_eq(t, 0.0, bearing_degrees(&transform), epsilon = 1e-9)
		}
	}
}

// `turns` times around a circle of `radius` px that starts and ends at
// `start`, its points at most `step` px apart. In temp memory.
circles :: proc(start: Screen_Coordinate, radius, turns, step: f64) -> []Screen_Coordinate {
	steps := support.ceil(turns * math.TAU * radius / step)
	points := make([dynamic]Screen_Coordinate, context.temp_allocator)
	for i in 0 ..= support.saturating_cast(u32, steps) {
		angle := turns * math.TAU * f64(i) / steps
		sin, cos := support.sin_cos(angle)
		append(&points, sc(start.x - radius + radius * cos, start.y + radius * sin))
	}
	return points[:]
}

// The points along the lines from one corner to the next, at most `step` px
// apart. In temp memory.
polyline :: proc(corners: []Screen_Coordinate, step: f64) -> []Screen_Coordinate {
	points := make([dynamic]Screen_Coordinate, context.temp_allocator)
	append(&points, corners[0])
	for index in 0 ..< len(corners) - 1 {
		from, to := corners[index], corners[index + 1]
		steps := support.ceil(support.hypot(to.x - from.x, to.y - from.y) / step)
		for i in 1 ..= support.saturating_cast(u32, steps) {
			along := f64(i) / steps
			append(&points, sc(from.x + (to.x - from.x) * along, from.y + (to.y - from.y) * along))
		}
	}
	return points[:]
}

@(test)
camera__transform__tests__globe_gestures__free_bearing_drag_that_returns_to_its_start_returns_the_camera__case_1_mid_globe :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	path := circles(sc(480.0, 300.0), 80.0, 2.0, 6.0)
	free_bearing_drag_that_returns_to_its_start_returns_the_camera(t, ll(30.0, 20.0), 1.5, 0.0, path, nil)
}

@(test)
camera__transform__tests__globe_gestures__free_bearing_drag_that_returns_to_its_start_returns_the_camera__case_2_over_pole :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	path := polyline({sc(400.0, 250.0), sc(400.0, 450.0), sc(550.0, 450.0), sc(550.0, 250.0), sc(400.0, 250.0)}, 6.0)
	free_bearing_drag_that_returns_to_its_start_returns_the_camera(t, ll(80.0, -100.0), 1.0, 0.0, path, 89.0)
}

@(test)
camera__transform__tests__globe_gestures__free_bearing_drag_that_returns_to_its_start_returns_the_camera__case_3_from_pole :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	path := circles(sc(480.0, 300.0), 80.0, 2.0, 6.0)
	free_bearing_drag_that_returns_to_its_start_returns_the_camera(t, ll(90.0, 45.0), 1.5, 0.0, path, nil)
}

@(test)
camera__transform__tests__globe_gestures__free_bearing_drag_that_returns_to_its_start_returns_the_camera__case_4_pitched :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	path := circles(sc(460.0, 380.0), 60.0, 3.0, 6.0)
	free_bearing_drag_that_returns_to_its_start_returns_the_camera(t, ll(40.0, 30.0), 2.5, 40.0, path, nil)
}

// With a free bearing, a drag that comes back to where it started brings the
// camera back to where it was, bearing and all, around the middle of the
// planet, over a pole, from one and pitched; the location it grabbed stays under the
// cursor all the way.
free_bearing_drag_that_returns_to_its_start_returns_the_camera :: proc(
	t: ^testing.T,
	start: mln_style.Lat_Lng,
	zoom, pitch: f64,
	path: []Screen_Coordinate,
	north_of: Maybe(f64),
) {
	transform := globe(start, zoom, 0.0, pitch)
	defer transform_destroy(&transform)
	free_the_bearing(t, &transform, true)
	grabbed := location_at_point(&transform, path[0], .Wrapped)
	point := sc(330.0, 240.0)
	at_point := location_at_point(&transform, point, .Wrapped)
	northernmost := -90.0
	for index in 0 ..< len(path) - 1 {
		from, to := path[index], path[index + 1]
		drag(&transform, sc(to.x - from.x, to.y - from.y), to)
		held := point_of(&transform, grabbed)
		slip := support.hypot(held.x - to.x, held.y - to.y)
		testing.expectf(t, slip < 1e-6, "%v px", slip)
		northernmost = support.max_num(northernmost, latitude_of(&transform))
	}
	if latitude, has_latitude := north_of.?; has_latitude {
		testing.expectf(t, northernmost > latitude, "northernmost latitude %v", northernmost)
	}
	// The view is as it was: what was under a point is there again.
	// (Over a pole only the longitude and bearing together say so.)
	back := point_of(&transform, at_point)
	testing.expectf(t, support.hypot(back.x - point.x, back.y - point.y) < 1e-6, "%v", back)
	testkit.expect_abs_diff_eq(t, start.lat, latitude_of(&transform), epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, zoom, zoom_of(&transform), epsilon = 1e-6)
}

@(test)
camera__transform__tests__globe_gestures__free_bearing_glide_turns_about_the_axis_of_the_drag_it_carries_on__case_1_vertical :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	free_bearing_glide_turns_about_the_axis_of_the_drag_it_carries_on(t, sc(530.0, 300.0), sc(0.0, 600.0))
}

@(test)
camera__transform__tests__globe_gestures__free_bearing_glide_turns_about_the_axis_of_the_drag_it_carries_on__case_2_diagonal :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	free_bearing_glide_turns_about_the_axis_of_the_drag_it_carries_on(t, sc(450.0, 250.0), sc(400.0, 300.0))
}

// With a free bearing, a glide turns the planet about the axis that a drag at
// the point the pan held turns it about, not one for a drag at the view's
// center: the location on that axis stays where it is while the rest of the
// planet turns.
free_bearing_glide_turns_about_the_axis_of_the_drag_it_carries_on :: proc(
	t: ^testing.T,
	anchor, velocity: Screen_Coordinate,
) {
	transform := globe(ll(20.0, 0.0), 1.0, 0.0, 0.0)
	defer transform_destroy(&transform)
	free_the_bearing(t, &transform, true)
	// The axis of a drag at the anchor, across a pixel in the glide's
	// direction, and the end of it the camera sees.
	surface :: proc(transform: ^Transform, anchor, velocity: Screen_Coordinate, dt: f64) -> [3]f64 {
		speed := support.hypot(velocity.x, velocity.y)
		point := sc(anchor.x + velocity.x / speed * dt, anchor.y + velocity.y / speed * dt)
		return vertical_perspective_projection_screen_coordinate_to_surface(&transform.state.view, &point, 0.0)
	}
	axis := glam.d_vec3_normalize(
		linalg.cross(surface(&transform, anchor, velocity, -0.5), surface(&transform, anchor, velocity, 0.5)),
	)
	pole: mln_style.Lat_Lng
	has_pole := false
	for end in ([?][3]f64{axis, -axis}) {
		location, has_location := vertical_perspective_projection_surface_vector_to_lat_lng(end)
		testing.expect(t, has_location)
		if !transform_is_location_occluded(&transform, &location) {
			pole, has_pole = location, true
			break
		}
	}
	testing.expect(t, has_pole)
	pole_before := point_of(&transform, pole)
	grabbed := location_at_point(&transform, anchor, .Wrapped)

	momentum := Momentum_Plan {
		pan        = tests_glide(velocity, MOMENTUM_DECAY_DEFAULT),
		pan_anchor = anchor,
	}
	begin := start_clock(&transform)
	transform_start_momentum(&transform, &momentum, &Animation_Options{})
	transform_update_transitions(&transform, time.tick_add(begin, 3 * time.Second))
	testing.expect(t, !transform_in_transition(&transform))

	pole_after := point_of(&transform, pole)
	moved := point_of(&transform, grabbed)
	testing.expectf(t, support.hypot(moved.x - anchor.x, moved.y - anchor.y) > 20.0, "%v: %v", anchor, moved)
	testkit.expect_abs_diff_eq(t, pole_before.x, pole_after.x, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, pole_before.y, pole_after.y, epsilon = 1e-6)
}

// With a free bearing, a glide north over the pole turns the planet on over
// it and down the far side, the bearing turning round, rather than stopping
// on the pole or spinning around it.
@(test)
camera__transform__tests__globe_gestures__free_bearing_glide_carries_on_over_the_pole :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := globe(ll(80.0, -100.0), 1.0, 0.0, 0.0)
	defer transform_destroy(&transform)
	free_the_bearing(t, &transform, true)
	start := surface_vector(center(&transform))
	momentum := Momentum_Plan {
		pan        = tests_glide(sc(0.0, 3000.0), MOMENTUM_DECAY_DEFAULT),
		pan_anchor = sc(400.0, 300.0),
	}
	begin := start_clock(&transform)
	transform_start_momentum(&transform, &momentum, &Animation_Options{})
	previous := 0.0
	for frame in 1 ..= 200 {
		transform_update_transitions(&transform, time.tick_add(begin, time.Duration(16 * frame) * time.Millisecond))
		now := surface_vector(center(&transform))
		distance := support.acos(support.clamp_nan(linalg.dot(start, now), -1.0, 1.0))
		testing.expectf(t, distance >= previous - 1e-9, "frame %v", frame)
		previous = distance
	}
	testing.expect(t, !transform_in_transition(&transform))
	testing.expectf(t, latitude_of(&transform) < 80.0, "%v", center(&transform))
	testkit.expect_abs_diff_eq(t, 80.0, longitude_of(&transform), epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, 180.0, abs(bearing_degrees(&transform)), epsilon = 1e-6)
}

// How a turn or tilt around an anchor reaches the camera: one anchored
// command per step, or a momentum that takes a step a frame.
Turning :: enum {
	Commands,
	Momentum,
}

// What `turn_in_steps` turns and tilts the camera by in a step, in degrees.
Turning_Step :: struct {
	bearing: f64,
	pitch:   f64,
}

// Turns `transform` by `by.bearing` and tilts it by `by.pitch` degrees a step
// around `anchor`, for `steps` steps, calling `step` after each.
turn_in_steps :: proc(
	transform: ^Transform,
	turning: Turning,
	anchor: Screen_Coordinate,
	by: Turning_Step,
	steps: int,
	step: proc(transform: ^Transform, data: $D),
	data: D,
) {
	switch turning {
	case .Commands:
		for _ in 0 ..< steps {
			camera := Camera_Options {
				bearing = bearing_degrees(transform) + by.bearing,
				pitch   = pitch_degrees(transform) + by.pitch,
				anchor  = anchor,
			}
			transform_jump_to(transform, &camera)
			step(transform, data)
		}
	case .Momentum:
		// An even glide for one step more than it is sampled, so that no
		// sample is its last, partial frame.
		FRAME :: f64(1.0) / f64(60.0)
		// The nearest nanosecond.
		seconds :: proc(secs: f64) -> time.Duration {
			return time.Duration(support.saturating_cast(i64, support.round(secs * 1e9)))
		}
		part :: proc(speed: f64, duration: time.Duration, anchor: Screen_Coordinate) -> Anchored_Momentum {
			momentum := Anchored_Momentum {
				anchor = anchor,
			}
			if speed != 0.0 {
				momentum.glide = tests_glide(speed / FRAME, even(abs(speed) / FRAME, duration))
			}
			return momentum
		}
		duration := seconds(FRAME * f64(steps + 1))
		momentum := Momentum_Plan {
			bearing = part(by.bearing, duration, anchor),
			pitch   = part(by.pitch, duration, anchor),
		}
		start := start_clock(transform)
		transform_start_momentum(transform, &momentum, &Animation_Options{})
		for frame in 1 ..= steps {
			transform_update_transitions(transform, time.tick_add(start, seconds(FRAME * f64(frame))))
			step(transform, data)
		}
	}
}

// The angle in degrees between two locations, seen from the planet's center.
arc_degrees :: proc(a, b: mln_style.Lat_Lng) -> f64 {
	dot := linalg.dot(surface_vector(a), surface_vector(b))
	return math.to_degrees(f64(support.acos(support.clamp_nan(dot, -1.0, 1.0))))
}

// Turning or tilting around a point near the limb, or around one whose
// location no center could hold for long with the bearing fixed, moves the
// center by about as much each step as the step before, and never far:
// the camera doesn't stall and leap or shake back and forth.
@(test)
camera__transform__tests__globe_gestures__turning_around_a_point_near_the_rim_moves_the_center_smoothly :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// The name, center, zoom, pitch, anchor, bearing and pitch per step, and
	// whether the center moves, on a 512 by 512 globe whose disk is 163 pixels
	// across at zoom 1.
	Case :: struct {
		name:   string,
		center: mln_style.Lat_Lng,
		zoom:   f64,
		pitch:  f64,
		anchor: Screen_Coordinate,
		step:   Turning_Step,
		moves:  bool,
	}
	cases := [?]Case {
		{"turn at the rim", ll(0.0, 0.0), 1.0, 0.0, sc(256.0 + 130.0, 256.0), {2.0, 0.0}, false},
		{"turn toward the rim", ll(0.0, 0.0), 1.0, 0.0, sc(256.0 + 90.0, 256.0), {2.0, 0.0}, true},
		{"tilt toward the horizon", ll(0.0, 0.0), 2.0, 52.0, sc(256.0, 220.0), {0.0, 0.25}, true},
		{"turn near the pole", ll(60.0, 0.0), 1.5, 0.0, sc(300.0, 140.0), {2.0, 0.0}, false},
	}
	// What the closure captures.
	Captures :: struct {
		t:           ^testing.T,
		turning:     Turning,
		name:        string,
		last_center: mln_style.Lat_Lng,
		last_move:   Maybe(f64),
		total:       f64,
		index:       int,
	}
	for turning in Turning {
		for c in cases {
			transform := globe_of(512, 512, c.center, c.zoom, 0.0, c.pitch)
			defer transform_destroy(&transform)
			captures := Captures {
				t           = t,
				turning     = turning,
				name        = c.name,
				last_center = unwrapped_center(&transform),
			}
			turn_in_steps(&transform, turning, c.anchor, c.step, 30, proc(transform: ^Transform, env: ^Captures) {
					center_ := unwrapped_center(transform)
					moved := arc_degrees(env.last_center, center_)
					testing.expectf(
						env.t,
						moved < 1.0,
						"%v %s, step %v: moved %v",
						env.turning,
						env.name,
						env.index,
						moved,
					)
					if last_move, has_last_move := env.last_move.?; has_last_move {
						testing.expectf(
							env.t,
							abs(moved - last_move) < 0.1,
							"%v %s, step %v: moved %v after %v",
							env.turning,
							env.name,
							env.index,
							moved,
							last_move,
						)
					}
					env.last_center = center_
					env.last_move = moved
					env.total += moved
					env.index += 1
				}, &captures)
			// Inside the taper it still turns partly around the anchor.
			if c.moves {
				testing.expectf(t, captures.total > 0.5, "%v %s: moved %v in all", turning, c.name, captures.total)
			}
		}
	}
}

// A turn or tilt around a point where the planet faces the camera keeps that
// point's location under it.
@(test)
camera__transform__tests__globe_gestures__turning_around_a_point_facing_the_camera_keeps_it_in_place :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	Case :: struct {
		name: string,
		step: Turning_Step,
	}
	cases := [?]Case{{"turn", {2.0, 0.0}}, {"tilt", {0.0, 1.0}}, {"turn and tilt", {2.0, 1.0}}}
	// What the step reads.
	Captures :: struct {
		t:        ^testing.T,
		turning:  Turning,
		name:     string,
		location: mln_style.Lat_Lng,
		anchor:   Screen_Coordinate,
		index:    int,
	}
	for turning in Turning {
		for c in cases {
			anchor := sc(300.0, 200.0)
			transform := square_globe(ll(30.0, 10.0), 2.0)
			defer transform_destroy(&transform)
			captures := Captures {
				t        = t,
				turning  = turning,
				name     = c.name,
				location = location_at_point(&transform, anchor, .Wrapped),
				anchor   = anchor,
			}
			turn_in_steps(&transform, turning, anchor, c.step, 10, proc(transform: ^Transform, env: ^Captures) {
					point := point_of(transform, env.location)
					testing.expectf(
						env.t,
						abs(point.x - env.anchor.x) < 0.5 && abs(point.y - env.anchor.y) < 0.5,
						"%v %s, step %v: %v",
						env.turning,
						env.name,
						env.index,
						point,
					)
					env.index += 1
				}, &captures)
			moved := arc_degrees(ll(30.0, 10.0), unwrapped_center(&transform))
			// It turned around the anchor, not the view's center.
			testing.expectf(t, moved > 0.25, "%v %s: moved %v", turning, c.name, moved)
		}

		// Across a city the planet faces the camera up to the top of a
		// pitched view, where the ground is seen at a slant.
		transform := globe_of(512, 512, ll(48.0, 10.0), 12.0, 0.0, 60.0)
		defer transform_destroy(&transform)
		anchor := sc(256.0, 106.0)
		captures := Captures {
			t        = t,
			turning  = turning,
			location = location_at_point(&transform, anchor, .Wrapped),
			anchor   = anchor,
		}
		turn_in_steps(&transform, turning, anchor, {2.0, 0.0}, 10, proc(transform: ^Transform, env: ^Captures) {
				point := point_of(transform, env.location)
				testing.expectf(
					env.t,
					abs(point.x - env.anchor.x) < 0.5 && abs(point.y - env.anchor.y) < 0.5,
					"%v pitched city: %v",
					env.turning,
					point,
				)
			}, &captures)
	}
}

// At city zoom and extreme pitch on the globe, zooming near or above the
// spherical horizon stays bounded and decays smoothly in open sky, and
// twisting near the horizon slides smoothly to center instead of slinging
// thousands of ground pixels.
@(test)
camera__transform__tests__globe_gestures__city_zoom_at_extreme_pitch_on_globe_bounds_horizon_zoom_and_twist :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// Free it with `transform_destroy`.
	setup :: proc(t: ^testing.T, free_bearing: bool) -> Transform {
		transform := globe_of(800, 600, ll(48.0, 10.0), 12.0, 0.0, 0.0)
		err := limit(&transform, proc(limits: ^Camera_Limits) {
			limits.max_pitch = 85.0
		})
		testing.expect(t, err == nil)
		transform_jump_to(&transform, &Camera_Options{pitch = 85.0})
		free_the_bearing(t, &transform, free_bearing)
		return transform
	}
	ground_moved_px :: proc(before, after: ^Transform) -> f64 {
		view := &before.state.view
		from, to := unwrapped_center(before), unwrapped_center(after)
		return vertical_perspective_projection_surface_distance_pixels(view_globe_radius(view), &from, &to)
	}

	for free_bearing in ([?]bool{false, true}) {
		base := setup(t, free_bearing)
		defer transform_destroy(&base)
		// Find the spherical horizon row in screen coordinates (y down).
		horizon_y := 0.0
		for y in 0 ..< 600 {
			point := sc(400.0, f64(y))
			if vertical_perspective_projection_screen_coordinate_hits_globe(&base.state.view, &point, 0.0) {
				horizon_y = f64(y)
				break
			}
		}
		testing.expectf(t, horizon_y > 150.0 && horizon_y < 300.0, "horizon_y=%v", horizon_y)

		// Zooming in +1 at the horizon stays bounded (well below the ~4300 px
		// unconditioned jump) and decays to 0 in open sky.
		at_horizon := setup(t, free_bearing)
		defer transform_destroy(&at_horizon)
		transform_jump_to(&at_horizon, &Camera_Options{zoom = 13.0, anchor = sc(400.0, horizon_y + 1.0)})
		horizon_move := ground_moved_px(&base, &at_horizon)
		testing.expectf(
			t,
			horizon_move > 200.0 && horizon_move < 750.0,
			"free_bearing=%v: horizon +1 zoom moved %v px",
			free_bearing,
			horizon_move,
		)

		in_sky := setup(t, free_bearing)
		defer transform_destroy(&in_sky)
		transform_jump_to(&in_sky, &Camera_Options{zoom = 13.0, anchor = sc(400.0, 10.0)})
		sky_move := ground_moved_px(&base, &in_sky)
		testing.expectf(t, sky_move < 1.0, "free_bearing=%v: open sky zoom moved %v px", free_bearing, sky_move)

		// Twisting 10° near the horizon slides smoothly to center instead of
		// slinging ~1500 px sideways.
		twist := setup(t, free_bearing)
		defer transform_destroy(&twist)
		transform_jump_to(&twist, &Camera_Options{bearing = 10.0, anchor = sc(400.0, horizon_y + 2.0)})
		twist_move := ground_moved_px(&base, &twist)
		testing.expectf(t, twist_move < 1.0, "free_bearing=%v: horizon twist moved %v px", free_bearing, twist_move)
	}
}
