#+test
#+private file
package mln_engine

import "base:runtime"
import "core:c/libc"
import "core:fmt"
import "core:math"
import "core:testing"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

apply_delta :: proc(transform: ^Transform, delta: Camera_Delta, loc := #caller_location) {
	delta := delta
	_, err := transform_apply_camera_delta(transform, &delta)
	fmt.assertf(err == .None, "the delta was refused: %v", err, loc = loc)
}

has_state :: proc(transform: ^Transform) -> bool {
	map_view := view_map_view(&transform.state.view, 1.0)
	defer map_view_destroy(&map_view)
	state, err := map_view_to_state(&map_view)
	if err != nil {
		return false
	}
	transform_state_destroy(&state)
	return true
}

view_location_at :: proc(
	transform: ^Transform,
	point: Screen_Coordinate,
	loc := #caller_location,
) -> mln_style.Lat_Lng {
	point := point
	location, err := view_screen_coordinate_to_lat_lng(&transform.state.view, &point, .Unwrapped)
	fmt.assertf(err == nil, "%v shows no location", point, loc = loc)
	return location
}

location_at :: proc(transform: ^Transform, point: Screen_Coordinate, loc := #caller_location) -> mln_style.Lat_Lng {
	point := point
	location, err := transform_screen_coordinate_to_lat_lng(transform, &point, .Unwrapped)
	fmt.assertf(err == nil, "%v shows no location", point, loc = loc)
	return location
}

hold_at :: proc(transform: ^Transform, time_: time.Tick) {
	clock := transform_frame_clock(transform)
	defer transform_frame_clock_destroy(&clock)
	transform_frame_clock_hold(&clock, time_)
}

capped_friction :: proc(half_life: time.Duration, stop_speed, max_distance: f64) -> Momentum_Decay {
	decay := MOMENTUM_DECAY_DEFAULT
	decay.model = Momentum_Decay_Model_Friction {
		half_life  = half_life,
		stop_speed = stop_speed,
	}
	decay.max_distance = max_distance
	return decay
}

// A release with the speeds and anchors that `release` sets, on every axis.
released :: proc(release: Camera_Release) -> Camera_Release {
	release := release
	release.axes = CAMERA_RELEASE_DEFAULT.axes
	return release
}

// The parts that `momentum` leaves out don't glide, as in
// `CAMERA_MOMENTUM_NONE`.
set_momentum :: proc(transform: ^Transform, momentum: Camera_Momentum, loc := #caller_location) {
	momentum := momentum
	err := transform_set_momentum(transform, &momentum)
	fmt.assertf(err == nil, "the momentum was refused", loc = loc)
}

limit_screen_to :: proc(transform: ^Transform, bounds: mln_style.Lat_Lng_Bounds) -> mln_style.Error {
	bounds := bounds
	return limit(transform, proc(limits: ^Camera_Limits, data: ^mln_style.Lat_Lng_Bounds) {
			limits.constrain_mode = .Screen
			limits.bounds = data^
		}, &bounds)
}

limit_max_zoom :: proc(transform: ^Transform, max_zoom: f64) -> mln_style.Error {
	max_zoom := max_zoom
	return limit(transform, proc(limits: ^Camera_Limits, data: ^f64) {
			limits.max_zoom = data^
		}, &max_zoom)
}

limit_max_pitch :: proc(transform: ^Transform, max_pitch: f64) -> mln_style.Error {
	max_pitch := max_pitch
	return limit(transform, proc(limits: ^Camera_Limits, data: ^f64) {
			limits.max_pitch = data^
		}, &max_pitch)
}

@(test)
camera__transform__tests__elastic__zoom_rubber_band_is_invertible_preserves_anchor_and_springs_back :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	err := limit(&transform, proc(limits: ^Camera_Limits) {
		limits.min_zoom = 4.0
		limits.max_zoom = 10.0
	})
	testing.expect(t, err == nil)
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 0.0), zoom = 10.0})
	start := start_clock(&transform)
	anchor := sc(160.0, 140.0)
	anchor_ll := view_location_at(&transform, anchor)

	// Pinch past max_zoom around anchor: rubber-bands inside (10.0, 10.75) and
	// holds anchor_ll under anchor.
	// +1.0 zoom raw pull
	apply_delta(&transform, {scale = 2.0, anchor = anchor, phase = .Begin})
	overscrolled := view_zoom(&transform.state.view)
	testing.expectf(
		t,
		overscrolled > 10.2 && overscrolled < 10.75,
		"expected rubber-banded zoom, got %v",
		overscrolled,
	)
	testing.expect(t, has_state(&transform))
	under_during := view_location_at(&transform, anchor)
	testkit.expect_abs_diff_eq(t, under_during.lat, anchor_ll.lat, epsilon = 1e-4)
	testkit.expect_abs_diff_eq(t, under_during.lon, anchor_ll.lon, epsilon = 1e-4)

	// Pull back by -0.5 raw zoom -> moves smoothly back toward 10.0 without dead zone.
	apply_delta(&transform, {scale = math.pow(f64(2.0), -0.5), anchor = anchor, phase = .Update})
	pulled_back := view_zoom(&transform.state.view)
	testing.expectf(t, pulled_back > 10.0 && pulled_back < overscrolled, "got %v vs %v", pulled_back, overscrolled)

	// Release -> springs smoothly back to 10.0 while keeping anchor pinned and
	// gesture in progress until settled.
	apply_delta(&transform, {phase = .End})
	testing.expect(t, transform_is_gesture_in_progress(&transform))
	testing.expect(t, transform_in_transition(&transform))

	run_to(&transform, start, 0.08)
	mid := view_zoom(&transform.state.view)
	testing.expectf(t, mid > 10.0 && mid < pulled_back, "expected mid-spring decay, got %v", mid)
	under_mid := view_location_at(&transform, anchor)
	testkit.expect_abs_diff_eq(t, under_mid.lat, anchor_ll.lat, epsilon = 1e-4)
	testkit.expect_abs_diff_eq(t, under_mid.lon, anchor_ll.lon, epsilon = 1e-4)

	run_to_end(&transform, start)
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 10.0, epsilon = 1e-6)
	testing.expect(t, !transform_in_transition(&transform))
	testing.expect(t, !transform_is_gesture_in_progress(&transform))
	under_end := view_location_at(&transform, anchor)
	testkit.expect_abs_diff_eq(t, under_end.lat, anchor_ll.lat, epsilon = 1e-4)
	testkit.expect_abs_diff_eq(t, under_end.lon, anchor_ll.lon, epsilon = 1e-4)

	// Lower bound: rubber-band below min_zoom = 4.0 and spring back on Cancel.
	transform_jump_to(&transform, &Camera_Options{zoom = 4.0})
	cancel_start := start_clock(&transform)
	// -1.0 zoom raw pull
	apply_delta(&transform, {scale = 0.5, phase = .Begin})
	under_min := view_zoom(&transform.state.view)
	testing.expectf(t, under_min < 3.8 && under_min > 3.25, "expected rubber-band below min_zoom, got %v", under_min)
	apply_delta(&transform, {phase = .Cancel})
	testing.expect(t, transform_in_transition(&transform))
	run_to_end(&transform, cancel_start)
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 4.0, epsilon = 1e-6)
}

@(test)
camera__transform__tests__elastic__crossing_a_projection_boundary_keeps_zoom_elastic_until_release :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	testing.expect(t, limit_max_zoom(&transform, 4.0) == nil)
	resolve :: proc(env: rawptr, zoom: f64, allocator: runtime.Allocator) -> View_Projection {
		return view_projection_vertical_perspective() if zoom < 4.1 else view_projection_mercator()
	}
	transform_set_projection(&transform, Projection_Resolver_By_Zoom(support.arc_closure_from_proc(resolve)))
	transform_jump_to(&transform, &Camera_Options{zoom = 4.0})
	start := start_clock(&transform)
	apply_delta(&transform, {scale = 2.0, phase = .Begin})
	testing.expect(t, view_zoom(&transform.state.view) > 4.1)
	testing.expect(t, !view_is_globe(&transform.state.view))

	apply_delta(&transform, {phase = .End})
	run_to_end(&transform, start)
	testing.expect_value(t, view_zoom(&transform.state.view), 4.0)
	testing.expect(t, view_is_globe(&transform.state.view))
}

