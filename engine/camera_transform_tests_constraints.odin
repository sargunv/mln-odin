#+test
#+private file
package mln_engine

import "base:runtime"
import "core:c/libc"
import "core:math"
import "core:testing"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import glam "mln:third_party/glam"

// The camera's limits: the values it ignores or clamps, its bounds, its
// constrain modes and its size.

nan_camera_values_change_nothing :: proc(t: ^testing.T, camera: Camera_Options) {
	camera := camera
	transform := fixed_sized(1, 1)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{zoom = 1.0, bearing = 2.0, pitch = 45.0})
	transform_jump_to(&transform, &camera)
	testing.expectf(t, mln_style.Lat_Lng{} == center(&transform), "%v", camera)
	testkit.expect_ulps_eq(t, 1.0, view_zoom(&transform.state.view))
	testkit.expect_ulps_eq(t, mln_style.deg2rad(2.0), view_bearing_rad(&transform.state.view))
	testkit.expect_ulps_eq(t, mln_style.deg2rad(45.0), view_pitch(&transform.state.view))
}

@(test)
camera__transform__tests__constraints__nan_camera_values_change_nothing__case_1_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	nan_camera_values_change_nothing(t, {zoom = math.nan_f64()})
}

@(test)
camera__transform__tests__constraints__nan_camera_values_change_nothing__case_2_zoom_with_center :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	nan_camera_values_change_nothing(t, {center = mln_style.Lat_Lng{}, zoom = math.nan_f64()})
}

@(test)
camera__transform__tests__constraints__nan_camera_values_change_nothing__case_3_bearing :: proc(t: ^testing.T) {
	testkit.begin(t)
	nan_camera_values_change_nothing(t, {bearing = math.nan_f64()})
}

@(test)
camera__transform__tests__constraints__nan_camera_values_change_nothing__case_4_pitch :: proc(t: ^testing.T) {
	testkit.begin(t)
	nan_camera_values_change_nothing(t, {pitch = math.nan_f64()})
}

// A jump or a flight past the maximum zoom lands on it, on a map a pixel
// wide too, where a flight's frames have no zoom of their own.
@(test)
camera__transform__tests__constraints__zoom_past_the_maximum_lands_on_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(1, 1)
	defer transform_destroy(&transform)
	max_zoom := transform.state.limits.max_zoom
	transform_jump_to(&transform, &Camera_Options{zoom = max_zoom + 0.1})
	testkit.expect_ulps_eq(t, max_zoom, view_zoom(&transform.state.view))

	for size in ([?]mln_style.Size{{1, 1}, {100, 100}}) {
		testing.expect(t, transform_resize(&transform, size) == nil)
		start := start_clock(&transform)
		transform_fly_to(
			&transform,
			&Camera_Options{center = ll(mln_style.LATITUDE_MAX, mln_style.LONGITUDE_MAX), zoom = max_zoom},
			&Animation_Options{},
			false,
		)
		run_to_end(&transform, start)
		testing.expect(t, !transform_in_transition(&transform))
		testing.expect(t, transform_state_is_valid(&transform.state))
		testkit.expect_ulps_eq(t, max_zoom, view_zoom(&transform.state.view))
	}
}

pitch_lands_within_its_limits :: proc(t: ^testing.T, min_, max_, requested, expected: f64) {
	transform := sized(1, 1)
	defer transform_destroy(&transform)
	range := [2]f64{min_, max_}
	err := limit(&transform, proc(limits: ^Camera_Limits, range: ^[2]f64) {
			limits.min_pitch = range[0]
			limits.max_pitch = range[1]
		}, &range)
	testing.expect(t, err == nil)
	transform_jump_to(&transform, &Camera_Options{pitch = requested})
	testkit.expect_ulps_eq(t, mln_style.deg2rad(expected), view_pitch(&transform.state.view))
}

@(test)
camera__transform__tests__constraints__pitch_lands_within_its_limits__case_1_above_maximum :: proc(t: ^testing.T) {
	testkit.begin(t)
	pitch_lands_within_its_limits(t, 0.0, 60.0, 70.0, 60.0)
}

@(test)
camera__transform__tests__constraints__pitch_lands_within_its_limits__case_2_at_maximum :: proc(t: ^testing.T) {
	testkit.begin(t)
	pitch_lands_within_its_limits(t, 0.0, 70.0, 70.0, 70.0)
}

@(test)
camera__transform__tests__constraints__pitch_lands_within_its_limits__case_3_lowered_maximum :: proc(t: ^testing.T) {
	testkit.begin(t)
	pitch_lands_within_its_limits(t, 0.0, 45.0, 60.0, 45.0)
}

@(test)
camera__transform__tests__constraints__pitch_lands_within_its_limits__case_4_at_minimum :: proc(t: ^testing.T) {
	testkit.begin(t)
	pitch_lands_within_its_limits(t, 0.0, 45.0, 0.0, 0.0)
}

@(test)
camera__transform__tests__constraints__pitch_lands_within_its_limits__case_5_negative_minimum :: proc(t: ^testing.T) {
	testkit.begin(t)
	pitch_lands_within_its_limits(t, -10.0, 45.0, -10.0, 0.0)
}

@(test)
camera__transform__tests__constraints__pitch_lands_within_its_limits__case_6_raised_minimum :: proc(t: ^testing.T) {
	testkit.begin(t)
	pitch_lands_within_its_limits(t, 15.0, 45.0, 0.0, 15.0)
}

@(test)
camera__transform__tests__constraints__pitch_lands_within_its_limits__case_7_locked_pitch :: proc(t: ^testing.T) {
	testkit.begin(t)
	pitch_lands_within_its_limits(t, 45.0, 45.0, 0.0, 45.0)
}

@(test)
camera__transform__tests__constraints__crossed_pitch_limits_are_refused :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(1, 1)
	defer transform_destroy(&transform)
	err := limit(&transform, proc(limits: ^Camera_Limits) {limits.min_pitch = 45.0})
	testing.expect(t, err == nil)
	err = limit(&transform, proc(limits: ^Camera_Limits) {limits.max_pitch = 10.0})
	testing.expect(t, err != nil)
	err = limit(&transform, proc(limits: ^Camera_Limits) {limits.max_pitch = 45.0})
	testing.expect(t, err == nil)
	err = limit(&transform, proc(limits: ^Camera_Limits) {limits.min_pitch = 60.0})
	testing.expect(t, err != nil)
	testkit.expect_ulps_eq(t, 45.0, transform.state.limits.min_pitch)
	testkit.expect_ulps_eq(t, 45.0, pitch_limit_max(transform.state.limits.max_pitch))
}

// Padding and a resize leave the pitch at its minimum: padding that moves
// the center down the view doesn't raise it.
@(test)
camera__transform__tests__constraints__padding_keeps_the_minimum_pitch :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		size:      u32,
		min_pitch: f64,
	}
	for c in ([?]Case{{1, 0.0}, {64, 0.0}, {64, 15.0}}) {
		size, min_pitch := c.size, c.min_pitch
		transform := sized(size, size)
		defer transform_destroy(&transform)
		err := limit(&transform, proc(limits: ^Camera_Limits, data: ^f64) {limits.min_pitch = data^}, &min_pitch)
		testing.expect(t, err == nil)
		transform_jump_to(&transform, &Camera_Options{center = ll(40.7128, -74.006), zoom = 9.5, pitch = min_pitch})
		for top in ([?]f64{28.0, 24.0}) {
			padding := insets(f64(size) * top, 392.0, 0.0, 0.0)
			transform_set_padding(&transform, &padding, .Center)
			testkit.expect_ulps_eq(t, mln_style.deg2rad(min_pitch), view_pitch(&transform.state.view))
		}
		testing.expect(t, transform_resize(&transform, {800, 600}) == nil)
		testkit.expect_ulps_eq(t, mln_style.deg2rad(min_pitch), view_pitch(&transform.state.view))
	}
}

// Both constrain modes stop the center at the world's top and bottom edges,
// keeping the center's longitude at each edge without wrapping `+180°` to
// `-180°`.
@(test)
camera__transform__tests__constraints__the_center_stops_at_the_worlds_edges :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		requested:           mln_style.Lat_Lng,
		latitude, longitude: f64,
	}
	world := mln_style.LAT_LNG_BOUNDS_WORLD
	cases := [?]Case {
		{world.sw, -mln_style.LATITUDE_MAX, -mln_style.LONGITUDE_MAX},
		{world.ne, mln_style.LATITUDE_MAX, mln_style.LONGITUDE_MAX},
	}
	for mode in ([?]Constrain_Mode{.Height_Only, .Width_And_Height}) {
		transform := transform_make(mode)
		defer transform_destroy(&transform)
		testing.expect(t, transform_resize(&transform, {2, 2}) == nil)
		for c in cases {
			transform_jump_to(&transform, &Camera_Options{center = c.requested, zoom = MAX_ZOOM})
			testkit.expect_abs_diff_eq(t, c.latitude, center(&transform).lat, epsilon = 1e-7)
			testkit.expect_abs_diff_eq(t, c.longitude, unwrapped_center(&transform).lon, epsilon = 1e-6)
		}
	}
}

// Under `.Width_And_Height`, flat jumps, pans, and eases past the east edge stop
// on the east wall rather than wrapping to the west wall; enabling the mode
// from another world copy keeps the visible meridian.
@(test)
camera__transform__tests__constraints__width_and_height_stops_at_the_east_wall_without_wrapping :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	width_and_height :: proc(limits: ^Camera_Limits) {
		limits.constrain_mode = .Width_And_Height
	}
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	testing.expect(t, limit(&transform, width_and_height) == nil)
	// At zoom 2 (world_size = 2048) with a 512 px viewport, the east wall is at +135°.
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 200.0), zoom = 2.0})
	longitude := unwrapped_center(&transform).lon
	testkit.expect_abs_diff_eq(t, 135.0, longitude, epsilon = 1e-6)

	// Dragging eastward against the east wall stays on the east wall.
	_, err := transform_move_by(&transform, &Screen_Coordinate{-400.0, 0.0}, &Animation_Options{})
	testing.expect(t, err == nil)
	longitude = unwrapped_center(&transform).lon
	testkit.expect_abs_diff_eq(t, 135.0, longitude, epsilon = 1e-6)

	// Easing eastward past 180° stays on the east wall throughout and at the end.
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 10.0), zoom = 2.0})
	start := start_clock(&transform)
	animation := linear_second()
	transform_ease_to(&transform, &Camera_Options{center = ll(0.0, 200.0)}, &animation)
	for frac in ([?]f64{0.25, 0.5, 0.9, 1.0}) {
		run_to(&transform, start, frac)
		testing.expectf(t, unwrapped_center(&transform).lon > 0.0, "frac %v", frac)
	}
	longitude = unwrapped_center(&transform).lon
	testkit.expect_abs_diff_eq(t, 135.0, longitude, epsilon = 1e-6)

	// Entering `.Width_And_Height` from another world copy keeps the visible meridian.
	from_copy := sized(512, 512)
	defer transform_destroy(&from_copy)
	transform_jump_to(&from_copy, &Camera_Options{center = ll(0.0, 370.0), zoom = 2.0})
	testing.expect(t, limit(&from_copy, width_and_height) == nil)
	longitude = unwrapped_center(&from_copy).lon
	testkit.expect_abs_diff_eq(t, 10.0, longitude, epsilon = 1e-6)
}

// A jump below a fractional minimum zoom lands on it, and the free camera
// stands over the center it asked for.
@(test)
camera__transform__tests__constraints__a_jump_below_a_fractional_minimum_zoom_keeps_its_center :: proc(t: ^testing.T) {
	testkit.begin(t)
	mercator_y := 0.5 - libc.log(libc.tan(math.PI / 4.0 + mln_style.deg2rad(10.0) / 2.0)) / (2.0 * math.PI)
	for min_zoom in ([?]f64{1.525_373_023_184_723, 1.55, 3.1, 6.2}) {
		min_zoom := min_zoom
		transform := sized(512, 512)
		defer transform_destroy(&transform)
		err := limit(&transform, proc(limits: ^Camera_Limits, data: ^f64) {limits.min_zoom = data^}, &min_zoom)
		testing.expect(t, err == nil)
		transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 0.0), zoom = min_zoom + 2.0})
		transform_jump_to(&transform, &Camera_Options{center = ll(10.0, 20.0), zoom = 0.0})
		testing.expect(t, transform_state_is_valid(&transform.state))
		testkit.expect_ulps_eq(t, min_zoom, view_zoom(&transform.state.view))
		position, has_position := view_free_camera_options(&transform.state.view).position.?
		testing.expect(t, has_position)
		testkit.expect_abs_diff_eq(t, f64(200.0) / f64(360.0), position[0], epsilon = 1e-12)
		testkit.expect_abs_diff_eq(t, mercator_y, position[1], epsilon = 1e-12)
	}
}

@(test)
camera__transform__tests__constraints__bounds_are_refused_when_empty_and_hold_a_single_location :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	san_francisco := ll(37.7749, -122.4194)
	transform := sized(1000, 1000)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{center = san_francisco, zoom = MAX_ZOOM})
	testing.expect(t, transform.state.limits.bounds == nil)
	err := limit(&transform, proc(limits: ^Camera_Limits) {limits.bounds = mln_style.lat_lng_bounds_empty()})
	testing.expect(t, err != nil)
	testing.expect(t, transform.state.limits.bounds == nil)

	err = limit(&transform, proc(limits: ^Camera_Limits, san_francisco: ^mln_style.Lat_Lng) {
			limits.bounds = mln_style.lat_lng_bounds_singleton(san_francisco^)
		}, &san_francisco)
	testing.expect(t, err == nil)
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 0.0)})
	at := center(&transform)
	testkit.expect_ulps_eq(t, san_francisco.lat, at.lat)
	testkit.expect_ulps_eq(t, san_francisco.lon, at.lon)
}

bounds_of_europe :: proc(limits: ^Camera_Limits) {
	limits.bounds = mln_style.lat_lng_bounds_hull(ll(40.0, -10.0), ll(70.0, 40.0))
}

constrain_screen :: proc(limits: ^Camera_Limits) {
	limits.constrain_mode = .Screen
}

constrain_screen_to_europe :: proc(limits: ^Camera_Limits) {
	bounds_of_europe(limits)
	constrain_screen(limits)
}

@(test)
camera__transform__tests__constraints__infinite_bounds_lift_the_bounds :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(1000, 1000)
	defer transform_destroy(&transform)
	testing.expect(t, limit(&transform, bounds_of_europe) == nil)
	err := limit(&transform, proc(limits: ^Camera_Limits) {limits.bounds = mln_style.LAT_LNG_BOUNDS_INFINITE})
	testing.expect(t, err == nil)
	testing.expect(t, transform.state.limits.bounds == nil)
}

// Bounds keep the center inside them, from wherever a jump asks for it, on
// either side of the antimeridian and across it: each case jumps to the
// first location of its bounds, then to the requested one. Bounds narrower
// than a full turn take a longitude in whichever copy, a whole turn east or
// west, is nearest them, so one inside them stays and one outside goes to
// the nearer edge; bounds a full turn wide keep the center in one world
// copy.
@(test)
camera__transform__tests__constraints__bounds_keep_the_center_inside :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		southwest, northeast, start, requested: mln_style.Lat_Lng,
		latitude, longitude:                    f64,
	}
	san_francisco := ll(37.7749, -122.4194)
	cases := [?]Case {
		// The southern half of the world.
		{ll(-90.0, -180.0), ll(0.0, 180.0), ll(-45.0, 0.0), san_francisco, 0.0, -122.4194},
		{ll(-90.0, -180.0), ll(0.0, 180.0), ll(-45.0, 0.0), ll(0.0, -200.0), 0.0, -180.0},
		{ll(-90.0, -180.0), ll(0.0, 180.0), ll(-45.0, 0.0), ll(0.0, 200.0), 0.0, -180.0},
		// The eastern half.
		{ll(-90.0, 0.0), ll(90.0, 180.0), ll(0.0, 90.0), san_francisco, 37.7749, -180.0},
		// The south-eastern quarter.
		{ll(-90.0, 0.0), ll(0.0, 180.0), ll(-45.0, 90.0), san_francisco, 0.0, -180.0},
		// North, across the antimeridian from 120 E to 120 W.
		{ll(0.0, 120.0), ll(90.0, 240.0), ll(45.0, 150.0), ll(45.0, 150.0), 45.0, 150.0},
		{ll(0.0, 120.0), ll(90.0, 240.0), ll(45.0, 150.0), ll(0.0, 140.0), 0.0, 140.0},
		{ll(0.0, 120.0), ll(90.0, 240.0), ll(45.0, 150.0), ll(-45.0, 150.0), 0.0, 150.0},
		{ll(0.0, 120.0), ll(90.0, 240.0), ll(45.0, 150.0), ll(45.0, 181.0), 45.0, -179.0},
		{ll(0.0, 120.0), ll(90.0, 240.0), ll(45.0, 150.0), ll(45.0, 250.0), 45.0, -120.0},
		{ll(0.0, 120.0), ll(90.0, 240.0), ll(45.0, 150.0), ll(45.0, 119.0), 45.0, 120.0},
		{ll(0.0, 120.0), ll(90.0, 240.0), ll(45.0, 150.0), ll(45.0, 241.0), 45.0, -120.0},
		{ll(0.0, 120.0), ll(90.0, 240.0), ll(45.0, 150.0), ll(45.0, -150.0), 45.0, -150.0},
		{ll(0.0, 120.0), ll(90.0, 240.0), ll(45.0, 150.0), ll(45.0, -10.0), 45.0, -120.0},
		// South, across the antimeridian from 120 E to 120 W, west of it.
		{ll(-90.0, -240.0), ll(0.0, -120.0), ll(-45.0, -150.0), ll(-45.0, -150.0), -45.0, -150.0},
		{ll(-90.0, -240.0), ll(0.0, -120.0), ll(-45.0, -150.0), ll(0.0, -160.0), 0.0, -160.0},
		{ll(-90.0, -240.0), ll(0.0, -120.0), ll(-45.0, -150.0), ll(45.0, -150.0), 0.0, -150.0},
		{ll(-90.0, -240.0), ll(0.0, -120.0), ll(-45.0, -150.0), ll(-45.0, -181.0), -45.0, 179.0},
		{ll(-90.0, -240.0), ll(0.0, -120.0), ll(-45.0, -150.0), ll(-45.0, -250.0), -45.0, 120.0},
		{ll(-90.0, -240.0), ll(0.0, -120.0), ll(-45.0, -150.0), ll(-45.0, -119.0), -45.0, -120.0},
		{ll(-90.0, -240.0), ll(0.0, -120.0), ll(-45.0, -150.0), ll(-45.0, -241.0), -45.0, 120.0},
		{ll(-90.0, -240.0), ll(0.0, -120.0), ll(-45.0, -150.0), ll(-45.0, 150.0), -45.0, 150.0},
		{ll(-90.0, -240.0), ll(0.0, -120.0), ll(-45.0, -150.0), ll(-45.0, 10.0), -45.0, 120.0},
	}
	for &c in cases {
		transform := sized(1000, 1000)
		defer transform_destroy(&transform)
		transform_jump_to(&transform, &Camera_Options{zoom = MAX_ZOOM})
		err := limit(&transform, proc(limits: ^Camera_Limits, case_: ^Case) {
				limits.bounds = mln_style.lat_lng_bounds_hull(case_.southwest, case_.northeast)
			}, &c)
		testing.expect(t, err == nil)
		transform_jump_to(&transform, &Camera_Options{center = c.start})
		transform_jump_to(&transform, &Camera_Options{center = c.requested})
		at := center(&transform)
		testkit.expect_abs_diff_eq(t, c.latitude, at.lat, epsilon = 1e-8)
		testing.expectf(
			t,
			abs(c.longitude - at.lon) < 1e-8,
			"%v in %v to %v: %v",
			c.requested,
			c.southwest,
			c.northeast,
			at,
		)
	}
}