@(test)
camera__transform__tests__elastic__mid_bounce_catch_resumes_with_zero_jump :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	testing.expect(t, limit_max_zoom(&transform, 10.0) == nil)
	transform_jump_to(&transform, &Camera_Options{center = ll(37.77, -122.42), zoom = 10.0})
	start := start_clock(&transform)
	anchor := sc(384.0, 160.0)
	anchored_ground := location_at(&transform, anchor)

	apply_delta(&transform, {scale = 4.0, anchor = anchor, phase = .Begin})
	apply_delta(&transform, {phase = .End})

	// Advance partway through the spring-back, then catch with an empty Begin
	// and lift without moving: the carried anchor must hold the ground steady.
	run_to(&transform, start, 0.06)
	caught := view_zoom(&transform.state.view)
	testing.expectf(t, caught > 10.05 && caught < 10.75, "expected mid-bounce zoom, got %v", caught)

	hold_at(&transform, time.tick_add(start, 60 * time.Millisecond))
	apply_delta(&transform, {phase = .Begin})
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), caught, epsilon = 1e-6)
	apply_delta(&transform, {phase = .End})
	run_to(&transform, time.tick_add(start, 60 * time.Millisecond), 0.04)
	after_re_release := transform_lat_lng_to_screen_coordinate(&transform, &anchored_ground)
	testing.expectf(
		t,
		libc.hypot(after_re_release.x - anchor.x, after_re_release.y - anchor.y) < 1.0,
		"caught spring lost anchor on lift: expected %v, got %v",
		anchor,
		after_re_release,
	)

	// Catch again mid-bounce, pull further smoothly, and release to settle at 10.0.
	caught_again := view_zoom(&transform.state.view)
	t_second := time.tick_add(start, 100 * time.Millisecond)
	hold_at(&transform, t_second)
	apply_delta(&transform, {scale = 1.0, anchor = anchor, phase = .Begin})
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), caught_again, epsilon = 1e-6)

	apply_delta(&transform, {scale = math.pow(f64(2.0), 0.5), anchor = anchor, phase = .Update})
	pulled := view_zoom(&transform.state.view)
	testing.expectf(
		t,
		pulled > caught_again && pulled < 10.75,
		"expected smooth continuation above %v, got %v",
		caught_again,
		pulled,
	)

	apply_delta(&transform, {phase = .End})
	run_to_end(&transform, t_second)
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 10.0, epsilon = 1e-6)
	landed := transform_lat_lng_to_screen_coordinate(&transform, &anchored_ground)
	testing.expectf(
		t,
		libc.hypot(landed.x - anchor.x, landed.y - anchor.y) < 1.0,
		"resumed spring drifted from anchor: expected %v, got %v",
		anchor,
		landed,
	)
}

@(test)
camera__transform__tests__elastic__pitch_rubber_band_respects_physical_cap_and_springs_back :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	err := limit(&transform, proc(limits: ^Camera_Limits) {
		limits.min_pitch = 10.0
		limits.max_pitch = f64(82.0)
	})
	testing.expect(t, err == nil)
	transform_jump_to(&transform, &Camera_Options{zoom = 16.0, pitch = 82.0})
	start := start_clock(&transform)

	// Extreme tilt past 82° must stay strictly below the 88° Envelope 1 cap.
	apply_delta(&transform, {pitch = 50.0, phase = .Begin})
	pitched := pitch_degrees(&transform)
	testing.expectf(t, pitched > 82.0 && pitched < 88.0, "expected elastic pitch in (82, 88), got %v", pitched)
	testing.expect(t, has_state(&transform))

	apply_delta(&transform, {phase = .End})
	run_to_end(&transform, start)
	testkit.expect_abs_diff_eq(t, pitch_degrees(&transform), 82.0, epsilon = 1e-5)

	// Lower pitch limit: tilt below min_pitch = 10° rubber-bands and springs back.
	transform_jump_to(&transform, &Camera_Options{zoom = 16.0, pitch = 10.0})
	low_start := start_clock(&transform)
	apply_delta(&transform, {pitch = -30.0, phase = .Begin})
	low_pitch := pitch_degrees(&transform)
	testing.expectf(t, low_pitch >= 0.0 && low_pitch < 10.0, "expected elastic pitch in [0, 10), got %v", low_pitch)
	apply_delta(&transform, {phase = .End})
	run_to_end(&transform, low_start)
	testkit.expect_abs_diff_eq(t, pitch_degrees(&transform), 10.0, epsilon = 1e-5)
}

// A flat map is no hard wall: tilting past 0° stretches into a negative
// pitch, as far as the same pull stretches past the maximum, and springs back.
@(test)
camera__transform__tests__elastic__pitch_stretches_past_a_flat_map_as_far_as_past_its_maximum :: proc(t: ^testing.T) {
	testkit.begin(t)
	stretch :: proc(t: ^testing.T, from, pull: f64) -> (past, rest: f64) {
		transform := sized(512, 512)
		defer transform_destroy(&transform)
		testing.expect(t, limit_max_pitch(&transform, 60.0) == nil)
		transform_jump_to(&transform, &Camera_Options{zoom = 16.0, pitch = from})
		start := start_clock(&transform)
		apply_delta(&transform, {pitch = pull, phase = .Begin})
		stretched := pitch_degrees(&transform)
		testing.expect(t, has_state(&transform))
		apply_delta(&transform, {phase = .End})
		run_to_end(&transform, start)
		return stretched - from, pitch_degrees(&transform)
	}

	past_max, max_rest := stretch(t, 60.0, 20.0)
	past_flat, flat_rest := stretch(t, 0.0, -20.0)
	testing.expectf(t, past_flat < -1.0, "expected a negative pitch, got %v", past_flat)
	testkit.expect_abs_diff_eq(t, past_flat, -past_max, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, max_rest, 60.0, epsilon = 1e-5)
	testkit.expect_abs_diff_eq(t, flat_rest, 0.0, epsilon = 1e-5)
}

@(test)
camera__transform__tests__elastic__pinch_holds_its_anchor_while_pitch_stretches_past_a_flat_map__row_1_100_0 :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	pinch_holds_its_anchor_while_pitch_stretches_past_a_flat_map(t, 100.0)
}

@(test)
camera__transform__tests__elastic__pinch_holds_its_anchor_while_pitch_stretches_past_a_flat_map__row_2_412_0 :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	pinch_holds_its_anchor_while_pitch_stretches_past_a_flat_map(t, 412.0)
}

// While a drag stretches the pitch past a flat map, a pinch holds the
// ground under the pointer, on either side of the center.
pinch_holds_its_anchor_while_pitch_stretches_past_a_flat_map :: proc(t: ^testing.T, row: f64) {
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 0.0), zoom = 10.0})
	apply_delta(&transform, {pitch = -20.0, phase = .Begin})
	testing.expect(t, pitch_degrees(&transform) < -1.0)
	anchor := sc(300.0, row)
	grabbed := view_location_at(&transform, anchor)

	apply_delta(&transform, {scale = 1.5, anchor = anchor, phase = .Update})
	held := view_location_at(&transform, anchor)
	testkit.expect_abs_diff_eq(t, held.lat, grabbed.lat, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, held.lon, grabbed.lon, epsilon = 1e-6)
}

@(test)
camera__transform__tests__elastic__locked_bearing_rubber_bands_and_springs_back_to_lock__case_1_north :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	locked_bearing_rubber_bands_and_springs_back_to_lock(t, BEARING_LIMIT_NORTH_UP, 0.0)
}

@(test)
camera__transform__tests__elastic__locked_bearing_rubber_bands_and_springs_back_to_lock__case_2_east_below_zoom :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	locked_bearing_rubber_bands_and_springs_back_to_lock(
		t,
		Bearing_Limit_Locked_Below{min_zoom = 5.5, bearing = 90.0},
		90.0,
	)
}