// A wrapped center, as the map reports it, inside bounds across the
// antimeridian stays where it was asked for, whether the bounds hold the
// center or the whole screen: a jump lands on it, an ease heads straight
// for it, and a flight stays inside the bounds on its way there.
a_wrapped_center_inside_bounds_across_the_antimeridian_stays :: proc(t: ^testing.T, mode: Constrain_Mode) {
	target := Camera_Options {
		center = ll(0.0, -165.0),
		zoom   = 4.0,
	}
	start :: proc(t: ^testing.T, mode: Constrain_Mode) -> Transform {
		mode := mode
		transform := sized(512, 512)
		err := limit(&transform, proc(limits: ^Camera_Limits, mode: ^Constrain_Mode) {
				limits.constrain_mode = mode^
				limits.bounds = mln_style.lat_lng_bounds_hull(ll(-40.0, 170.0), ll(40.0, 210.0))
			}, &mode)
		testing.expect(t, err == nil)
		transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 185.0), zoom = 4.0})
		return transform
	}

	jumped := start(t, mode)
	defer transform_destroy(&jumped)
	transform_jump_to(&jumped, &target)
	longitude := unwrapped_center(&jumped).lon
	testkit.expect_abs_diff_eq(t, 195.0, longitude, epsilon = 1e-9)

	eased := start(t, mode)
	defer transform_destroy(&eased)
	clock := start_clock(&eased)
	animation := linear_second()
	transform_ease_to(&eased, &target, &animation)
	for eighth in 0 ..= 8 {
		k := f64(eighth) / 8.0
		run_to(&eased, clock, k)
		longitude = unwrapped_center(&eased).lon
		testkit.expect_abs_diff_eq(t, 185.0 + 10.0 * k, longitude, epsilon = 1e-3)
	}

	flown := start(t, mode)
	defer transform_destroy(&flown)
	clock = start_clock(&flown)
	transform_fly_to(&flown, &target, &Animation_Options{duration = 1 * time.Second}, false)
	for eighth in 0 ..= 8 {
		run_to(&flown, clock, f64(eighth) / 8.0)
		longitude = unwrapped_center(&flown).lon
		testing.expectf(t, longitude >= 170.0 && longitude <= 210.0, "%v flight at %v/8: %v", mode, eighth, longitude)
	}
	longitude = unwrapped_center(&flown).lon
	testkit.expect_abs_diff_eq(t, 195.0, longitude, epsilon = 1e-9)
}

@(test)
camera__transform__tests__constraints__a_wrapped_center_inside_bounds_across_the_antimeridian_stays__case_1_constrain_center :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_wrapped_center_inside_bounds_across_the_antimeridian_stays(t, .Height_Only)
}

@(test)
camera__transform__tests__constraints__a_wrapped_center_inside_bounds_across_the_antimeridian_stays__case_2_constrain_screen :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_wrapped_center_inside_bounds_across_the_antimeridian_stays(t, .Screen)
}

// A pan, immediate or animated, can't take the center past the edge of the
// bounds it stands on.
@(test)
camera__transform__tests__constraints__a_pan_at_the_edge_of_the_bounds_stays_there :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(1000, 1000)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{zoom = MAX_ZOOM})
	limited := limit(&transform, proc(limits: ^Camera_Limits) {
		limits.bounds = mln_style.lat_lng_bounds_hull(ll(0.0, 120.0), ll(90.0, 240.0))
	})
	testing.expect(t, limited == nil)
	Case :: struct {
		edge, offset, longitude: f64,
	}
	for c in ([?]Case{{119.0, -500.0, 120.0}, {241.0, 500.0, -120.0}}) {
		transform_jump_to(&transform, &Camera_Options{center = ll(45.0, c.edge)})
		_, err := transform_move_by(&transform, &Screen_Coordinate{c.offset, 0.0}, &Animation_Options{})
		testing.expect(t, err == nil)
		longitude := center(&transform).lon
		testkit.expect_abs_diff_eq(t, c.longitude, longitude, epsilon = 1e-4)

		transform_jump_to(&transform, &Camera_Options{center = ll(45.0, c.edge)})
		start := start_clock(&transform)
		_, err = transform_move_by(
			&transform,
			&Screen_Coordinate{c.offset, c.offset},
			&Animation_Options{duration = 1 * time.Second},
		)
		testing.expect(t, err == nil)
		for quarter in 0 ..= 4 {
			run_to(&transform, start, f64(quarter) / 4.0)
			longitude = center(&transform).lon
			testkit.expect_abs_diff_eq(t, c.longitude, longitude, epsilon = 1e-4)
		}
	}
}

// With the screen constrained to bounds, the zoom can't go below the one at
// which the bounds fill the view, wherever the center is; the width decides
// on a square view and the height on a tall one. Without the screen mode or
// bounds there is no such floor.
@(test)
camera__transform__tests__constraints__screen_bounds_set_a_floor_under_the_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	screen_floor :: proc(transform: ^Transform) -> (zoom: f64, ok: bool) {
		domain := transform_state_domain(&transform.state)
		return camera_domain_screen_floor(&domain)
	}
	transform := sized(500, 500)
	defer transform_destroy(&transform)
	expect_absent(t, screen_floor(&transform))
	testing.expect(t, limit(&transform, bounds_of_europe) == nil)
	expect_absent(t, screen_floor(&transform))
	testing.expect(t, limit(&transform, constrain_screen) == nil)
	Case :: struct {
		size:  mln_style.Size,
		floor: f64,
	}
	for c in ([?]Case{{{500, 500}, 2.81378}, {{500, 1000}, 3.65750}}) {
		testing.expect(t, transform_resize(&transform, c.size) == nil)
		min_zoom, has_floor := screen_floor(&transform)
		testing.expect(t, has_floor)
		testkit.expect_abs_diff_eq(t, min_zoom, c.floor, epsilon = 1e-4)
		for center in ([?]mln_style.Lat_Lng{ll(56.0, 11.0), ll(45.0, -5.0)}) {
			transform_ease_to(&transform, &Camera_Options{center = center, zoom = 1.0}, &Animation_Options{})
			testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), min_zoom, epsilon = 1e-9)
		}
	}
}

// With the screen constrained to bounds, a center that would show past
// them moves in until the view's edge meets theirs, beside an anchor too.
screen_bounds_keep_the_view_inside_them :: proc(
	t: ^testing.T,
	requested: mln_style.Lat_Lng,
	anchor: Maybe(Screen_Coordinate),
	latitude, longitude: f64,
) {
	transform := sized(500, 500)
	defer transform_destroy(&transform)
	testing.expect(t, limit(&transform, bounds_of_europe) == nil)
	testing.expect(t, limit(&transform, constrain_screen) == nil)
	transform_jump_to(&transform, &Camera_Options{center = ll(56.0, 11.0), zoom = 4.0})
	transform_ease_to(
		&transform,
		&Camera_Options{center = requested, anchor = anchor, zoom = 4.0},
		&Animation_Options{},
	)
	at := center(&transform)
	testing.expectf(
		t,
		abs(latitude - at.lat) < 1e-4 && abs(longitude - at.lon) < 1e-4,
		"%v around %v: %v",
		requested,
		anchor,
		at,
	)
}

@(test)
camera__transform__tests__constraints__screen_bounds_keep_the_view_inside_them__case_1_west :: proc(t: ^testing.T) {
	testkit.begin(t)
	screen_bounds_keep_the_view_inside_them(t, ll(56.0, -65.0), nil, 56.0, 0.98632)
}

@(test)
camera__transform__tests__constraints__screen_bounds_keep_the_view_inside_them__case_2_west_with_anchor :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	screen_bounds_keep_the_view_inside_them(t, ll(56.0, -65.0), sc(250.0, 250.0), 56.0, 0.98632)
}

@(test)
camera__transform__tests__constraints__screen_bounds_keep_the_view_inside_them__case_3_north :: proc(t: ^testing.T) {
	testkit.begin(t)
	screen_bounds_keep_the_view_inside_them(t, ll(80.0, 11.0), nil, 65.88603, 11.0)
}

@(test)
camera__transform__tests__constraints__screen_bounds_keep_the_view_inside_them__case_4_east :: proc(t: ^testing.T) {
	testkit.begin(t)
	screen_bounds_keep_the_view_inside_them(t, ll(56.0, 50.0), nil, 56.0, 29.01367)
}

@(test)
camera__transform__tests__constraints__screen_bounds_keep_the_view_inside_them__case_5_south :: proc(t: ^testing.T) {
	testkit.begin(t)
	screen_bounds_keep_the_view_inside_them(t, ll(30.0, 11.0), nil, 47.89217, 11.0)
}

@(test)
camera__transform__tests__constraints__an_anchor_cannot_pull_the_view_past_screen_bounds :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	err := limit(&transform, proc(limits: ^Camera_Limits) {
		limits.constrain_mode = .Screen
		limits.bounds = mln_style.lat_lng_bounds_hull(ll(-80.0, -90.0), ll(80.0, 90.0))
	})
	testing.expect(t, err == nil)
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 45.0), zoom = 2.0})
	transform_jump_to(&transform, &Camera_Options{anchor = sc(0.0, 256.0), zoom = 1.0})
	testkit.expect_abs_diff_eq(t, 0.0, center(&transform).lon, epsilon = 1e-9)
}

// An empty size is refused; a new size reports one camera change, the same
// size none.
@(test)
camera__transform__tests__constraints__a_resize_refuses_an_empty_size_and_reports_a_change_once :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := new_transform()
	defer transform_destroy(&transform)
	testing.expect(t, !transform_state_is_valid(&transform.state))
	for size in ([?]mln_style.Size{{}, {0, 65535}, {65535, 0}}) {
		testing.expectf(t, transform_resize(&transform, size) != nil, "%v", size)
	}
	testing.expect_value(t, len(take_changes(&transform)), 0)
	testing.expect(t, transform_resize(&transform, {65535, 65535}) == nil)
	testing.expect(t, transform_state_is_valid(&transform.state))
	testing.expect_value(t, len(take_changes(&transform)), 2)
	testing.expect(t, transform_resize(&transform, {65535, 65535}) == nil)
	testing.expect_value(t, len(take_changes(&transform)), 0)
}

// A resize while the screen is constrained to bounds stops the transition
// and constrains the camera to the new size at once: the whole view shows
// the inside of the bounds.
@(test)
camera__transform__tests__constraints__a_resize_under_screen_bounds_stops_the_transition :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(1000, 500)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{zoom = 7.0})
	testing.expect(t, limit(&transform, bounds_of_europe) == nil)
	testing.expect(t, limit(&transform, constrain_screen) == nil)
	start := start_clock(&transform)
	transform_ease_to(
		&transform,
		&Camera_Options{center = ll(56.0, 11.0), zoom = 1.0},
		&Animation_Options{duration = 1 * time.Second},
	)
	run_to(&transform, start, 0.25)
	testing.expect(t, transform_in_transition(&transform))

	testing.expect(t, transform_resize(&transform, {500, 1000}) == nil)
	testing.expect(t, !transform_in_transition(&transform))
	testkit.expect_abs_diff_eq(t, center(&transform).lon, 8.22103, epsilon = 1e-4)
	testkit.expect_abs_diff_eq(t, center(&transform).lat, 46.6905, epsilon = 1e-4)
	corners := [?]Screen_Coordinate{{0.0, 0.0}, {500.0, 0.0}, {0.0, 1000.0}, {500.0, 1000.0}}
	for &corner in corners {
		at, err := transform_screen_coordinate_to_lat_lng(&transform, &corner, .Wrapped)
		testing.expect(t, err == nil)
		latitude, longitude := at.lat, at.lon
		inside :=
			latitude >= f64(40.0) - f64(1e-6) &&
			latitude <= f64(70.0) + f64(1e-6) &&
			longitude >= f64(-10.0) - f64(1e-6) &&
			longitude <= f64(40.0) + f64(1e-6)
		testing.expectf(t, inside, "%v shows %v", corner, at)
	}
}

// Dynamic pitch ceiling scales with apparent zoom on both Mercator and globe
// projections, and zooming out while pitched pulls pitch down smoothly along
// the curve.
@(test)
camera__transform__tests__constraints__dynamic_pitch_curve_clamps_by_apparent_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	// Orbital zoom clamps pitch to 0°, street zoom allows 60°, mid-zoom sits
	// strictly in between.
	transform_jump_to(&transform, &Camera_Options{zoom = 2.0, pitch = 50.0})
	testkit.expect_abs_diff_eq(t, pitch_degrees(&transform), 0.0, epsilon = 1e-9)

	transform_jump_to(&transform, &Camera_Options{zoom = 16.0, pitch = 60.0})
	testkit.expect_abs_diff_eq(t, pitch_degrees(&transform), 60.0, epsilon = 1e-9)

	// Zooming out from street zoom clamps pitch down to the ceiling at z=10.
	expected_z10 := pitch_limit_at(PITCH_LIMIT_DEFAULT, 10.0)
	testing.expect(t, expected_z10 > 10.0 && expected_z10 < 55.0)
	transform_jump_to(&transform, &Camera_Options{zoom = 10.0})
	testkit.expect_abs_diff_eq(t, pitch_degrees(&transform), expected_z10, epsilon = 1e-6)

	// On the globe, apparent zoom is equator-normalized: at lat 60°, raw zoom
	// 9.0 has apparent zoom 10.0 (+1.0 adjustment), so it gets the same pitch
	// ceiling as zoom 10.0 at the equator.
	transform_set_projection(&transform, view_projection_vertical_perspective())
	transform_jump_to(&transform, &Camera_Options{center = ll(60.0, 0.0), zoom = 9.0, pitch = 60.0})
	projection := view_projection_vertical_perspective()
	defer view_projection_destroy(&projection)
	expected_globe := pitch_limit_at(
		PITCH_LIMIT_DEFAULT,
		f64(view_projection_apparent_zoom(&projection, Mercator_Zoom(9.0), 60.0)),
	)
	testkit.expect_abs_diff_eq(t, pitch_degrees(&transform), expected_globe, epsilon = 1e-6)
}

// A cross-continent flight between two pitched, rotated street views dips its
// pitch and locks bearing to north at the low-zoom apex and restores both on
// descent.
@(test)
camera__transform__tests__constraints__fly_to_dips_pitch_at_low_zoom_apex_and_restores_on_descent :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	transform_jump_to(
		&transform,
		&Camera_Options{center = ll(37.7749, -122.4194), zoom = 16.0, bearing = 45.0, pitch = 55.0},
	)
	testkit.expect_abs_diff_eq(t, pitch_degrees(&transform), 55.0, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 45.0, epsilon = 1e-9)

	start := start_clock(&transform)
	// Omit pitch and bearing so the destination inherits both while the arc
	// climbs out to orbital zoom across the country.
	transform_fly_to(
		&transform,
		&Camera_Options{center = ll(40.7128, -74.0060), zoom = 16.0},
		&Animation_Options{duration = 2 * time.Second},
		false,
	)

	min_pitch_seen := math.INF_F64
	min_zoom_seen := math.INF_F64
	saw_apex_locked := false
	saw_ascent_blend := false
	saw_descent_blend := false
	prev_bearing := bearing_degrees(&transform)
	max_bearing_step := f64(0.0)
	for step in 1 ..< 120 {
		elapsed := f64(step) / 60.0
		run_to(&transform, start, elapsed)
		z := view_zoom(&transform.state.view)
		p := pitch_degrees(&transform)
		b := bearing_degrees(&transform)
		ceiling := pitch_limit_at(PITCH_LIMIT_DEFAULT, z)
		testing.expectf(t, p <= ceiling + 1e-6, "step %v (z=%v): pitch %v exceeded ceiling %v", step, z, p, ceiling)
		if z < BEARING_LIMIT_DEFAULT_LOCKED_BELOW_ZOOM {
			testkit.expect_abs_diff_eq(t, b, 0.0, epsilon = 1e-6)
			saw_apex_locked = true
		} else if b > 1.0 && b < 44.0 {
			if saw_apex_locked {
				saw_descent_blend = true
			} else {
				saw_ascent_blend = true
			}
		}
		max_bearing_step = support.max_num(max_bearing_step, abs(b - prev_bearing))
		prev_bearing = b
		min_pitch_seen = support.min_num(min_pitch_seen, p)
		min_zoom_seen = support.min_num(min_zoom_seen, z)
	}
	testing.expectf(t, min_zoom_seen < 6.0, "flight should climb to low zoom, got %v", min_zoom_seen)
	testing.expectf(t, min_pitch_seen < 10.0, "pitch should dip at apex, got %v", min_pitch_seen)
	testing.expect(t, saw_apex_locked, "flight apex should cross below bearing lock threshold")
	testing.expect(
		t,
		saw_ascent_blend && saw_descent_blend,
		"flight should blend bearing smoothly on both sides of z=5.5",
	)
	testing.expectf(
		t,
		max_bearing_step < 25.0,
		"bearing should ease smoothly across z=5.5 instead of jumping, max step=%v",
		max_bearing_step,
	)

	run_to(&transform, start, 2.0)
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 16.0, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, pitch_degrees(&transform), 55.0, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 45.0, epsilon = 1e-6)

	// A straight flight staying above z=5.5 throughout (5.6 -> 6.2 at 45°)
	// must keep 45° on every frame with no band dip.
	stay_start := start_clock(&transform)
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 0.0), zoom = 5.6, bearing = 45.0})
	transform_fly_to(
		&transform,
		&Camera_Options{center = ll(0.0, 0.0), zoom = 6.2, bearing = 45.0},
		&Animation_Options{duration = 1 * time.Second},
		false,
	)
	for step in 1 ..= 10 {
		run_to(&transform, stay_start, f64(step) * 0.1)
		testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 45.0, epsilon = 1e-6)
	}

	// Even if a concurrent bearing-only ease takes `Camera_Field.Bearing` from an
	// active flight, frames at an apex below the lock threshold still lock bearing.
	transform_jump_to(&transform, &Camera_Options{center = ll(37.7749, -121.0), zoom = 16.0, bearing = 45.0})
	start2 := start_clock(&transform)
	transform_fly_to(
		&transform,
		&Camera_Options{center = ll(37.7749, -122.4194), zoom = 16.0},
		&Animation_Options{duration = 2 * time.Second},
		false,
	)
	transform_ease_to(&transform, &Camera_Options{bearing = 30.0}, &Animation_Options{duration = 2 * time.Second})
	for step in 1 ..< 20 {
		run_to(&transform, start2, f64(step) * 0.1)
		if view_zoom(&transform.state.view) < BEARING_LIMIT_DEFAULT_LOCKED_BELOW_ZOOM {
			testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 0.0, epsilon = 1e-6)
		}
	}
	run_to(&transform, start2, 2.0)
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 30.0, epsilon = 1e-6)
}

apply :: proc(t: ^testing.T, transform: ^Transform, delta: Camera_Delta, loc := #caller_location) {
	delta := delta
	_, err := transform_apply_camera_delta(transform, &delta)
	testing.expect_value(t, err, Camera_Error.None, loc = loc)
}