locked_bearing_rubber_bands_and_springs_back_to_lock :: proc(t: ^testing.T, lock: Bearing_Limit, bearing: f64) {
	lock := lock
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	err := limit(&transform, proc(limits: ^Camera_Limits, lock: ^Bearing_Limit) {
			limits.bearing = lock^
		}, &lock)
	testing.expect(t, err == nil)
	transform_jump_to(&transform, &Camera_Options{zoom = 4.0, bearing = bearing})
	start := start_clock(&transform)

	// Twisting against the lock resists inside (0°, 15°).
	apply_delta(&transform, {bearing = 25.0, phase = .Begin})
	twisted := bearing_degrees(&transform) - bearing
	testing.expectf(t, twisted > 3.0 && twisted < 15.0, "expected rubber-banded bearing, got %v", twisted)

	// Twisting back across the lock enters negative overscroll smoothly.
	apply_delta(&transform, {bearing = -40.0, phase = .Update})
	reversed := bearing_degrees(&transform) - bearing
	testing.expectf(t, reversed < -2.0 && reversed > -15.0, "expected negative rubber-band, got %v", reversed)

	// Release springs cleanly back to the locked bearing.
	apply_delta(&transform, {phase = .End})
	testing.expect(t, transform_in_transition(&transform))
	run_to_end(&transform, start)
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), bearing, epsilon = 1e-5)
	testing.expect(t, !transform_in_transition(&transform))
}

@(test)
camera__transform__tests__elastic__momentum_wall_hit_cushions_zoom_and_pitch_and_settles_at_limit :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	err := limit(&transform, proc(limits: ^Camera_Limits) {
		limits.max_zoom = 10.0
		limits.max_pitch = f64(60.0)
	})
	testing.expect(t, err == nil)
	transform_jump_to(&transform, &Camera_Options{zoom = 9.8, pitch = 58.0})
	start := start_clock(&transform)

	anchor := sc(380.0, 320.0)
	set_momentum(
		&transform,
		{
			zoom = capped_friction(200 * time.Millisecond, 0.05, 4.0),
			pitch = capped_friction(200 * time.Millisecond, 1.0, 40.0),
		},
	)

	release := released({zoom = 6.0, zoom_anchor = anchor, pitch = 90.0, pitch_anchor = anchor})
	apply_delta(&transform, {phase = .End, release = release})

	max_seen_zoom := f64(0.0)
	max_seen_pitch := f64(0.0)
	for step in 1 ..= 40 {
		run_to(&transform, start, f64(step) * 0.02)
		max_seen_zoom = support.max_num(max_seen_zoom, view_zoom(&transform.state.view))
		max_seen_pitch = support.max_num(max_seen_pitch, pitch_degrees(&transform))
		testing.expect(t, has_state(&transform))
	}
	testing.expectf(
		t,
		max_seen_zoom > 10.01 && max_seen_zoom < 10.75,
		"expected zoom wall cushion, got peak %v",
		max_seen_zoom,
	)
	testing.expectf(
		t,
		max_seen_pitch > 60.2 && max_seen_pitch < 72.0,
		"expected pitch wall cushion, got peak %v",
		max_seen_pitch,
	)

	run_to_end(&transform, start)
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 10.0, epsilon = 1e-5)
	testkit.expect_abs_diff_eq(t, pitch_degrees(&transform), 60.0, epsilon = 1e-5)
	testing.expect(t, !transform_in_transition(&transform))
	testing.expect(t, !transform_is_gesture_in_progress(&transform))
}

@(test)
camera__transform__tests__elastic__programmatic_commands_cancel_elastic_spring_and_enforce_strict_limits :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	testing.expect(t, limit_max_zoom(&transform, 10.0) == nil)
	transform_jump_to(&transform, &Camera_Options{zoom = 10.0})
	start := start_clock(&transform)

	apply_delta(&transform, {scale = 4.0, phase = .Begin})
	apply_delta(&transform, {phase = .End})
	run_to(&transform, start, 0.03)
	testing.expect(t, view_zoom(&transform.state.view) > 10.0)

	// Programmatic jump_to cancels the elastic spring and clamps strictly.
	transform_jump_to(&transform, &Camera_Options{zoom = 12.0})
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 10.0, epsilon = 1e-9)
	testing.expect(t, !transform_in_transition(&transform))
}

@(test)
camera__transform__tests__elastic__disabling_elasticity_restores_hard_walls :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	err := limit(&transform, proc(limits: ^Camera_Limits) {
		limits.max_zoom = 10.0
		limits.max_pitch = f64(60.0)
		limits.bearing = BEARING_LIMIT_NORTH_UP
		limits.elasticity = CAMERA_ELASTICITY_NONE
	})
	testing.expect(t, err == nil)
	transform_jump_to(&transform, &Camera_Options{zoom = 10.0, pitch = 60.0, bearing = 0.0})

	apply_delta(&transform, {scale = 4.0, pitch = 20.0, bearing = 30.0, phase = .Begin})
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 10.0, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, pitch_degrees(&transform), 60.0, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 0.0, epsilon = 1e-9)
}

@(test)
camera__transform__tests__elastic__elastic_pitch_spring_survives_concurrent_bearing_spin_and_north_snap__case_1_spinning_glide :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	elastic_pitch_spring_survives_concurrent_bearing_spin_and_north_snap(
		t,
		capped_friction(200 * time.Millisecond, 1.0, 90.0),
		DETENT_BEARING,
		60.0,
		sc(256.0, 256.0),
	)
}

@(test)
camera__transform__tests__elastic__elastic_pitch_spring_survives_concurrent_bearing_spin_and_north_snap__case_2_timed_north_snap :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	elastic_pitch_spring_survives_concurrent_bearing_spin_and_north_snap(t, nil, DETENT_BEARING, 0.0, sc(256.0, 256.0))
}

@(test)
camera__transform__tests__elastic__elastic_pitch_spring_survives_concurrent_bearing_spin_and_north_snap__case_3_instant_north_snap :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	detent := DETENT_BEARING
	detent.snap_duration = 0
	elastic_pitch_spring_survives_concurrent_bearing_spin_and_north_snap(t, nil, detent, 0.0, nil)
}

elastic_pitch_spring_survives_concurrent_bearing_spin_and_north_snap :: proc(
	t: ^testing.T,
	bearing_decay: Maybe(Momentum_Decay),
	bearing_detent: Detent,
	bearing_vel: f64,
	bearing_anchor: Maybe(Screen_Coordinate),
) {
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	testing.expect(t, limit_max_pitch(&transform, 60.0) == nil)
	set_momentum(&transform, {bearing = bearing_decay})
	detents := CAMERA_DETENTS_NONE
	detents.bearing = bearing_detent
	testing.expect(t, transform_set_detents(&transform, detents) == nil)
	transform_jump_to(&transform, &Camera_Options{zoom = 16.0, pitch = 60.0, bearing = 3.0})
	start := start_clock(&transform)

	// Tilt past 60° while slightly rotating near 0° bearing so bearing is
	// eligible to glide/snap on release.
	apply_delta(&transform, {pitch = 20.0, bearing = 1.0, anchor = sc(256.0, 256.0), phase = .Begin})
	overscrolled := pitch_degrees(&transform)
	testing.expectf(t, overscrolled > 64.0, "expected elastic pitch > 64°, got %v", overscrolled)

	release := released({bearing = bearing_vel, bearing_anchor = bearing_anchor})
	apply_delta(&transform, {phase = .End, release = release})

	// The pitch is still springing back after 30 ms.
	run_to(&transform, start, 0.03)
	mid_pitch := pitch_degrees(&transform)
	testing.expectf(
		t,
		mid_pitch > 61.5 && mid_pitch < overscrolled,
		"expected smooth spring-back at 30ms, got %v (from %v)",
		mid_pitch,
		overscrolled,
	)

	run_to_end(&transform, start)
	testkit.expect_abs_diff_eq(t, pitch_degrees(&transform), 60.0, epsilon = 1e-5)
	testing.expect(t, !transform_in_transition(&transform))
	testing.expect(t, !transform_is_gesture_in_progress(&transform))
}

@(test)
camera__transform__tests__elastic__elastic_zoom_spring_survives_concurrent_pan_momentum :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	testing.expect(t, limit_max_zoom(&transform, 10.0) == nil)
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 0.0), zoom = 10.0})
	start := start_clock(&transform)

	apply_delta(&transform, {scale = 4.0, phase = .Begin})
	overscrolled := view_zoom(&transform.state.view)
	testing.expect(t, overscrolled > 10.3)

	set_momentum(&transform, {pan = capped_friction(200 * time.Millisecond, 5.0, 400.0)})
	apply_delta(&transform, {phase = .End, release = released({pan = sc(400.0, 0.0)})})

	// At 30ms, pan has moved center AND zoom is still smoothly springing back
	// (not snapped to 10.0 by step_pan).
	run_to(&transform, start, 0.03)
	testing.expectf(
		t,
		view_zoom(&transform.state.view) > 10.1,
		"expected smooth zoom spring, got %v",
		view_zoom(&transform.state.view),
	)
	testing.expectf(
		t,
		abs(center(&transform).lon) > 0.002,
		"expected pan momentum to keep gliding, got lon=%v",
		center(&transform).lon,
	)

	run_to_end(&transform, start)
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 10.0, epsilon = 1e-5)
}

@(test)
camera__transform__tests__elastic__mid_bounce_pitch_catch_survives_bearing_only_drag :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	testing.expect(t, limit_max_pitch(&transform, 60.0) == nil)
	transform_jump_to(&transform, &Camera_Options{zoom = 16.0, pitch = 60.0, bearing = 20.0})
	start := start_clock(&transform)

	apply_delta(&transform, {pitch = 20.0, phase = .Begin})
	apply_delta(&transform, {phase = .End})

	run_to(&transform, start, 0.04)
	caught_pitch := pitch_degrees(&transform)
	testing.expect(t, caught_pitch > 62.0)

	// Grab mid-bounce and rotate ONLY bearing (no pitch delta): must not snap
	// pitch back to 60°.
	hold_at(&transform, time.tick_add(start, 40 * time.Millisecond))
	apply_delta(&transform, {bearing = 10.0, phase = .Begin})
	testkit.expect_abs_diff_eq(t, pitch_degrees(&transform), caught_pitch, epsilon = 1e-4)
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 30.0, epsilon = 1e-4)

	apply_delta(&transform, {phase = .End})
	run_to_end(&transform, time.tick_add(start, 40 * time.Millisecond))
	testkit.expect_abs_diff_eq(t, pitch_degrees(&transform), 60.0, epsilon = 1e-5)
}

@(test)
camera__transform__tests__elastic__screen_bounds_tighter_than_max_zoom_do_not_panic_on_zoom_delta :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	err := limit(&transform, proc(limits: ^Camera_Limits) {
		limits.constrain_mode = .Screen
		limits.max_zoom = 4.0
		limits.bounds = mln_style.lat_lng_bounds_hull(ll(37.7, -122.5), ll(37.8, -122.4))
	})
	testing.expect(t, err == nil)
	transform_jump_to(&transform, &Camera_Options{center = ll(37.75, -122.45), zoom = 4.0})
	start_clock(&transform)

	apply_delta(&transform, {scale = 0.5, phase = .Begin})
	apply_delta(&transform, {phase = .End})
	testing.expect(t, view_zoom(&transform.state.view) <= 4.0 + 1e-6)
}

@(test)
camera__transform__tests__elastic__sub_epsilon_elastic_release_ends_gesture_synchronously :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	testing.expect(t, limit_max_zoom(&transform, 10.0) == nil)
	transform_jump_to(&transform, &Camera_Options{zoom = 10.0})
	start_clock(&transform)

	apply_delta(&transform, {scale = math.pow(f64(2.0), 0.001), phase = .Begin})
	apply_delta(&transform, {phase = .End})

	testing.expect(t, !transform_in_transition(&transform))
	testing.expect(t, !transform_is_gesture_in_progress(&transform))
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 10.0, epsilon = 1e-6)
}

@(test)
camera__transform__tests__elastic__globe_pan_toward_equator_respects_max_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	transform_set_projection(&transform, view_projection_vertical_perspective())
	err := limit(&transform, proc(limits: ^Camera_Limits) {
		limits.max_zoom = 4.0
		limits.elasticity.zoom = AXIS_ELASTICITY_NONE
	})
	testing.expect(t, err == nil)
	transform_jump_to(&transform, &Camera_Options{center = ll(60.0, 0.0), zoom = 3.8})
	start_clock(&transform)

	apply_delta(&transform, {offset = sc(0.0, -120.0), phase = .Begin})
	testing.expectf(
		t,
		view_zoom(&transform.state.view) <= 4.0 + 1e-6,
		"ordinary globe pan pushed zoom past max_zoom: %v",
		view_zoom(&transform.state.view),
	)
}

@(test)
camera__transform__tests__elastic__cancel_after_off_center_pull_springs_back_around_pull_anchor :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	testing.expect(t, limit_max_zoom(&transform, 10.0) == nil)
	transform_jump_to(&transform, &Camera_Options{center = ll(37.77, -122.42), zoom = 10.0})
	start := start_clock(&transform)
	anchor := sc(384.0, 160.0)
	anchored_ground := location_at(&transform, anchor)

	apply_delta(&transform, {scale = 4.0, anchor = anchor, phase = .Begin})
	apply_delta(&transform, {phase = .Cancel})
	run_to_end(&transform, start)

	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 10.0, epsilon = 1e-6)
	landed := transform_lat_lng_to_screen_coordinate(&transform, &anchored_ground)
	testing.expectf(
		t,
		libc.hypot(landed.x - anchor.x, landed.y - anchor.y) < 1.0,
		"cancel lost pull anchor: expected %v, got %v",
		anchor,
		landed,
	)
}

@(test)
camera__transform__tests__elastic__pitched_near_horizon_catch_and_lift_preserves_conditioned_pivot__case_1_empty :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	pitched_near_horizon_catch_and_lift_preserves_conditioned_pivot(t, {})
}

@(test)
camera__transform__tests__elastic__pitched_near_horizon_catch_and_lift_preserves_conditioned_pivot__case_2_anchored_zoom :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	pitched_near_horizon_catch_and_lift_preserves_conditioned_pivot(t, {scale = 1.0, anchor = sc(256.0, 140.0)})
}

@(test)
camera__transform__tests__elastic__pitched_near_horizon_catch_and_lift_preserves_conditioned_pivot__case_3_zoom :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	pitched_near_horizon_catch_and_lift_preserves_conditioned_pivot(t, {scale = 1.0})
}

@(test)
camera__transform__tests__elastic__pitched_near_horizon_catch_and_lift_preserves_conditioned_pivot__case_4_bearing :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	pitched_near_horizon_catch_and_lift_preserves_conditioned_pivot(t, {bearing = 15.0})
}

@(test)
camera__transform__tests__elastic__pitched_near_horizon_catch_and_lift_preserves_conditioned_pivot__case_5_animated_pitch :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	pitched_near_horizon_catch_and_lift_preserves_conditioned_pivot(
		t,
		{pitch = 0.0, animation = {duration = 200 * time.Millisecond}},
	)
}

pitched_near_horizon_catch_and_lift_preserves_conditioned_pivot :: proc(t: ^testing.T, catch_delta: Camera_Delta) {
	// The caller destroys `transform`.
	setup :: proc(t: ^testing.T) -> (transform: Transform, start: time.Tick, pulled_center: mln_style.Lat_Lng) {
		near_horizon := sc(256.0, 140.0)
		transform = sized(512, 512)
		err := limit(&transform, proc(limits: ^Camera_Limits) {
				limits.max_zoom = 10.0
				limits.max_pitch = f64(75.0)
				limits.bearing = BEARING_LIMIT_NORTH_UP
				limits.elasticity.bearing = AXIS_ELASTICITY_NONE
			})
		testing.expect(t, err == nil)
		transform_jump_to(&transform, &Camera_Options{center = ll(37.77, -122.42), zoom = 10.0, pitch = 75.0})
		start = start_clock(&transform)
		apply_delta(&transform, {scale = 4.0, anchor = near_horizon, phase = .Begin})
		pulled_center = center(&transform)
		apply_delta(&transform, {phase = .End})
		return transform, start, pulled_center
	}

	uninterrupted, u_start, _ := setup(t)
	defer transform_destroy(&uninterrupted)
	run_to_end(&uninterrupted, u_start)
	expected_center := center(&uninterrupted)

	transform, start, pulled_center := setup(t)
	defer transform_destroy(&transform)
	run_to(&transform, start, 0.06)
	hold_at(&transform, time.tick_add(start, 60 * time.Millisecond))
	begin := catch_delta
	begin.phase = .Begin
	apply_delta(&transform, begin)
	apply_delta(&transform, {phase = .End})
	run_to_end(&transform, time.tick_add(start, 60 * time.Millisecond))

	testing.expect(t, pulled_center != expected_center)
	testkit.expect_abs_diff_eq(t, center(&transform).lat, expected_center.lat, epsilon = 1e-4)
	testkit.expect_abs_diff_eq(t, center(&transform).lon, expected_center.lon, epsilon = 1e-4)
}