// Bearing locks below `min_zoom` on commands, eases smoothly back to the
// locked bearing when interactive zoom crosses below `min_zoom`, and applies
// hysteresis before unlocking interactive rotation again.
@(test)
camera__transform__tests__constraints__bearing_limit_locks_eases_back_and_applies_hysteresis :: proc(t: ^testing.T) {
	testkit.begin(t)
	default_bearing_limit :: proc(limits: ^Camera_Limits) {
		limits.bearing = BEARING_LIMIT_DEFAULT
	}

	transform := sized(512, 512)
	defer transform_destroy(&transform)
	// Command below default min_zoom (5.5) clamps bearing to 0°.
	transform_jump_to(&transform, &Camera_Options{zoom = 4.0, bearing = 45.0})
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 0.0, epsilon = 1e-9)

	// Command above min_zoom allows free bearing.
	transform_jump_to(&transform, &Camera_Options{zoom = 7.0, bearing = 45.0})
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 45.0, epsilon = 1e-9)

	// Interactive zoom-out below 5.5 triggers a smooth return ease toward 0°
	// instead of snapping instantaneously.
	start := start_clock(&transform)
	// z 7.0 -> 5.0
	apply(t, &transform, {scale = math.pow(f64(2.0), -2.0), phase = .Begin})
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 5.0, epsilon = 1e-6)
	// Mid-ease (at 250ms of ~600ms): bearing is moving toward 0° but not snapped yet.
	run_to(&transform, start, 0.25)
	mid_bearing := bearing_degrees(&transform)
	testing.expectf(t, mid_bearing > 1.0 && mid_bearing < 44.0, "expected smooth return ease, got %v", mid_bearing)
	run_to(&transform, start, 0.7)
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 0.0, epsilon = 1e-6)

	// With a hard lock and no resistance, the turn is either blocked or
	// applied in full. Zooming to 5.6 (above 5.5, below 5.5 + 0.25) keeps it locked.
	err := limit(&transform, proc(limits: ^Camera_Limits) {limits.elasticity = CAMERA_ELASTICITY_NONE})
	testing.expect(t, err == nil)
	testing.expect(t, transform_set_detents(&transform, CAMERA_DETENTS_NONE) == nil)
	// z 5.0 -> 5.6
	apply(t, &transform, {scale = math.pow(f64(2.0), 0.6), bearing = 30.0, phase = .Update})
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 0.0, epsilon = 1e-6)

	// Zooming past the hysteresis band (5.6 -> 6.0 > 5.75) unlocks rotation.
	// z 5.6 -> 6.0
	apply(t, &transform, {scale = math.pow(f64(2.0), 0.4), bearing = 30.0, phase = .End})
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 30.0, epsilon = 1e-6)

	// Always-locked bearing holds at every zoom level.
	err = limit(&transform, proc(limits: ^Camera_Limits) {limits.bearing = Bearing_Limit_Locked {
			bearing = 90.0,
		}})
	testing.expect(t, err == nil)
	transform_jump_to(&transform, &Camera_Options{zoom = 15.0, bearing = 15.0})
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 90.0, epsilon = 1e-9)

	// Absolute gesture updates follow the same return-ease and hysteresis rules.
	testing.expect(t, limit(&transform, default_bearing_limit) == nil)
	transform_jump_to(&transform, &Camera_Options{zoom = 7.0, bearing = 45.0})
	g_start := start_clock(&transform)
	transform_update_camera(&transform, &Camera_Update{mode = .Jump, camera = {zoom = 5.0}, phase = .Update})
	run_to(&transform, g_start, 0.7)
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 0.0, epsilon = 1e-6)
	// Rotation in the hysteresis band (5.6 < 5.75) is ignored on absolute gestures too.
	transform_update_camera(
		&transform,
		&Camera_Update{mode = .Jump, camera = {zoom = 5.6, bearing = 25.0}, phase = .End},
	)
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 0.0, epsilon = 1e-6)

	// Installing a bearing limit while an earlier bearing ease is already in
	// flight at low zoom keeps the composed frames locked to north.
	err = limit(&transform, proc(limits: ^Camera_Limits) {limits.bearing = Bearing_Limit_Free{}})
	testing.expect(t, err == nil)
	transform_jump_to(&transform, &Camera_Options{zoom = 5.0, bearing = 0.0})
	s10_start := start_clock(&transform)
	transform_ease_to(&transform, &Camera_Options{bearing = 45.0}, &Animation_Options{duration = 1 * time.Second})
	testing.expect(t, limit(&transform, default_bearing_limit) == nil)
	run_to(&transform, s10_start, 0.5)
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 0.0, epsilon = 1e-6)
	run_to(&transform, s10_start, 1.0)
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 0.0, epsilon = 1e-6)
}

// A glide by friction with a half-life of 200 ms that stops at `stop_speed` and
// glides at most `max_distance`, else as `MOMENTUM_DECAY_DEFAULT`.
short_decay :: proc(stop_speed, max_distance: f64) -> Momentum_Decay {
	decay := friction(200 * time.Millisecond, stop_speed)
	decay.max_distance = max_distance
	return decay
}

// A zoom momentum glide crossing below the bearing-lock threshold while an
// earlier bearing ease is running starts the return ease safely after all
// momentum write-backs complete, without corrupting transition indices.
@(test)
camera__transform__tests__constraints__zoom_glide_crossing_bearing_lock_with_concurrent_bearing_ease_completes_cleanly :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{zoom = 6.0, bearing = 40.0})
	start := start_clock(&transform)
	// Earlier bearing ease sits at index 0.
	transform_ease_to(&transform, &Camera_Options{bearing = 80.0}, &Animation_Options{duration = 2 * time.Second})
	// Zoom-out momentum glide sits at index 1 and crosses below 5.5.
	momentum: Momentum_Plan
	momentum.zoom.glide = Momentum_Glide(f64) {
		velocity = -6.0,
		decay    = short_decay(0.05, 3.0),
	}
	transform_start_momentum(&transform, &momentum, &Animation_Options{})

	for step in 1 ..= 20 {
		run_to(&transform, start, f64(step) * 0.1)
	}
	zoom := view_zoom(&transform.state.view)
	testing.expectf(t, zoom < 5.5, "zoom glide should cross below 5.5, got %v", zoom)
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 0.0, epsilon = 1e-6)
}

// On the globe, `Globe_Pan_Mode.Trackball` turns the bearing only when
// `Bearing_Limit` allows free bearing at the current apparent zoom; otherwise
// it falls back to `.Turntable`.
@(test)
camera__transform__tests__constraints__globe_trackball_respects_bearing_limit :: proc(t: ^testing.T) {
	testkit.begin(t)
	drag_globe :: proc(t: ^testing.T, bearing_limit: Bearing_Limit) -> f64 {
		bearing_limit := bearing_limit
		transform := sized(512, 512)
		defer transform_destroy(&transform)
		transform_set_projection(&transform, view_projection_vertical_perspective())
		limited := limit(&transform, proc(limits: ^Camera_Limits, bearing_limit: ^Bearing_Limit) {
				limits.globe_pan_mode = .Trackball
				limits.bearing = bearing_limit^
			}, &bearing_limit)
		testing.expect(t, limited == nil)
		transform_jump_to(&transform, &Camera_Options{center = ll(40.0, 0.0), zoom = 1.5})
		_, err := transform_move_by_with_anchor(
			&transform,
			&Screen_Coordinate{60.0, 40.0},
			sc(300.0, 220.0),
			&Animation_Options{},
		)
		testing.expect(t, err == nil)
		return bearing_degrees(&transform)
	}

	testkit.expect_abs_diff_eq(t, drag_globe(t, BEARING_LIMIT_DEFAULT), 0.0, epsilon = 1e-9)
	testing.expect(
		t,
		abs(drag_globe(t, Bearing_Limit_Free{})) > 0.5,
		"trackball should turn bearing when bearing is free",
	)
}

// `transform_set_free_camera_options` enforces the dynamic pitch ceiling and
// bearing limit at the landed zoom.
@(test)
camera__transform__tests__constraints__free_camera_enforces_dynamic_pitch_and_bearing_limits :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	// High altitude (low zoom ~ 1.0) with 45° pitch and 30° bearing requested.
	orientation := glam.d_quat_mul_quat(
		glam.d_quat_from_axis_angle({0, 0, 1}, mln_style.deg2rad(-30.0)),
		glam.d_quat_from_axis_angle({1, 0, 0}, mln_style.deg2rad(45.0)),
	)
	transform_set_free_camera_options(
		&transform,
		&Free_Camera_Options{position = [3]f64{0.5, 0.5, 0.5}, orientation = orientation},
	)
	testing.expect(t, view_zoom(&transform.state.view) < 3.0)
	testkit.expect_abs_diff_eq(t, pitch_degrees(&transform), 0.0, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 0.0, epsilon = 1e-6)
}

// An animated absolute gesture zooming across the bearing-lock threshold with
// bearing omitted starts the smooth 300 ms return ease on crossing instead of
// snapping north on the first frame below the threshold.
@(test)
camera__transform__tests__constraints__animated_gesture_crossing_bearing_lock_eases_back_instead_of_snapping :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{zoom = 7.0, bearing = 45.0})

	start := start_clock(&transform)
	transform_update_camera(
		&transform,
		&Camera_Update {
			mode = .Ease,
			camera = {zoom = 5.0},
			animation = {duration = 400 * time.Millisecond, easing = mln_style.unit_bezier_make(0.0, 0.0, 1.0, 1.0)},
			phase = .Begin,
		},
	)

	// At 320 ms (80% of 400 ms linear ease), zoom is 5.4 (< 5.5): bearing has
	// NOT snapped to 0° on the crossing frame, and the return ease has started.
	run_to(&transform, start, 0.32)
	zoom := view_zoom(&transform.state.view)
	testing.expectf(t, zoom < 5.5, "expected zoom < 5.5, got %v", zoom)
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 45.0, epsilon = 1e-6)

	// 250 ms later (at 570 ms), the return ease is partway toward 0°.
	run_to(&transform, start, 0.57)
	mid := bearing_degrees(&transform)
	testing.expectf(t, mid > 1.0 && mid < 44.0, "expected smooth bearing return, got %v", mid)

	// After the ~600 ms return ease completes (at 950 ms), bearing rests at 0°.
	run_to(&transform, start, 0.95)
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 0.0, epsilon = 1e-6)
}

// On the globe, an absolute gesture panning from high latitude to the equator
// with zoom omitted preserves apparent size by adjusting zoom upward; its
// bearing filter and timed ease/flight target clamping both evaluate against
// that resolved target zoom and latitude.
absolute_globe_gesture_evaluates_bearing_lock_at_resolved_target_zoom :: proc(
	t: ^testing.T,
	mode: Camera_Update_Mode,
) {
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	transform_set_projection(&transform, view_projection_vertical_perspective())
	// At 60° latitude, z=5.2 has apparent zoom 6.2 (> 5.5). Panning to the
	// equator with zoom omitted adjusts target zoom to 6.2, so 45° bearing
	// stays legal on `.Jump`, timed `.Ease`, and `.Fly` alike.
	transform_jump_to(&transform, &Camera_Options{center = ll(60.0, 0.0), zoom = 5.2, bearing = 0.0})
	start := start_clock(&transform)
	transform_update_camera(
		&transform,
		&Camera_Update {
			mode = mode,
			camera = {center = ll(0.0, 0.0), bearing = 45.0},
			animation = {duration = 400 * time.Millisecond},
			phase = .Update,
		},
	)
	run_to(&transform, start, 0.5)
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 6.2, epsilon = 1e-2)
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 45.0, epsilon = 1e-6)
}

@(test)
camera__transform__tests__constraints__absolute_globe_gesture_evaluates_bearing_lock_at_resolved_target_zoom__case_1_jump :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	absolute_globe_gesture_evaluates_bearing_lock_at_resolved_target_zoom(t, .Jump)
}