@(test)
camera__transform__tests__elastic__pan_height_only_rubber_bands_north_and_south_catches_and_springs_back :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	// At zoom 2, world_size = 2048, viewport height = 512 -> rest_max_y = 768 px.
	rest_max_y := f64(768.0)
	transform_jump_to(&transform, &Camera_Options{center = ll(85.0, 0.0), zoom = 2.0})
	testkit.expect_abs_diff_eq(t, view_y(&transform.state.view), rest_max_y, epsilon = 1e-3)
	start := start_clock(&transform)

	// Drag down (offset.y > 0) pulls center north past the top edge.
	apply_delta(&transform, {offset = sc(0.0, 100.0), phase = .Begin})
	pulled := view_y(&transform.state.view)
	testing.expectf(
		t,
		pulled > rest_max_y + 20.0 && pulled < rest_max_y + 120.0,
		"expected elastic north pull, got y=%v",
		pulled,
	)
	testing.expect(t, has_state(&transform))

	// Dragging back partially returns smoothly without a dead zone.
	apply_delta(&transform, {offset = sc(0.0, -40.0), phase = .Update})
	pulled_back := view_y(&transform.state.view)
	testing.expectf(
		t,
		pulled_back > rest_max_y && pulled_back < pulled,
		"expected smooth pullback, got %v vs %v",
		pulled_back,
		pulled,
	)

	// Release -> springs back smoothly; catching mid-bounce has zero jump.
	apply_delta(&transform, {phase = .End})
	testing.expect(t, transform_in_transition(&transform))
	testing.expect(t, transform_is_gesture_in_progress(&transform))

	run_to(&transform, start, 0.06)
	caught := view_y(&transform.state.view)
	testing.expectf(t, caught > rest_max_y + 2.0 && caught < pulled_back, "expected mid-spring y, got %v", caught)
	t_catch := time.tick_add(start, 60 * time.Millisecond)
	hold_at(&transform, t_catch)
	apply_delta(&transform, {phase = .Begin})
	testkit.expect_abs_diff_eq(t, view_y(&transform.state.view), caught, epsilon = 1e-4)

	// Pull further from the caught pose, then release to settle at rest_max_y.
	apply_delta(&transform, {offset = sc(0.0, 80.0), phase = .Update})
	testing.expect(t, view_y(&transform.state.view) > caught && view_y(&transform.state.view) < rest_max_y + 120.0)
	apply_delta(&transform, {phase = .End})
	run_to_end(&transform, t_catch)
	testkit.expect_abs_diff_eq(t, view_y(&transform.state.view), rest_max_y, epsilon = 0.5)
	testing.expect(t, !transform_in_transition(&transform))
	testing.expect(t, !transform_is_gesture_in_progress(&transform))

	// South edge + Cancel also springs cleanly back to -rest_max_y.
	transform_jump_to(&transform, &Camera_Options{center = ll(-85.0, 0.0), zoom = 2.0})
	south_start := start_clock(&transform)
	apply_delta(&transform, {offset = sc(0.0, -120.0), phase = .Begin})
	south_pulled := view_y(&transform.state.view)
	testing.expectf(
		t,
		south_pulled < -rest_max_y - 20.0 && south_pulled > -rest_max_y - 120.0,
		"expected elastic south pull, got y=%v",
		south_pulled,
	)
	apply_delta(&transform, {phase = .Cancel})
	run_to_end(&transform, south_start)
	testkit.expect_abs_diff_eq(t, view_y(&transform.state.view), -rest_max_y, epsilon = 0.5)
}

@(test)
camera__transform__tests__elastic__pan_width_and_height_corner_rubber_bands_without_antimeridian_wrap :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	err := limit(&transform, proc(limits: ^Camera_Limits) {
		limits.constrain_mode = .Width_And_Height
	})
	testing.expect(t, err == nil)
	// At zoom 2, world_size = 2048, viewport = 512x512 -> rest_max_x = rest_max_y = 768 px.
	rest_max := f64(768.0)
	transform_jump_to(&transform, &Camera_Options{center = ll(85.0, -180.0), zoom = 2.0})
	testkit.expect_abs_diff_eq(t, view_x(&transform.state.view), rest_max, epsilon = 1e-3)
	testkit.expect_abs_diff_eq(t, view_y(&transform.state.view), rest_max, epsilon = 1e-3)
	start := start_clock(&transform)

	// Drag right+down pulls center past both west and north edges.
	apply_delta(&transform, {offset = sc(140.0, 140.0), phase = .Begin})
	x := view_x(&transform.state.view)
	y := view_y(&transform.state.view)
	testing.expectf(
		t,
		x > rest_max + 25.0 && x < rest_max + 120.0,
		"expected west overscroll without wrap, got x=%v",
		x,
	)
	testing.expectf(t, y > rest_max + 25.0 && y < rest_max + 120.0, "expected north overscroll, got y=%v", y)
	testing.expect(t, has_state(&transform))

	apply_delta(&transform, {phase = .End})
	run_to_end(&transform, start)
	testkit.expect_abs_diff_eq(t, view_x(&transform.state.view), rest_max, epsilon = 0.5)
	testkit.expect_abs_diff_eq(t, view_y(&transform.state.view), rest_max, epsilon = 0.5)
	testing.expect(t, !transform_in_transition(&transform))
}

@(test)
camera__transform__tests__elastic__pan_screen_bounds_rubber_bands_and_cushions_momentum_wall_hit :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	bounds := mln_style.lat_lng_bounds_hull(ll(35.0, -125.0), ll(40.0, -120.0))
	testing.expect(t, limit_screen_to(&transform, bounds) == nil)
	transform_jump_to(&transform, &Camera_Options{center = ll(39.5, -120.5), zoom = 8.0})
	resting_ne_x := view_x(&transform.state.view)
	resting_ne_y := view_y(&transform.state.view)
	start := start_clock(&transform)

	// Drag further northeast (content left+down -> center east+north -> x decreases, y increases).
	apply_delta(&transform, {offset = sc(-120.0, 120.0), phase = .Begin})
	testing.expectf(t, view_x(&transform.state.view) < resting_ne_x - 20.0, "expected east elastic overscroll")
	testing.expectf(t, view_y(&transform.state.view) > resting_ne_y + 20.0, "expected north elastic overscroll")
	apply_delta(&transform, {phase = .End})
	run_to_end(&transform, start)
	testkit.expect_abs_diff_eq(t, view_x(&transform.state.view), resting_ne_x, epsilon = 0.5)
	testkit.expect_abs_diff_eq(t, view_y(&transform.state.view), resting_ne_y, epsilon = 0.5)

	// Fling momentum into the east bound from just inside it -> cushions past
	// resting_ne_x and springs back to rest.
	transform_jump_to(&transform, &Camera_Options{center = ll(37.5, -120.8), zoom = 8.0})
	fling_start := start_clock(&transform)
	set_momentum(&transform, {pan = capped_friction(250 * time.Millisecond, 10.0, 800.0)})
	apply_delta(&transform, {phase = .End, release = released({pan = sc(-1400.0, 0.0)})})

	min_x := f64(math.INF_F64)
	for step in 1 ..= 45 {
		run_to(&transform, fling_start, f64(step) * 0.02)
		min_x = support.min_num(min_x, view_x(&transform.state.view))
		testing.expect(t, has_state(&transform))
	}
	testing.expectf(
		t,
		min_x < resting_ne_x - 3.0 && min_x > resting_ne_x - 120.0,
		"expected east momentum wall cushion past %v, got min_x=%v",
		resting_ne_x,
		min_x,
	)
	run_to_end(&transform, fling_start)
	testkit.expect_abs_diff_eq(t, view_x(&transform.state.view), resting_ne_x, epsilon = 0.5)
	testing.expect(t, !transform_in_transition(&transform))
}

@(test)
camera__transform__tests__elastic__pan_rotated_map_slides_freely_along_unconstrained_axis_while_rubber_banding_north :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	err := limit(&transform, proc(limits: ^Camera_Limits) {
		limits.bearing = Bearing_Limit_Free{}
	})
	testing.expect(t, err == nil)
	rest_max_y := f64(768.0)
	transform_jump_to(&transform, &Camera_Options{center = ll(85.0, 0.0), zoom = 2.0, bearing = 45.0})
	testkit.expect_abs_diff_eq(t, view_y(&transform.state.view), rest_max_y, epsilon = 1e-3)
	start_x := view_x(&transform.state.view)
	start := start_clock(&transform)

	// At 45° bearing, dragging straight down on screen moves both north (constrained)
	// and west/east (unconstrained).
	apply_delta(&transform, {offset = sc(0.0, 120.0), phase = .Begin})
	pulled_x := view_x(&transform.state.view)
	pulled_y := view_y(&transform.state.view)
	testing.expectf(
		t,
		pulled_y > rest_max_y + 15.0 && pulled_y < rest_max_y + 120.0,
		"expected north overscroll, got %v",
		pulled_y,
	)
	testing.expectf(
		t,
		abs(pulled_x - start_x) > 50.0,
		"expected free movement along unconstrained axis, dx=%v",
		pulled_x - start_x,
	)

	// Release with horizontal screen velocity (at 45° bearing, screen +X has
	// both unconstrained world-X and northward world-Y components): Y springs
	// back to rest_max_y while X coasts smoothly rather than stopping dead.
	set_momentum(&transform, {pan = MOMENTUM_DECAY_DEFAULT})
	apply_delta(&transform, {phase = .End, release = released({pan = sc(600.0, 0.0)})})
	run_to_end(&transform, start)
	testkit.expect_abs_diff_eq(t, view_y(&transform.state.view), rest_max_y, epsilon = 0.5)
	testing.expectf(
		t,
		abs(view_x(&transform.state.view) - pulled_x) > 10.0,
		"expected unconstrained axis to coast on release",
	)
}

@(test)
camera__transform__tests__elastic__pan_globe_poles_rubber_band_at_high_zoom_and_stay_free_at_low_zoom :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	transform_set_projection(&transform, view_projection_vertical_perspective())
	// At zoom 5, globe max_latitude is ~85.051°.
	transform_jump_to(&transform, &Camera_Options{center = ll(85.0, 0.0), zoom = 5.0})
	max_lat := vertical_perspective_projection_max_latitude(
		view_size(&transform.state.view),
		view_apparent_zoom(&transform.state.view),
	)
	testing.expectf(t, max_lat < 86.0, "expected Mercator-capped globe pole limit at z5, got %v", max_lat)
	start := start_clock(&transform)

	// Drag north past the pole limit -> rubber-bands into (max_lat, 89.9°) and
	// springs back cleanly to max_lat.
	apply_delta(&transform, {offset = sc(0.0, 120.0), phase = .Begin})
	pulled_lat := center(&transform).lat
	testing.expectf(
		t,
		pulled_lat > max_lat + 0.05 && pulled_lat < 89.9,
		"expected elastic globe pole overscroll in (%v, 89.9), got %v",
		max_lat,
		pulled_lat,
	)
	testing.expect(t, has_state(&transform))

	apply_delta(&transform, {phase = .End})
	testing.expect(t, transform_in_transition(&transform))
	run_to_end(&transform, start)
	testkit.expect_abs_diff_eq(t, center(&transform).lat, max_lat, epsilon = 0.05)
	testing.expect(t, !transform_in_transition(&transform))

	// At low zoom (z1 <= 1.5), globe max_latitude is 90° (no pole wall -> no spring).
	transform_jump_to(&transform, &Camera_Options{center = ll(88.0, 0.0), zoom = 1.0})
	start_clock(&transform)
	apply_delta(&transform, {offset = sc(0.0, 80.0), phase = .Begin})
	apply_delta(&transform, {phase = .End})
	testing.expectf(
		t,
		!transform_in_transition(&transform),
		"low-zoom globe pole should stay free without spring-back",
	)

	// Globe with geographic bounds: dragging past east+north rubber-bands both
	// longitude and latitude and springs back inside bounds.
	bounds := mln_style.lat_lng_bounds_hull(ll(20.0, -10.0), ll(40.0, 10.0))
	err := limit(&transform, proc(limits: ^Camera_Limits, data: ^mln_style.Lat_Lng_Bounds) {
			limits.bounds = data^
		}, &bounds)
	testing.expect(t, err == nil)
	transform_jump_to(&transform, &Camera_Options{center = ll(40.0, 10.0), zoom = 4.0})
	bounded_start := start_clock(&transform)
	apply_delta(&transform, {offset = sc(-100.0, 100.0), phase = .Begin})
	testing.expectf(t, center(&transform).lat > 40.5, "expected globe north bound overscroll")
	testing.expectf(t, center(&transform).lon > 10.5, "expected globe east bound overscroll")
	apply_delta(&transform, {phase = .End})
	run_to_end(&transform, bounded_start)
	testkit.expect_abs_diff_eq(t, center(&transform).lat, 40.0, epsilon = 0.05)
	testkit.expect_abs_diff_eq(t, center(&transform).lon, 10.0, epsilon = 0.05)
}

@(test)
camera__transform__tests__elastic__pan_momentum_wall_hit_cushions_diagonally_and_slides_along_wall :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	// At zoom 2, rest_max_y = 768 px. Start 20 px below the north wall.
	rest_max_y := f64(768.0)
	near_north := mln_style.world_mapping_unproject_from_center(
		view_world(&transform.state.view),
		&{0.0, -(rest_max_y - 20.0)},
		4.0,
		.Unwrapped,
	)
	transform_jump_to(&transform, &Camera_Options{center = near_north, zoom = 2.0})
	start := start_clock(&transform)
	start_x := view_x(&transform.state.view)

	// Diagonal fling into the north wall: cushions Y past rest_max_y while
	// smoothly coasting X.
	set_momentum(&transform, {pan = capped_friction(250 * time.Millisecond, 10.0, 800.0)})
	apply_delta(&transform, {phase = .End, release = released({pan = sc(800.0, 1200.0)})})

	max_y := f64(math.NEG_INF_F64)
	for step in 1 ..= 45 {
		run_to(&transform, start, f64(step) * 0.02)
		max_y = support.max_num(max_y, view_y(&transform.state.view))
	}
	testing.expectf(
		t,
		max_y > rest_max_y + 5.0 && max_y < rest_max_y + 120.0,
		"expected north wall cushion, got max_y=%v",
		max_y,
	)
	run_to_end(&transform, start)
	testkit.expect_abs_diff_eq(t, view_y(&transform.state.view), rest_max_y, epsilon = 0.5)
	testing.expectf(t, view_x(&transform.state.view) > start_x + 30.0, "expected diagonal fling to coast along X")

	// Near-parallel slide along the north wall (vy <= PAN_VEL_EPS) continues
	// gliding horizontally without prematurely stopping.
	transform_jump_to(&transform, &Camera_Options{center = ll(85.0, 0.0), zoom = 2.0})
	slide_start := start_clock(&transform)
	slide_x0 := view_x(&transform.state.view)
	apply_delta(&transform, {phase = .End, release = released({pan = sc(900.0, 5.0)})})
	run_to_end(&transform, slide_start)
	testkit.expect_abs_diff_eq(t, view_y(&transform.state.view), rest_max_y, epsilon = 0.5)
	testing.expectf(t, view_x(&transform.state.view) > slide_x0 + 150.0, "expected wall slide to glide freely along X")
}