@(test)
camera__transform__tests__constraints__absolute_globe_gesture_evaluates_bearing_lock_at_resolved_target_zoom__case_2_ease :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	absolute_globe_gesture_evaluates_bearing_lock_at_resolved_target_zoom(t, .Ease)
}

@(test)
camera__transform__tests__constraints__absolute_globe_gesture_evaluates_bearing_lock_at_resolved_target_zoom__case_3_flight :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	absolute_globe_gesture_evaluates_bearing_lock_at_resolved_target_zoom(t, .Fly)
}

// A flight whose bearing passes opposite the locked bearing (±180° vs 0°)
// inside a blend band stays continuous without jumping across the ±π wrap cut.
@(test)
camera__transform__tests__constraints__flight_bearing_blend_is_continuous_across_antipodal_angle :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 0.0), zoom = 7.0, bearing = 175.0})
	start := start_clock(&transform)
	transform_fly_to(
		&transform,
		&Camera_Options{center = ll(0.0, 10.0), zoom = 7.0, bearing = -145.0},
		&Animation_Options{duration = 2 * time.Second},
		false,
	)
	prev := bearing_degrees(&transform)
	max_step := f64(0.0)
	for step in 1 ..= 1000 {
		run_to(&transform, start, f64(step) * 0.002)
		curr := bearing_degrees(&transform)
		diff := abs(mln_style.wrap(curr - prev, -180.0, 180.0))
		max_step = support.max_num(max_step, diff)
		prev = curr
	}
	testing.expectf(t, max_step < 6.0, "bearing jumped across ±180° during flight blend: max_step=%v°", max_step)
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), -145.0, epsilon = 1e-6)
}

// Pan-only globe momentum toward the equator when `max_zoom` caps latitude
// compensation reduces apparent zoom and enforces the dynamic pitch ceiling.
@(test)
camera__transform__tests__constraints__globe_pan_momentum_enforces_dynamic_pitch_limit :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	transform_set_projection(&transform, view_projection_vertical_perspective())
	err := limit(&transform, proc(limits: ^Camera_Limits) {
		limits.max_zoom = 5.0
		limits.bearing = Bearing_Limit_Free{}
		limits.max_pitch = Pitch_Limit_Curve {
			low_zoom   = 5.0,
			high_zoom  = 6.0,
			low_pitch  = 0.0,
			high_pitch = 60.0,
			curve      = mln_style.CUBIC_BEZIER_INTERPOLATOR_EASE_IN_OUT,
		}
	})
	testing.expect(t, err == nil)
	// At lat=60°, z=5.0 has apparent zoom 6.0, so 60° pitch is legal.
	transform_jump_to(&transform, &Camera_Options{center = ll(60.0, 0.0), zoom = 5.0, pitch = 60.0})
	testkit.expect_abs_diff_eq(t, pitch_degrees(&transform), 60.0, epsilon = 1e-6)

	start := start_clock(&transform)
	// Pan southward toward the equator (negative screen dy moves center south).
	momentum := panning(sc(0.0, -3000.0), short_decay(1.0, 3000.0))
	transform_start_momentum(&transform, &momentum, &Animation_Options{})
	for step in 1 ..= 20 {
		run_to(&transform, start, f64(step) * 0.1)
	}
	view := &transform.state.view
	lat := view_center(view, .Unwrapped).lat
	testing.expectf(t, lat < 55.0, "expected southward globe pan, got lat=%v", lat)
	max_pitch_deg := camera_limits_max_pitch_at(&transform.state.limits, f64(view_apparent_zoom(view)))
	testing.expectf(
		t,
		max_pitch_deg < 59.0,
		"expected apparent zoom drop to tighten pitch ceiling, got %v",
		max_pitch_deg,
	)
	testing.expectf(
		t,
		pitch_degrees(&transform) <= max_pitch_deg + 1e-6,
		"pitch %v exceeded dynamic ceiling %v at lat=%v",
		pitch_degrees(&transform),
		max_pitch_deg,
		lat,
	)
}

// A short center-only flight whose arc never dips below the dynamic pitch
// ceiling leaves an independent running pitch animation alone.
@(test)
camera__transform__tests__constraints__short_flight_above_pitch_ceiling_preserves_independent_pitch_ease :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 0.0), zoom = 16.0, pitch = 10.0})
	start := start_clock(&transform)
	transform_ease_to(&transform, &Camera_Options{pitch = 50.0}, &Animation_Options{duration = 1 * time.Second})
	run_to(&transform, start, 0.25)
	mid_pitch := pitch_degrees(&transform)
	testing.expectf(t, mid_pitch > 12.0 && mid_pitch < 48.0, "expected pitch ease mid-flight, got %v", mid_pitch)

	// Short center-only flight (~0.001° ≈ 15 px at z16): apex stays well above
	// the z16 pitch ceiling, so the flight should not claim `Camera_Field.Pitch`.
	transform_fly_to(
		&transform,
		&Camera_Options{center = ll(0.0, 0.001)},
		&Animation_Options{duration = 500 * time.Millisecond},
		false,
	)
	run_to(&transform, start, 1.1)
	testkit.expect_abs_diff_eq(t, pitch_degrees(&transform), 50.0, epsilon = 1e-6)
	longitude := view_center(&transform.state.view, .Unwrapped).lon
	testkit.expect_abs_diff_eq(t, longitude, 0.001, epsilon = 1e-5)
}

by_zoom :: proc(
	resolve: proc(env: rawptr, zoom: f64, allocator: runtime.Allocator) -> View_Projection,
) -> Projection_Resolver {
	return Projection_Resolver_By_Zoom(support.arc_closure_from_proc(resolve))
}

// A zero-duration `transform_update_camera` switching from Mercator to globe
// syncs the destination projection before clamping pitch so high-latitude globe
// apparent zoom permits the requested pitch.
@(test)
camera__transform__tests__constraints__immediate_update_camera_syncs_projection_before_clamping_pitch :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	transform_set_projection(
		&transform,
		by_zoom(proc(env: rawptr, zoom: f64, allocator: runtime.Allocator) -> View_Projection {
				return view_projection_vertical_perspective() if zoom < 5.0 else view_projection_mercator()
			}),
	)
	err := limit(&transform, proc(limits: ^Camera_Limits) {
		limits.max_pitch = Pitch_Limit_Curve {
			low_zoom   = 5.0,
			high_zoom  = 6.0,
			low_pitch  = 0.0,
			high_pitch = 60.0,
			curve      = mln_style.CUBIC_BEZIER_INTERPOLATOR_LINEAR,
		}
	})
	testing.expect(t, err == nil)
	transform_jump_to(&transform, &Camera_Options{center = ll(60.0, 0.0), zoom = 6.0, pitch = 0.0})
	testing.expect(t, !view_is_globe(&transform.state.view))

	// Jumping to z=4.9 at lat=60° switches to globe (apparent zoom ≈ 5.9,
	// pitch ceiling ≈ 54°), so pitch=30° must be preserved.
	transform_update_camera(
		&transform,
		&Camera_Update {
			mode = .Jump,
			camera = {center = ll(60.0, 0.0), zoom = 4.9, pitch = 30.0},
			animation = {},
			phase = .None,
		},
	)
	testing.expect(t, view_is_globe(&transform.state.view))
	testkit.expect_abs_diff_eq(t, pitch_degrees(&transform), 30.0, epsilon = 1e-6)
}

// Pinching out past `min_zoom` evaluates bearing lock against the clamped
// landing zoom so simultaneous rotation still works when `min_zoom` is above
// the bearing lock threshold.
@(test)
camera__transform__tests__constraints__delta_zoom_below_min_zoom_preserves_rotation_when_clamped_zoom_is_free :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	err := limit(&transform, proc(limits: ^Camera_Limits) {
		limits.min_zoom = 6.0
		limits.elasticity = CAMERA_ELASTICITY_NONE
	})
	testing.expect(t, err == nil)
	testing.expect(t, transform_set_detents(&transform, CAMERA_DETENTS_NONE) == nil)
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 0.0), zoom = 6.0, bearing = 0.0})

	apply(t, &transform, {scale = 0.5, bearing = 15.0, phase = .Update})
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 6.0, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 15.0, epsilon = 1e-6)
}

// On the globe with geographic bounds outside `Constrain_Mode.Screen`, both
// immediate jumps and timed eases clamp pitch against the spatially
// constrained landing latitude rather than the requested latitude.
@(test)
camera__transform__tests__constraints__bounded_globe_jump_and_ease_clamp_pitch_at_constrained_latitude :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	for animated in ([?]bool{false, true}) {
		transform := sized(512, 512)
		defer transform_destroy(&transform)
		transform_set_projection(&transform, view_projection_vertical_perspective())
		err := limit(&transform, proc(limits: ^Camera_Limits) {
			limits.bounds = mln_style.lat_lng_bounds_hull(ll(-1.0, -10.0), ll(1.0, 10.0))
			limits.constrain_mode = .Height_Only
			limits.max_pitch = Pitch_Limit_Curve {
				low_zoom   = 5.0,
				high_zoom  = 6.0,
				low_pitch  = 0.0,
				high_pitch = 60.0,
				curve      = mln_style.CUBIC_BEZIER_INTERPOLATOR_LINEAR,
			}
		})
		testing.expect(t, err == nil)

		target := Camera_Options {
			center = ll(60.0, 0.0),
			zoom   = 5.0,
			pitch  = 60.0,
		}
		if animated {
			start := start_clock(&transform)
			transform_ease_to(&transform, &target, &Animation_Options{duration = 300 * time.Millisecond})
			run_to(&transform, start, 0.3)
		} else {
			transform_jump_to(&transform, &target)
		}
		view := &transform.state.view
		lat := view_center(view, .Unwrapped).lat
		testing.expectf(t, abs(lat) <= f64(1.0) + f64(1e-6), "expected constrained latitude, got %v", lat)
		max_pitch_deg := camera_limits_max_pitch_at(&transform.state.limits, f64(view_apparent_zoom(view)))
		testing.expectf(
			t,
			pitch_degrees(&transform) <= max_pitch_deg + 1e-6,
			"animated=%v: pitch %v exceeded constrained ceiling %v at lat=%v",
			animated,
			pitch_degrees(&transform),
			max_pitch_deg,
			lat,
		)
	}
}

// Zoom momentum crossing from globe to Mercator reconstrains a high-latitude
// globe center into Mercator's valid viewport instead of leaving it outside
// the Mercator world.
@(test)
camera__transform__tests__constraints__zoom_momentum_crossing_globe_to_mercator_reconstrains_high_latitude :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	transform_set_projection(
		&transform,
		by_zoom(proc(env: rawptr, zoom: f64, allocator: runtime.Allocator) -> View_Projection {
				return view_projection_vertical_perspective() if zoom < 2.0 else view_projection_mercator()
			}),
	)
	transform_jump_to(&transform, &Camera_Options{center = ll(87.0, 0.0), zoom = 1.9})
	testing.expect(t, view_is_globe(&transform.state.view))
	testing.expect(t, view_center(&transform.state.view, .Unwrapped).lat > 85.0)

	start := start_clock(&transform)
	momentum := Momentum_Plan {
		zoom = {glide = Momentum_Glide(f64){velocity = 4.0, decay = short_decay(0.05, 2.0)}},
	}
	transform_start_momentum(&transform, &momentum, &Animation_Options{})
	for step in 1 ..= 20 {
		run_to(&transform, start, f64(step) * 0.05)
	}
	testing.expect(t, !view_is_globe(&transform.state.view), "expected momentum to cross into Mercator")
	lat := view_center(&transform.state.view, .Unwrapped).lat
	testing.expectf(t, lat < 85.0, "expected Mercator Height_Only constraint on latitude, got %v", lat)
}

// Anchored pitch and bearing momentum on the globe recheck dynamic limits after
// holding the anchor moves the center toward lower latitudes.
@(test)
camera__transform__tests__constraints__anchored_pivot_momentum_enforces_dynamic_pitch_limit :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	transform_set_projection(&transform, view_projection_vertical_perspective())
	err := limit(&transform, proc(limits: ^Camera_Limits) {
		limits.max_zoom = 5.0
		limits.bearing = Bearing_Limit_Free{}
		limits.max_pitch = Pitch_Limit_Curve {
			low_zoom   = 5.5,
			high_zoom  = 6.0,
			low_pitch  = 0.0,
			high_pitch = 60.0,
			curve      = mln_style.CUBIC_BEZIER_INTERPOLATOR_LINEAR,
		}
		limits.elasticity = CAMERA_ELASTICITY_NONE
	})
	testing.expect(t, err == nil)
	// At lat=60°, z=5.0 has apparent zoom 6.0 (ceiling 60°). Pivoting around a
	// northern screen point pulls the center south, reducing apparent zoom.
	transform_jump_to(&transform, &Camera_Options{center = ll(60.0, 0.0), zoom = 5.0, pitch = 30.0})
	start := start_clock(&transform)
	momentum := Momentum_Plan {
		pitch = {
			anchor = sc(256.0, 120.0),
			glide = Momentum_Glide(f64){velocity = 120.0, decay = short_decay(1.0, 60.0)},
		},
	}
	transform_start_momentum(&transform, &momentum, &Animation_Options{})
	for step in 1 ..= 20 {
		run_to(&transform, start, f64(step) * 0.05)
		max_pitch_deg := camera_limits_max_pitch_at(
			&transform.state.limits,
			f64(view_apparent_zoom(&transform.state.view)),
		)
		testing.expectf(
			t,
			pitch_degrees(&transform) <= max_pitch_deg + 1e-6,
			"step %v: pitch %v exceeded dynamic ceiling %v",
			step,
			pitch_degrees(&transform),
			max_pitch_deg,
		)
	}
}

// Zooming back into the unlocked band while the interactive return-to-north
// ease is still running cancels it instead of continuing to pull north.
@(test)
camera__transform__tests__constraints__zooming_back_above_hysteresis_cancels_bearing_return_ease :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{zoom = 7.0, bearing = 90.0})
	start := start_clock(&transform)
	// z 7.0 -> 5.0
	apply(t, &transform, {scale = math.pow(f64(2.0), -2.0), phase = .Begin})
	// Advance partway through the ~700 ms return ease.
	run_to(&transform, start, 0.25)
	mid := bearing_degrees(&transform)
	testing.expectf(t, mid > 20.0 && mid < 85.0, "expected bearing mid-return, got %v", mid)

	// Zoom back above 5.5 + 0.25: the return ease cancels and bearing stays put.
	// z 5.0 -> 6.0
	apply(t, &transform, {scale = math.pow(f64(2.0), 1.0), phase = .Update})
	run_to(&transform, start, 1.5)
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), mid, epsilon = 1e-6)
}

// On a bounded globe outside `Constrain_Mode.Screen`, gesture bearing
// filtering evaluates against the spatially constrained landing latitude
// rather than the requested out-of-bounds latitude.
@(test)
camera__transform__tests__constraints__bounded_globe_gesture_filters_bearing_at_constrained_latitude :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	transform_set_projection(&transform, view_projection_vertical_perspective())
	err := limit(&transform, proc(limits: ^Camera_Limits) {
		limits.bounds = mln_style.lat_lng_bounds_hull(ll(59.0, -10.0), ll(61.0, 10.0))
		limits.constrain_mode = .Height_Only
	})
	testing.expect(t, err == nil)
	transform_jump_to(&transform, &Camera_Options{center = ll(60.0, 0.0), zoom = 5.0, bearing = 0.0})
	// Requesting lat=0°, z=5.0, bearing=45° lands at lat=59° (apparent zoom
	// ~5.96 > 5.5), so the 45° rotation must be preserved.
	transform_update_camera(
		&transform,
		&Camera_Update{mode = .Jump, camera = {center = ll(0.0, 0.0), zoom = 5.0, bearing = 45.0}, phase = .Update},
	)
	latitude := view_center(&transform.state.view, .Unwrapped).lat
	testkit.expect_abs_diff_eq(t, latitude, 59.0, epsilon = 1e-4)
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 45.0, epsilon = 1e-6)
}

location_at :: proc(
	t: ^testing.T,
	transform: ^Transform,
	point: Screen_Coordinate,
	loc := #caller_location,
) -> mln_style.Lat_Lng {
	point := point
	location, err := transform_screen_coordinate_to_lat_lng(transform, &point, .Unwrapped)
	testing.expect(t, err == nil, loc = loc)
	return location
}

// Under `Constrain_Mode.Screen`, an off-center focal point (from `focus` or
// viewport padding) insets each side by its distance to that edge of the
// whole view, across all four `North_Orientation` values and simultaneous
// `focus` + `center` updates.
off_center_screen_bounds_keep_the_whole_view_inside :: proc(
	t: ^testing.T,
	size: mln_style.Size,
	padding: Edge_Insets,
	focus: Focus,
	north: North_Orientation,
) {
	padding := padding
	transform := sized(size.width, size.height)
	defer transform_destroy(&transform)
	transform_set_north_orientation(&transform, north)
	transform_set_padding(&transform, &padding, .Center)
	testing.expect(t, limit(&transform, constrain_screen_to_europe) == nil)

	w, h := f64(size.width), f64(size.height)
	corners := [4]Screen_Coordinate{{0.0, 0.0}, {w, 0.0}, {0.0, h}, {w, h}}
	view_extents :: proc(
		t: ^testing.T,
		transform: ^Transform,
		corners: [4]Screen_Coordinate,
	) -> (
		west, east, south, north_lat: f64,
	) {
		west = math.INF_F64
		east = math.NEG_INF_F64
		south = math.INF_F64
		north_lat = math.NEG_INF_F64
		for c in corners {
			p := location_at(t, transform, c)
			west = support.min_num(west, p.lon)
			east = support.max_num(east, p.lon)
			south = support.min_num(south, p.lat)
			north_lat = support.max_num(north_lat, p.lat)
		}
		return west, east, south, north_lat
	}

	// Jump with `focus` and `center` together to every extreme. The edge to
	// check is the request's index.
	requests := [?]mln_style.Lat_Lng{ll(56.0, -65.0), ll(56.0, 65.0), ll(20.0, 15.0), ll(85.0, 15.0)}
	for req, check_edge in requests {
		transform_jump_to(&transform, &Camera_Options{center = req, zoom = 5.0, focus = focus})
		west, east, south, north_lat := view_extents(t, &transform, corners)
		testing.expectf(
			t,
			west >= f64(-10.0) - f64(1e-4) && east <= f64(40.0) + f64(1e-4),
			"%v: lon [%v, %v]",
			req,
			west,
			east,
		)
		testing.expectf(
			t,
			south >= f64(40.0) - f64(1e-4) && north_lat <= f64(70.0) + f64(1e-4),
			"%v: lat [%v, %v]",
			req,
			south,
			north_lat,
		)
		switch check_edge {
		case 0:
			testkit.expect_abs_diff_eq(t, west, -10.0, epsilon = 1e-4)
		case 1:
			testkit.expect_abs_diff_eq(t, east, 40.0, epsilon = 1e-4)
		case 2:
			testkit.expect_abs_diff_eq(t, south, 40.0, epsilon = 1e-4)
		case:
			testkit.expect_abs_diff_eq(t, north_lat, 70.0, epsilon = 1e-4)
		}
	}

	// At the screen floor zoom, the whole view still fits inside the bounds.
	transform_jump_to(&transform, &Camera_Options{center = ll(56.0, 15.0), zoom = 0.0, focus = focus})
	west, east, south, north_lat := view_extents(t, &transform, corners)
	testing.expectf(
		t,
		west >= f64(-10.0) - f64(1e-4) && east <= f64(40.0) + f64(1e-4),
		"floor lon [%v, %v]",
		west,
		east,
	)
	testing.expectf(
		t,
		south >= f64(40.0) - f64(1e-4) && north_lat <= f64(70.0) + f64(1e-4),
		"floor lat [%v, %v]",
		south,
		north_lat,
	)
}

@(test)
camera__transform__tests__constraints__off_center_screen_bounds_keep_the_whole_view_inside__case_1_off_center_focus :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	off_center_screen_bounds_keep_the_whole_view_inside(t, {500, 500}, {}, Focus{0.25, 0.75}, .Upwards)
}

@(test)
camera__transform__tests__constraints__off_center_screen_bounds_keep_the_whole_view_inside__case_2_asymmetric_padding :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	off_center_screen_bounds_keep_the_whole_view_inside(
		t,
		{500, 500},
		insets(0.0, 0.0, 200.0, 100.0),
		FOCUS_DEFAULT,
		.Upwards,
	)
}