@(test)
camera__transform__tests__elastic__simultaneous_zoom_and_pan_overscroll_lands_in_mutually_legal_pose :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	bounds := mln_style.lat_lng_bounds_hull(ll(35.0, -125.0), ll(40.0, -120.0))
	testing.expect(t, limit_screen_to(&transform, bounds) == nil)
	domain := transform_state_domain(&transform.state)
	min_screen_zoom, has_floor := camera_domain_screen_floor(&domain)
	testing.expect(t, has_floor)
	transform_jump_to(&transform, &Camera_Options{center = ll(37.5, -122.5), zoom = min_screen_zoom})
	start := start_clock(&transform)

	// Zoom out below screen-bounds min zoom AND pan past the bounds in one gesture.
	apply_delta(&transform, {offset = sc(120.0, 120.0), scale = 0.5, phase = .Begin})
	testing.expectf(
		t,
		view_zoom(&transform.state.view) < min_screen_zoom - 0.1,
		"expected zoom overscroll below screen min",
	)
	testing.expect(t, has_state(&transform))

	apply_delta(&transform, {phase = .End})
	run_to_end(&transform, start)

	// Final resting pose must satisfy both zoom and screen-bounds constraints.
	testing.expect(t, view_zoom(&transform.state.view) >= min_screen_zoom - 1e-4)
	check_cam := transform_camera_options(&transform)
	landed_center, has_landed := check_cam.center.?
	testing.expect(t, has_landed)
	_, check := transform_state_plan_position(&transform.state, &check_cam, AXIS_REGIMES_RESTING)
	testkit.expect_abs_diff_eq(t, f64(check), view_zoom(&transform.state.view), epsilon = 1e-4)
	planned_center, has_planned := check_cam.center.?
	testing.expect(t, has_planned)
	testkit.expect_abs_diff_eq(t, planned_center.lat, landed_center.lat, epsilon = 1e-3)
	testkit.expect_abs_diff_eq(t, planned_center.lon, landed_center.lon, epsilon = 1e-3)
}

@(test)
camera__transform__tests__elastic__programmatic_jump_and_disabled_pan_elasticity_enforce_strict_pan_bounds :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	rest_max_y := f64(768.0)
	transform_jump_to(&transform, &Camera_Options{center = ll(85.0, 0.0), zoom = 2.0})
	start := start_clock(&transform)

	// Overscroll north, release, and interrupt mid-spring with jump_to.
	apply_delta(&transform, {offset = sc(0.0, 120.0), phase = .Begin})
	apply_delta(&transform, {phase = .End})
	run_to(&transform, start, 0.03)
	testing.expect(t, view_y(&transform.state.view) > rest_max_y + 1.0)

	transform_jump_to(&transform, &Camera_Options{center = ll(89.0, 0.0), zoom = 2.0})
	testkit.expect_abs_diff_eq(t, view_y(&transform.state.view), rest_max_y, epsilon = 1e-3)
	testing.expect(t, !transform_in_transition(&transform))

	// Disabling pan elasticity alone restores hard pan walls while zoom stays elastic.
	err := limit(&transform, proc(limits: ^Camera_Limits) {
		limits.max_zoom = 10.0
		limits.elasticity.pan = AXIS_ELASTICITY_NONE
	})
	testing.expect(t, err == nil)
	transform_jump_to(&transform, &Camera_Options{center = ll(85.0, 0.0), zoom = 2.0})
	apply_delta(&transform, {offset = sc(0.0, 120.0), phase = .Begin})
	testkit.expect_abs_diff_eq(t, view_y(&transform.state.view), rest_max_y, epsilon = 1e-3)
}

@(test)
camera__transform__tests__elastic__pan_spring_preserves_in_range_anchored_scalar_momentum :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	rest_max_y := f64(768.0)
	transform_jump_to(&transform, &Camera_Options{center = ll(85.0, 0.0), zoom = 2.0})
	start := start_clock(&transform)

	// Overscroll pan north, then release with an in-range anchored zoom glide.
	apply_delta(&transform, {offset = sc(0.0, 100.0), phase = .Begin})
	testing.expect(t, view_y(&transform.state.view) > rest_max_y + 15.0)

	set_momentum(&transform, {zoom = capped_friction(200 * time.Millisecond, 0.05, 2.0)})
	apply_delta(&transform, {phase = .End, release = released({zoom = 3.0, zoom_anchor = sc(320.0, 200.0)})})

	run_to_end(&transform, start)
	testing.expectf(
		t,
		view_zoom(&transform.state.view) > 2.3,
		"expected anchored zoom glide to survive pan spring, got zoom=%v",
		view_zoom(&transform.state.view),
	)
	testing.expect(t, !transform_in_transition(&transform))
}

@(test)
camera__transform__tests__elastic__globe_screen_bounds_use_inset_resting_edges :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	transform_set_projection(&transform, view_projection_vertical_perspective())
	bounds := mln_style.lat_lng_bounds_hull(ll(-10.0, -10.0), ll(10.0, 10.0))
	testing.expect(t, limit_screen_to(&transform, bounds) == nil)
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 4.375), zoom = 5.0})
	inset_east := center(&transform).lon
	testing.expectf(t, inset_east < 5.0, "expected Screen-inset east edge ~4.375°, got %v", inset_east)
	start := start_clock(&transform)

	// Drag east past the Screen-inset edge (still inside geographic 10°):
	// must rubber-band and spring back to the Screen-inset edge on release.
	apply_delta(&transform, {offset = sc(-100.0, 0.0), phase = .Begin})
	testing.expectf(t, center(&transform).lon > inset_east + 0.2, "expected elastic overscroll past inset edge")
	apply_delta(&transform, {phase = .End})
	testing.expectf(t, transform_in_transition(&transform), "expected release spring back to Screen-inset edge")
	run_to_end(&transform, start)
	testkit.expect_abs_diff_eq(t, center(&transform).lon, inset_east, epsilon = 0.05)
}

@(test)
camera__transform__tests__elastic__globe_pan_wall_bounce_preserves_concurrent_zoom_glide :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	transform_set_projection(&transform, view_projection_vertical_perspective())
	bounds := mln_style.lat_lng_bounds_hull(ll(-20.0, -20.0), ll(20.0, 20.0))
	err := limit(&transform, proc(limits: ^Camera_Limits, data: ^mln_style.Lat_Lng_Bounds) {
			limits.bounds = data^
		}, &bounds)
	testing.expect(t, err == nil)
	// Start inside the north bound on the globe so momentum glides into the wall.
	transform_jump_to(&transform, &Camera_Options{center = ll(18.0, 0.0), zoom = 3.0})
	start := start_clock(&transform)

	set_momentum(
		&transform,
		{
			pan = capped_friction(250 * time.Millisecond, 10.0, 600.0),
			zoom = capped_friction(250 * time.Millisecond, 0.05, 2.0),
		},
	)
	apply_delta(&transform, {phase = .End, release = released({pan = sc(0.0, 800.0), zoom = 2.5})})

	max_lat := f64(math.NEG_INF_F64)
	for step in 1 ..= 50 {
		run_to(&transform, start, f64(step) * 0.02)
		max_lat = support.max_num(max_lat, center(&transform).lat)
	}
	testing.expectf(t, max_lat > 20.3, "expected globe north wall cushion, got max_lat=%v", max_lat)
	run_to_end(&transform, start)
	testkit.expect_abs_diff_eq(t, center(&transform).lat, 20.0, epsilon = 0.05)
	testing.expectf(
		t,
		view_zoom(&transform.state.view) > 3.5,
		"expected unanchored zoom glide to survive globe pan wall bounce, got zoom=%v",
		view_zoom(&transform.state.view),
	)
}

@(test)
camera__transform__tests__elastic__pan_wall_slide_with_sub_bounce_damped_velocity_keeps_tangential_distance :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// Perpendicular velocity 28 px/s exceeds PAN_VEL_EPS (20 px/s) before
	// resistance, but drops to 28 * 0.55 = 15.4 px/s after resistance so no
	// wall bounce triggers; full horizontal travel must be preserved.
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	err := limit(&transform, proc(limits: ^Camera_Limits) {
		limits.elasticity = CAMERA_ELASTICITY_DEFAULT
		limits.constrain_mode = .Height_Only
	})
	testing.expect(t, err == nil)
	transform_jump_to(&transform, &Camera_Options{center = ll(85.0, 0.0), zoom = 2.0})
	rest_max_y := view_y(&transform.state.view)
	start := start_clock(&transform)
	x0 := view_x(&transform.state.view)

	set_momentum(&transform, {pan = capped_friction(250 * time.Millisecond, 10.0, 800.0)})
	apply_delta(&transform, {phase = .End, release = released({pan = sc(900.0, 28.0)})})
	run_to_end(&transform, start)
	testkit.expect_abs_diff_eq(t, view_y(&transform.state.view), rest_max_y, epsilon = 0.5)
	testing.expectf(
		t,
		view_x(&transform.state.view) > x0 + 250.0,
		"sub-bounce damped wall slide dropped tangential pan: dx=%v",
		view_x(&transform.state.view) - x0,
	)
}

@(test)
camera__transform__tests__elastic__finished_pitch_spring_clamps_against_concurrent_zoom_glide_ceiling :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	err := limit(&transform, proc(limits: ^Camera_Limits) {
		limits.elasticity = CAMERA_ELASTICITY_DEFAULT
		limits.max_pitch = Pitch_Limit_Curve {
			low_zoom   = 4.0,
			high_zoom  = 8.0,
			low_pitch  = 20.0,
			high_pitch = 60.0,
			curve      = mln_style.CUBIC_BEZIER_INTERPOLATOR_LINEAR,
		}
	})
	testing.expect(t, err == nil)
	transform_jump_to(&transform, &Camera_Options{zoom = 8.0, pitch = 60.0})
	start := start_clock(&transform)
	// Pull pitch slightly past the z=8 ceiling (60°), then release with a
	// downward zoom glide so both finish together at a lower zoom ceiling.
	apply_delta(&transform, {phase = .Begin, pitch = 5.0})
	testing.expect(t, math.to_degrees(view_pitch(&transform.state.view)) > 60.0)

	set_momentum(&transform, {zoom = capped_friction(120 * time.Millisecond, 0.05, 4.0)})
	apply_delta(&transform, {phase = .End, release = released({zoom = -6.0})})
	// Finish both in a single update: the finished pitch spring must not
	// suppress clamping against the lowered zoom ceiling.
	transform_update_transitions(&transform, time.tick_add(start, 5 * time.Second))
	legal_max := camera_limits_max_pitch_at(&transform.state.limits, f64(view_apparent_zoom(&transform.state.view)))
	landed_pitch := math.to_degrees(view_pitch(&transform.state.view))
	testing.expectf(
		t,
		landed_pitch <= legal_max + 1e-4,
		"pitch %v exceeded landed max pitch %v at zoom %v",
		landed_pitch,
		legal_max,
		view_zoom(&transform.state.view),
	)
}

@(test)
camera__transform__tests__elastic__cancelling_elastic_spring_does_not_poison_surviving_glide_outcome :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	err := limit(&transform, proc(limits: ^Camera_Limits) {
		limits.elasticity = CAMERA_ELASTICITY_DEFAULT
		limits.max_zoom = 8.0
	})
	testing.expect(t, err == nil)
	transform_jump_to(&transform, &Camera_Options{zoom = 8.0, bearing = 0.0})
	start := start_clock(&transform)

	// Overscroll zoom past max_zoom, then release with a concurrent bearing
	// glide so the Command_Group owns both a zoom spring and a bearing glide.
	apply_delta(&transform, {phase = .Begin, scale = 1.5})
	testing.expect(t, view_zoom(&transform.state.view) > 8.0)

	animation, ended := record_end()
	set_momentum(&transform, {bearing = capped_friction(200 * time.Millisecond, 1.0, 90.0)})
	apply_delta(&transform, {phase = .End, release = released({bearing = 120.0}), animation = animation})

	// A non-overlapping command on pitch cancels the elastic zoom spring while
	// leaving the bearing glide alive; when the glide finishes naturally, the
	// momentum command must still report `.Completed`.
	transform_jump_to(&transform, &Camera_Options{pitch = 15.0})
	expect_absent(t, end_log_get(&ended, &transform))
	run_to_end(&transform, start)
	testing.expect_value(t, outcome(&transform, &ended), Transition_Outcome.Completed)
}

// A resize while a rubber band springs back moves the picture as a resize at
// rest does, and the spring goes on around its anchor's location at the
// pixel the resize moved it to.
@(test)
camera__transform__tests__elastic__a_resize_during_a_spring_back_holds_the_anchor_where_the_resize_moved_it :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(1000, 800)
	defer transform_destroy(&transform)
	testing.expect(t, limit_max_zoom(&transform, 10.0) == nil)
	transform_jump_to(&transform, &Camera_Options{center = ll(10.0, 20.0), zoom = 10.0})
	anchor := sc(200.0, 600.0)
	held := location_at(&transform, anchor)
	start := start_clock(&transform)
	apply_delta(&transform, {scale = 2.0, anchor = anchor, phase = .Begin})
	apply_delta(&transform, {phase = .End})
	testing.expect(t, transform_in_transition(&transform))

	testing.expect(t, transform_resize(&transform, {600, 500}) == nil)
	moved := transform_lat_lng_to_screen_coordinate(&transform, &held)
	run_to_end(&transform, start)
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 10.0, epsilon = 1e-6)
	pixel := transform_lat_lng_to_screen_coordinate(&transform, &held)
	testkit.expect_abs_diff_eq(t, pixel.x, moved.x, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, pixel.y, moved.y, epsilon = 1e-6)
}

@(test)
camera__transform__tests__elastic__filtered_cancel_preserves_surviving_spring_with_different_transition_id :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	testing.expect(t, limit_max_zoom(&transform, 10.0) == nil)
	transform_jump_to(&transform, &Camera_Options{zoom = 10.0})
	start := start_clock(&transform)

	// Overscroll zoom and end with transition ID 77 to start a zoom return spring.
	apply_delta(&transform, {scale = 2.0, phase = .Begin})
	animation := Animation_Options {
		transition_id = 77,
	}
	ended := end_log_install(&animation)
	apply_delta(&transform, {phase = .End, animation = animation})
	testing.expect(t, view_zoom(&transform.state.view) > 10.05)
	testing.expect(t, transform_in_transition(&transform))

	// A filtered Begin + Cancel with another transition ID must leave spring 77
	// untouched rather than replacing it with a second spring.
	apply_delta(&transform, {phase = .Begin, interrupt_only = 88})
	apply_delta(&transform, {phase = .Cancel, interrupt_only = 88})
	expect_absent(t, end_log_get(&ended, &transform))
	testing.expect(t, transform_in_transition(&transform))
	testing.expect(t, view_zoom(&transform.state.view) > 10.05)
	run_to_end(&transform, start)
	testing.expect_value(t, outcome(&transform, &ended), Transition_Outcome.Completed)
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 10.0, epsilon = 1e-6)
}

@(test)
camera__transform__tests__elastic__filtered_begin_then_end_fling_over_surviving_spring_stays_continuous :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	testing.expect(t, limit_max_zoom(&transform, 10.0) == nil)
	transform_jump_to(&transform, &Camera_Options{zoom = 10.0})
	start := start_clock(&transform)

	// Overscroll zoom and end with transition ID 77 to start a zoom return spring.
	apply_delta(&transform, {scale = 2.0, phase = .Begin})
	animation := Animation_Options {
		transition_id = 77,
	}
	ended := end_log_install(&animation)
	apply_delta(&transform, {phase = .End, animation = animation})
	overscrolled := view_zoom(&transform.state.view)
	testing.expect(t, overscrolled > 10.05)

	// Filtered Begin preserves spring 77; releasing with an inward zoom fling
	// replaces it with a new spring from the overscrolled zoom rather than
	// clamping immediately to max_zoom.
	apply_delta(&transform, {phase = .Begin, interrupt_only = 88})
	apply_delta(&transform, {phase = .End, release = released({zoom = -1.0})})
	testing.expect_value(t, outcome(&transform, &ended), Transition_Outcome.Replaced)
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), overscrolled, epsilon = 1e-9)
	testing.expect(t, transform_in_transition(&transform))
	run_to_end(&transform, start)
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 10.0, epsilon = 1e-6)
}