@(test)
camera__transform__tests__constraints__off_center_screen_bounds_keep_the_whole_view_inside__case_3_north_down :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	off_center_screen_bounds_keep_the_whole_view_inside(t, {500, 300}, {}, Focus{0.25, 0.75}, .Downwards)
}

@(test)
camera__transform__tests__constraints__off_center_screen_bounds_keep_the_whole_view_inside__case_4_north_right :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	off_center_screen_bounds_keep_the_whole_view_inside(t, {500, 300}, {}, Focus{0.25, 0.75}, .Rightwards)
}

@(test)
camera__transform__tests__constraints__off_center_screen_bounds_keep_the_whole_view_inside__case_5_north_left :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	off_center_screen_bounds_keep_the_whole_view_inside(t, {500, 300}, {}, Focus{0.25, 0.75}, .Leftwards)
}

// Shifting only `focus` while resting on a `.Screen` bound slides the center so
// the view stays inside the bounds, and changing viewport padding with
// `Padding_Keep.Picture` leaves the picture stationary on an edge.
@(test)
camera__transform__tests__constraints__focus_and_picture_padding_changes_respect_screen_bounds :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(500, 500)
	defer transform_destroy(&transform)
	testing.expect(t, limit(&transform, constrain_screen_to_europe) == nil)

	// Rest against the east edge with centered focus, then shift focus left.
	transform_jump_to(&transform, &Camera_Options{center = ll(56.0, 65.0), zoom = 5.0})
	transform_jump_to(&transform, &Camera_Options{focus = Focus{0.25, 0.5}})
	east := location_at(t, &transform, sc(500.0, 250.0)).lon
	testkit.expect_abs_diff_eq(t, east, 40.0, epsilon = 1e-4)

	// Rest against the north edge, then add bottom padding with `.Picture`:
	// the world at the top edge stays put instead of jumping back.
	transform_jump_to(&transform, &Camera_Options{center = ll(85.0, 15.0), zoom = 5.0, focus = FOCUS_DEFAULT})
	top_before := location_at(t, &transform, sc(250.0, 0.0))
	transform_set_padding(&transform, &Edge_Insets{bottom = 200.0}, .Picture)
	top_after := location_at(t, &transform, sc(250.0, 0.0))
	testkit.expect_abs_diff_eq(t, top_before.lat, top_after.lat, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, top_after.lat, 70.0, epsilon = 1e-4)

	// On the globe, `Constrain_Mode.Screen` applies the same asymmetric insets.
	planet := globe(ll(56.0, 15.0), 5.0, 0.0, 0.0)
	defer transform_destroy(&planet)
	testing.expect(t, limit(&planet, constrain_screen_to_europe) == nil)
	transform_jump_to(&planet, &Camera_Options{center = ll(56.0, 65.0), zoom = 5.0, focus = FOCUS_DEFAULT})
	centered_east := center(&planet).lon
	transform_jump_to(&planet, &Camera_Options{center = ll(56.0, 65.0), zoom = 5.0, focus = Focus{0.25, 0.5}})
	left_focus_east := center(&planet).lon
	testing.expectf(
		t,
		left_focus_east < centered_east - 1.0,
		"expected left focus to pull globe east limit west: centered=%v, left=%v",
		centered_east,
		left_focus_east,
	)
	transform_jump_to(&planet, &Camera_Options{center = ll(56.0, -65.0), zoom = 5.0, focus = FOCUS_DEFAULT})
	centered_west := center(&planet).lon
	transform_jump_to(&planet, &Camera_Options{center = ll(56.0, -65.0), zoom = 5.0, focus = Focus{0.25, 0.5}})
	left_focus_west := center(&planet).lon
	testing.expectf(
		t,
		left_focus_west < centered_west - 1.0,
		"expected left focus to let globe west limit move further west: centered=%v, left=%v",
		centered_west,
		left_focus_west,
	)
}

// Under `.Height_Only` and `.Width_And_Height`, world-edge clamping uses the
// focal point's distance to each edge of the view, and `Padding_Keep.Picture`
// stays stationary on the north edge.
off_center_world_edges_keep_the_whole_view_inside :: proc(t: ^testing.T, mode: Constrain_Mode) {
	mode := mode
	world_at :: proc(transform: ^Transform, x, y: f64) -> [2]f64 {
		return view_screen_coordinate_to_world_at(&transform.state.view, &Screen_Coordinate{x, y}, 0.0)
	}
	transform := sized(500, 500)
	defer transform_destroy(&transform)
	err := limit(&transform, proc(limits: ^Camera_Limits, mode: ^Constrain_Mode) {
			limits.constrain_mode = mode^
		}, &mode)
	testing.expect(t, err == nil)
	focus := Focus{0.25, 0.25}

	transform_jump_to(&transform, &Camera_Options{center = ll(-89.0, 0.0), zoom = 2.0, focus = focus})
	testkit.expect_abs_diff_eq(t, world_at(&transform, 250.0, 500.0).y, 1.0, epsilon = 1e-6)

	transform_jump_to(&transform, &Camera_Options{center = ll(89.0, 0.0), zoom = 2.0, focus = focus})
	testkit.expect_abs_diff_eq(t, world_at(&transform, 250.0, 0.0).y, 0.0, epsilon = 1e-6)

	if mode == .Width_And_Height {
		transform_jump_to(&transform, &Camera_Options{center = ll(0.0, -179.0), zoom = 2.0, focus = focus})
		testkit.expect_abs_diff_eq(t, world_at(&transform, 0.0, 250.0).x, 0.0, epsilon = 1e-6)
		transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 179.0), zoom = 2.0, focus = focus})
		testkit.expect_abs_diff_eq(t, world_at(&transform, 500.0, 250.0).x, 1.0, epsilon = 1e-6)
	}

	// Opening a bottom sheet with `.Picture` at the north edge keeps the picture still.
	transform_jump_to(&transform, &Camera_Options{center = ll(89.0, 0.0), zoom = 2.0, focus = FOCUS_DEFAULT})
	top_before := world_at(&transform, 250.0, 0.0).y
	transform_set_padding(&transform, &Edge_Insets{bottom = 200.0}, .Picture)
	testkit.expect_abs_diff_eq(t, world_at(&transform, 250.0, 0.0).y, top_before, epsilon = 1e-6)
}

@(test)
camera__transform__tests__constraints__off_center_world_edges_keep_the_whole_view_inside__case_1_height_only :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	off_center_world_edges_keep_the_whole_view_inside(t, .Height_Only)
}

@(test)
camera__transform__tests__constraints__off_center_world_edges_keep_the_whole_view_inside__case_2_width_and_height :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	off_center_world_edges_keep_the_whole_view_inside(t, .Width_And_Height)
}

// Singleton screen bounds keep the center on the singleton even when the
// focal point is off center.
@(test)
camera__transform__tests__constraints__singleton_screen_bounds_keep_center_inside_when_off_center :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	sf := ll(37.7749, -122.4194)
	transform := sized(500, 500)
	defer transform_destroy(&transform)
	err := limit(&transform, proc(limits: ^Camera_Limits, sf: ^mln_style.Lat_Lng) {
			limits.constrain_mode = .Screen
			limits.bounds = mln_style.lat_lng_bounds_singleton(sf^)
		}, &sf)
	testing.expect(t, err == nil)
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 0.0), zoom = 5.0, focus = Focus{0.25, 0.75}})
	at := center(&transform)
	testkit.expect_abs_diff_eq(t, at.lat, sf.lat, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, at.lon, sf.lon, epsilon = 1e-6)
}

// Anchored zoom + focus updates near a `.Screen` edge keep the anchor when the
// anchored center fits, focus-only commands do not cancel a running pan, and
// changing padding together with `North_Orientation` constrains against the
// final frame rather than an intermediate one.
@(test)
camera__transform__tests__constraints__screen_bounds_preserve_anchors_running_pans_and_atomic_viewport_frames :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// S1: anchored zoom + left focus move from east edge keeps the anchor location.
	anchored := sized(500, 500)
	defer transform_destroy(&anchored)
	testing.expect(t, limit(&anchored, constrain_screen_to_europe) == nil)
	transform_jump_to(&anchored, &Camera_Options{center = ll(56.0, 65.0), zoom = 5.0})
	anchor := sc(125.0, 250.0)
	before := location_at(t, &anchored, anchor)
	transform_jump_to(&anchored, &Camera_Options{zoom = 5.2, focus = Focus{0.25, 0.5}, anchor = anchor})
	after := location_at(t, &anchored, anchor)
	testkit.expect_abs_diff_eq(t, after.lon, before.lon, epsilon = 1e-4)
	testkit.expect_abs_diff_eq(t, after.lat, before.lat, epsilon = 1e-4)

	// S2: a focus-only ease tightening the east edge does not cancel a running pan heading west.
	panned := sized(500, 500)
	defer transform_destroy(&panned)
	testing.expect(t, limit(&panned, constrain_screen_to_europe) == nil)
	transform_jump_to(&panned, &Camera_Options{center = ll(56.0, 65.0), zoom = 5.0})
	start := start_clock(&panned)
	animation := linear_second()
	transform_ease_to(&panned, &Camera_Options{center = ll(56.0, 15.0)}, &animation)
	transform_ease_to(&panned, &Camera_Options{focus = Focus{0.25, 0.5}}, &animation)
	run_to(&panned, start, 1.0)
	testkit.expect_abs_diff_eq(t, center(&panned).lon, 15.0, epsilon = 1e-4)
	testing.expect_value(t, view_focus(&panned.state.view), Focus{0.25, 0.5})

	// S3: adding bottom padding while flipping north downwards at the south edge keeps the center.
	reframed := sized(500, 500)
	defer transform_destroy(&reframed)
	testing.expect(t, limit(&reframed, constrain_screen_to_europe) == nil)
	transform_jump_to(&reframed, &Camera_Options{center = ll(20.0, 15.0), zoom = 5.0})
	before_lat := center(&reframed).lat
	transform_set_frame(&reframed, &Edge_Insets{bottom = 200.0}, .Center, .Downwards)
	testkit.expect_abs_diff_eq(t, center(&reframed).lat, before_lat, epsilon = 1e-6)
}
