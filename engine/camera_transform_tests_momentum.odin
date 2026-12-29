#+test
#+private file
package mln_engine

import "core:fmt"
import "core:math"
import "core:testing"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// Momentum: the glides that carry a gesture on, how they decay, settle
// and give way, and the plans they follow.

start_momentum :: proc(transform: ^Transform, momentum: ^Momentum_Plan, animation := Animation_Options{}) {
	animation := animation
	transform_start_momentum(transform, momentum, &animation)
}

momentum_end :: proc(transform: ^Transform, ended: ^End_Log, loc := #caller_location) -> Transition_End {
	end, has_ended := end_log_get(ended, transform)
	fmt.assertf(has_ended, "the momentum ended", loc = loc)
	return end
}

location_at :: proc(
	transform: ^Transform,
	point: Screen_Coordinate,
	wrap_mode: mln_style.Wrap_Mode,
	loc := #caller_location,
) -> mln_style.Lat_Lng {
	point := point
	location, err := transform_screen_coordinate_to_lat_lng(transform, &point, wrap_mode)
	fmt.assertf(err == nil, "%v shows no location", point, loc = loc)
	return location
}

@(test)
camera__transform__tests__momentum__momentum_slows_each_part_by_friction :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(1000, 1000)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{center = ll(10.0, 20.0), zoom = 8.0, pitch = 10.0})
	center_ := view_center(&transform.state.view, .Wrapped)

	momentum: Momentum_Plan
	momentum.zoom.glide = tests_glide(f64(1.0), friction(250 * time.Millisecond, 0.01))
	momentum.bearing.glide = plain(f64(-10.0))
	momentum.pitch.glide = plain(f64(5.0))
	animation, ended := record_end()
	start := start_clock(&transform)
	start_momentum(&transform, &momentum, animation)
	testing.expect(t, transform_in_transition(&transform))

	// A speed v that decays at rate k has moved (v / k)(1 - e^(-kt)).
	zoom_rate := friction_rate(250 * time.Millisecond)
	transform_update_transitions(&transform, time.tick_add(start, 500 * time.Millisecond))
	testkit.expect_abs_diff_eq(
		t,
		view_zoom(&transform.state.view),
		8.0 + 1.0 / zoom_rate * -support.expm1(-zoom_rate * 0.5),
		epsilon = 1e-9,
	)
	expect_absent(t, end_log_get(&ended, &transform))

	// Each part stops at its stop speed, so it moves (v - stop) / k.
	rate := friction_rate(140 * time.Millisecond)
	transform_update_transitions(&transform, time.tick_add(start, 3 * time.Second))
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 8.0 + (1.0 - 0.01) / zoom_rate, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), -(10.0 - 1.0) / rate, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, pitch_degrees(&transform), 10.0 + (5.0 - 1.0) / rate, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, view_center(&transform.state.view, .Wrapped).lat, center_.lat, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, view_center(&transform.state.view, .Wrapped).lon, center_.lon, epsilon = 1e-9)
	end := momentum_end(&transform, &ended)
	testing.expect_value(t, end.outcome, Transition_Outcome.Completed)
	testing.expect(t, !transform_in_transition(&transform))
}

@(test)
camera__transform__tests__momentum__momentum_pans_its_distance_on_screen :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(1000, 1000)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{center = ll(10.0, 20.0), zoom = 8.0})
	center_ := view_center(&transform.state.view, .Wrapped)
	momentum := panning(sc(1200.0, -500.0), MOMENTUM_DECAY_DEFAULT)
	start := start_clock(&transform)
	start_momentum(&transform, &momentum)
	rate := friction_rate(140 * time.Millisecond)

	transform_update_transitions(&transform, time.tick_add(start, 100 * time.Millisecond))
	moved := -support.expm1(-rate * 0.1) / rate
	point := transform_lat_lng_to_screen_coordinate(&transform, &center_)
	testkit.expect_abs_diff_eq(t, point.x, 500.0 + 1200.0 * moved, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, point.y, 500.0 - 500.0 * moved, epsilon = 1e-6)

	transform_update_transitions(&transform, time.tick_add(start, 3 * time.Second))
	distance := (1300.0 - 1.0) / rate
	point = transform_lat_lng_to_screen_coordinate(&transform, &center_)
	testkit.expect_abs_diff_eq(t, point.x, 500.0 + distance * 1200.0 / 1300.0, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, point.y, 500.0 - distance * 500.0 / 1300.0, epsilon = 1e-6)
	testing.expect(t, !transform_in_transition(&transform))
}

@(test)
camera__transform__tests__momentum__momentum_pan_at_extreme_pitch_caps_vertical_speed :: proc(t: ^testing.T) {
	testkit.begin(t)
	glide_world_px :: proc(t: ^testing.T, velocity: Screen_Coordinate) -> (dx, dy: f64) {
		transform := sized(800, 600)
		defer transform_destroy(&transform)
		err := limit(&transform, proc(limits: ^Camera_Limits) {
			limits.max_pitch = f64(85.0)
		})
		testing.expect(t, err == nil)
		transform_jump_to(&transform, &Camera_Options{center = ll(30.0, 20.0), zoom = 12.0, pitch = 85.0})
		view := &transform.state.view
		from := view_center(view, .Unwrapped)
		before := mln_style.world_mapping_project(view_world(view), &from, view_scale(view))
		momentum := panning(velocity, MOMENTUM_DECAY_DEFAULT)
		start := start_clock(&transform)
		start_momentum(&transform, &momentum)
		transform_update_transitions(&transform, time.tick_add(start, 3 * time.Second))
		testing.expect(t, !transform_in_transition(&transform))
		view = &transform.state.view
		to := view_center(view, .Unwrapped)
		after := mln_style.world_mapping_project(view_world(view), &to, view_scale(view))
		return after.x - before.x, after.y - before.y
	}

	rate := friction_rate(140 * time.Millisecond)
	screen_distance := (1000.0 - 1.0) / rate
	vdx, vdy := glide_world_px(t, sc(0.0, -1000.0))
	testkit.expect_abs_diff_eq(t, vdx, 0.0, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, vdy, screen_distance * 3.0, epsilon = 1e-2)

	hdx, hdy := glide_world_px(t, sc(1000.0, 0.0))
	testkit.expect_abs_diff_eq(t, -hdx, screen_distance, epsilon = 1e-2)
	testkit.expect_abs_diff_eq(t, hdy, 0.0, epsilon = 1e-6)
}

// Momentum pans the globe as a drag around the view center does, and its
// zoom keeps the planet's size as the latitude changes.
@(test)
camera__transform__tests__momentum__momentum_pans_the_globe_as_a_drag_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := square_globe(ll(10.0, 20.0), 3.0)
	defer transform_destroy(&transform)
	start := view_center(&transform.state.view, .Wrapped)
	momentum := panning(sc(0.0, 800.0), MOMENTUM_DECAY_DEFAULT)
	begin := start_clock(&transform)
	start_momentum(&transform, &momentum)
	transform_update_transitions(&transform, time.tick_add(begin, 3 * time.Second))
	testing.expect(t, !transform_in_transition(&transform))
	end := view_center(&transform.state.view, .Wrapped)
	testing.expectf(t, end.lat > start.lat + 1.0, "%v", end.lat)
	globe_projection := view_projection_vertical_perspective()
	defer view_projection_destroy(&globe_projection)
	testkit.expect_abs_diff_eq(
		t,
		f64(view_projection_apparent_zoom(&globe_projection, Mercator_Zoom(3.0), start.lat)),
		f64(view_apparent_zoom(&transform.state.view)),
		epsilon = 1e-9,
	)
}

@(test)
camera__transform__tests__momentum__momentum_zoom_keeps_the_globes_minimum_at_the_latitude__case_1_zoom_out :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	momentum_zoom_keeps_the_globes_minimum_at_the_latitude(t, -3.0)
}

@(test)
camera__transform__tests__momentum__momentum_zoom_keeps_the_globes_minimum_at_the_latitude__case_2_zoom_in :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	momentum_zoom_keeps_the_globes_minimum_at_the_latitude(t, 3.0)
}

// Momentum zoom on the globe keeps to the latitude's minimum zoom, which is
// below the map's toward the poles, as an ease does.
momentum_zoom_keeps_the_globes_minimum_at_the_latitude :: proc(t: ^testing.T, zoom_velocity: f64) {
	transform := square_globe(ll(80.0, 0.0), -2.0)
	defer transform_destroy(&transform)
	start := view_zoom(&transform.state.view)
	testing.expectf(t, start < 0.0, "%v", start)
	momentum: Momentum_Plan
	momentum.zoom.glide = plain(zoom_velocity)
	begin := start_clock(&transform)
	start_momentum(&transform, &momentum)
	transform_update_transitions(&transform, time.tick_add(begin, 16 * time.Millisecond))
	zoom := view_zoom(&transform.state.view)
	domain := transform_state_domain(&transform.state)
	latitude := view_center(&transform.state.view, .Wrapped).lat
	min_zoom := camera_domain_zoom(&domain, latitude, false).rest_min
	testing.expectf(t, zoom >= min_zoom - 1e-9, "%v: %v below %v", zoom_velocity, zoom, min_zoom)
	testing.expectf(t, abs(zoom - start) < 0.5, "%v: jumped from %v to %v", zoom_velocity, start, zoom)
	testing.expectf(t, (zoom > start) == (zoom_velocity > 0.0), "%v: %v -> %v", zoom_velocity, start, zoom)
}

// An eased glide follows its curve, and its speed is the curve's slope. A
// straight curve moves at an even speed.
@(test)
camera__transform__tests__momentum__momentum_follows_an_eased_glide :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(1000, 1000)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{zoom = 8.0})
	momentum: Momentum_Plan
	momentum.zoom.glide = tests_glide(f64(-2.0), even(2.0, 1 * time.Second))
	animation, ended := record_end()
	start := start_clock(&transform)
	start_momentum(&transform, &momentum, animation)
	transform_update_transitions(&transform, time.tick_add(start, 250 * time.Millisecond))
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 8.0 - 0.5, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, transform_current_glide_velocity(&transform, nil).zoom, -2.0, epsilon = 1e-6)
	transform_cancel_transitions(&transform)
	testing.expect_value(t, momentum_end(&transform, &ended).outcome, Transition_Outcome.Cancelled)

	start = start_clock(&transform)
	start_momentum(&transform, &momentum)
	transform_update_transitions(&transform, time.tick_add(start, 1 * time.Second))
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 8.0 - 0.5 - 2.0, epsilon = 1e-9)
	testing.expect(t, !transform_in_transition(&transform))
}

@(test)
camera__transform__tests__momentum__momentum_keeps_its_anchor_in_place :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := fixed_sized(1000, 1000)
	defer transform_destroy(&transform)
	transform_jump_to(
		&transform,
		&Camera_Options{center = ll(10.0, 20.0), zoom = 8.0, pitch = 20.0, center_altitude = 120.0},
	)
	anchor := sc(800.0, 300.0)
	ground := location_at(&transform, anchor, .Wrapped)
	momentum: Momentum_Plan
	momentum.pitch.glide = plain(f64(20.0))
	momentum.pitch.anchor = anchor
	start := start_clock(&transform)
	start_momentum(&transform, &momentum)
	transform_update_transitions(&transform, time.tick_add(start, 3 * time.Second))
	testing.expect(t, pitch_degrees(&transform) > 20.0)
	point := transform_lat_lng_to_screen_coordinate(&transform, &ground)
	// Restoring the altitude after the correction moves the view by far
	// less than a pixel.
	testkit.expect_abs_diff_eq(t, point.x, anchor.x, epsilon = 1e-4)
	testkit.expect_abs_diff_eq(t, point.y, anchor.y, epsilon = 1e-4)
	testkit.expect_abs_diff_eq(t, view_center_altitude(&transform.state.view), 120.0, epsilon = 1e-6)
}

@(test)
camera__transform__tests__momentum__momentum_caps_its_distance :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(1000, 1000)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{zoom = 8.0})
	decay := MOMENTUM_DECAY_DEFAULT
	decay.max_distance = 2.5
	momentum: Momentum_Plan
	momentum.zoom.glide = tests_glide(f64(50.0), decay)
	start := start_clock(&transform)
	start_momentum(&transform, &momentum)
	transform_update_transitions(&transform, time.tick_add(start, 3 * time.Second))
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 10.5, epsilon = 1e-9)
	testing.expect(t, !transform_in_transition(&transform))
}

@(test)
camera__transform__tests__momentum__momentum_tracks_its_current_glide_velocity :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(1000, 1000)
	defer transform_destroy(&transform)
	momentum := panning(sc(1000.0, 0.0), friction(1 * time.Second, 1.0))
	momentum.zoom.glide = tests_glide(f64(1.0), friction(1 * time.Second, 0.01))
	animation, ended := record_end()
	start := start_clock(&transform)
	start_momentum(&transform, &momentum, animation)
	transform_update_transitions(&transform, time.tick_add(start, 1 * time.Second))
	// After one half-life, each part moves at half its release speed.
	velocity := transform_current_glide_velocity(&transform, nil)
	testkit.expect_abs_diff_eq(t, velocity.pan.x, 500.0, epsilon = 1e-9)
	testing.expect_value(t, velocity.pan.y, 0.0)
	testkit.expect_abs_diff_eq(t, velocity.zoom, 0.5, epsilon = 1e-9)
	transform_cancel_transitions(&transform)
	end := momentum_end(&transform, &ended)
	testing.expect_value(t, end.outcome, Transition_Outcome.Cancelled)
	testing.expect(t, !transform_in_transition(&transform))
}

@(test)
camera__transform__tests__momentum__momentum_parts_give_way_to_commands :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(1000, 1000)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{zoom = 8.0})
	momentum := panning(sc(1000.0, 0.0), friction(1 * time.Second, 1.0))
	momentum.zoom.glide = tests_glide(f64(1.0), friction(1 * time.Second, 0.01))
	animation, ended := record_end()
	start := start_clock(&transform)
	start_momentum(&transform, &momentum, animation)
	testing.expect(t, transform_is_panning(&transform))
	testing.expect(t, transform_is_scaling(&transform))

	transform_jump_to(&transform, &Camera_Options{zoom = 3.0})
	expect_absent(t, end_log_get(&ended, &transform))
	testing.expect(t, transform_is_panning(&transform))
	testing.expect(t, !transform_is_scaling(&transform))
	before := view_center(&transform.state.view, .Wrapped)
	transform_update_transitions(&transform, time.tick_add(start, 500 * time.Millisecond))
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 3.0, epsilon = 1e-9)
	testing.expect(t, view_center(&transform.state.view, .Wrapped).lon != before.lon)

	transform_jump_to(&transform, &Camera_Options{center = ll(10.0, 20.0)})
	testing.expect_value(t, momentum_end(&transform, &ended).outcome, Transition_Outcome.Replaced)
	testing.expect(t, !transform_in_transition(&transform))
}

@(test)
camera__transform__tests__momentum__momentum_settles_on_targets :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := fixed_sized(1000, 1000)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{bearing = 84.0})
	rate := friction_rate(140 * time.Millisecond)
	// Moves (v - 1) / k = 4 degrees, then settles on the nearest of every 90.
	momentum: Momentum_Plan
	momentum.bearing.glide = plain(1.0 + 4.0 * rate)
	snap := DETENT_DISABLED
	snap.spacing = 90.0
	snap.snap_tolerance = 7.0
	snap.snap_duration = 200 * time.Millisecond
	momentum.bearing.snap = snap
	animation: Animation_Options
	finished := end_log_install(&animation)
	start := start_clock(&transform)
	start_momentum(&transform, &momentum, animation)
	transform_update_transitions(&transform, time.tick_add(start, 1 * time.Second))
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 88.0, epsilon = 1e-9)
	testing.expect_value(t, end_log_count(&finished, &transform), 0)
	testing.expect(t, transform_is_rotating(&transform))
	transform_update_transitions(&transform, time.tick_add(start, 1200 * time.Millisecond))
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 90.0, epsilon = 1e-9)
	testing.expect_value(t, end_log_count(&finished, &transform), 1)

	// Without motion, instant snaps settle at once: the bearing around the
	// circle, and the zoom on the nearest whole level. A value outside the
	// tolerance stays.
	instant :: proc(spacing, snap_tolerance: f64) -> Detent {
		detent := DETENT_DISABLED
		detent.spacing = spacing
		detent.snap_tolerance = snap_tolerance
		detent.snap_duration = 0
		return detent
	}
	snap_only: Momentum_Plan
	snap_only.bearing.snap = instant(360.0, 7.0)
	snap_only.zoom.snap = instant(1.0, 0.5)
	snap_only.pitch.snap = instant(90.0, 7.0)
	transform_jump_to(&transform, &Camera_Options{bearing = 355.0, zoom = 7.3, pitch = 30.0})
	start_momentum(&transform, &snap_only, animation)
	testing.expect_value(t, end_log_count(&finished, &transform), 2)
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 0.0, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 7.0, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, pitch_degrees(&transform), 30.0, epsilon = 1e-9)
	testing.expect(t, !transform_in_transition(&transform))

	// A spacing that doesn't divide the circle still finds the nearest
	// target around it: 270 is 1 degree from -89.
	uneven: Momentum_Plan
	uneven.bearing.snap = instant(270.0, 7.0)
	transform_jump_to(&transform, &Camera_Options{bearing = -89.0})
	start_momentum(&transform, &uneven, animation)
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), -90.0, epsilon = 1e-9)
}

@(test)
camera__transform__tests__momentum__momentum_stops_a_part_that_limits_hold :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(1000, 1000)
	defer transform_destroy(&transform)
	err := limit(&transform, proc(limits: ^Camera_Limits) {
		limits.max_zoom = 10.0
		limits.elasticity = CAMERA_ELASTICITY_NONE
	})
	testing.expect(t, err == nil)
	transform_jump_to(&transform, &Camera_Options{zoom = 10.0, pitch = 0.0})
	momentum: Momentum_Plan
	momentum.zoom.glide = tests_glide(f64(1.0), friction(140 * time.Millisecond, 0.01))
	momentum.pitch.glide = plain(f64(-20.0))
	animation, ended := record_end()
	start := start_clock(&transform)
	start_momentum(&transform, &momentum, animation)
	transform_update_transitions(&transform, time.tick_add(start, 20 * time.Millisecond))
	testing.expect(t, !transform_in_transition(&transform))
	testing.expect_value(t, momentum_end(&transform, &ended).outcome, Transition_Outcome.Completed)
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 10.0, epsilon = 1e-9)
}

// Momentum pitches a padded map up to the pitch limit, as a command can:
// padding that moves the center down the view doesn't lower the limit.
@(test)
camera__transform__tests__momentum__momentum_pitches_a_padded_map_to_the_limit :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(1000, 1000)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{zoom = 8.0, pitch = 40.0})
	padding := insets(400.0, 0.0, 0.0, 0.0)
	transform_set_padding(&transform, &padding, .Center)
	momentum: Momentum_Plan
	momentum.pitch.glide = plain(f64(200.0))
	start := start_clock(&transform)
	start_momentum(&transform, &momentum)
	transform_update_transitions(&transform, time.tick_add(start, 3 * time.Second))
	testing.expect(t, !transform_in_transition(&transform))
	domain := transform_state_domain(&transform.state)
	testkit.expect_abs_diff_eq(
		t,
		view_pitch(&transform.state.view),
		camera_domain_pitch(&domain, view_ground_zoom(&transform.state.view)).rest_max,
		epsilon = 1e-12,
	)
}

// A release too slow to glide, or a decay that can't, plans no glide; one
// past the speed cap glides as the cap does.
@(test)
camera__transform__tests__momentum__momentum_ignores_slow_releases_and_bad_decays :: proc(t: ^testing.T) {
	testkit.begin(t)
	pan := MOMENTUM_DECAY_PAN
	expect_absent(t, glide_plan_plan(150.0, &pan))
	expect_absent(t, glide_plan_plan(math.nan_f64(), &pan))
	uncapped := MOMENTUM_DECAY_DEFAULT
	expect_absent(t, glide_plan_plan(math.INF_F64, &uncapped))
	no_half_life := friction(0, 1.0)
	expect_absent(t, glide_plan_plan(100.0, &no_half_life))
	no_stop_speed := friction(100 * time.Millisecond, 0.0)
	expect_absent(t, glide_plan_plan(100.0, &no_stop_speed))
	// A release faster than the cap glides as the cap does.
	capped, capped_glides := glide_plan_plan(50_000.0, &pan)
	testing.expect(t, capped_glides)
	max_, max_glides := glide_plan_plan(10_000.0, &pan)
	testing.expect(t, max_glides)
	testing.expect_value(t, capped.distance, max_.distance)
	testing.expect_value(t, capped.duration, max_.duration)
	testkit.expect_abs_diff_eq(t, max_.distance, 9990.0 / friction_rate(140 * time.Millisecond), epsilon = 1e-9)
	// A curve that starts flat would start the glide at rest.
	flat := MOMENTUM_DECAY_DEFAULT
	flat.model = Momentum_Decay_Model_Curve {
		reference_speed = 1.0,
		duration = 1 * time.Second,
		exponent = 0.0,
		easing = {x1 = 0.0, y1 = 0.0, x2 = 0.25, y2 = 1.0},
	}
	expect_absent(t, glide_plan_plan(100.0, &flat))
	// A curve whose glide would shrink as the release speeds up is out of
	// range.
	fling := MOMENTUM_DECAY_ANDROID_FLING
	model, is_curve := fling.model.(Momentum_Decay_Model_Curve)
	testing.expect(t, is_curve)
	exponents := [?]f64{-1.0, -2.0}
	for exponent in exponents {
		model.exponent = exponent
		decay := MOMENTUM_DECAY_ANDROID_FLING
		decay.model = model
		testing.expectf(t, momentum_decay_validate(&decay) != nil, "%v", exponent)
		_, glides := glide_plan_plan(1000.0, &decay)
		testing.expectf(t, !glides, "%v", exponent)
	}
}

@(test)
camera__transform__tests__momentum__the_android_fling_preset_follows_androids_spline__case_1_medium :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	the_android_fling_preset_follows_androids_spline(t, 1000.0, 194.314, 555.182)
}

@(test)
camera__transform__tests__momentum__the_android_fling_preset_follows_androids_spline__case_2_slow :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	the_android_fling_preset_follows_androids_spline(t, 300.0, 24.024, 228.800)
}

@(test)
camera__transform__tests__momentum__the_android_fling_preset_follows_androids_spline__case_3_fast :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	the_android_fling_preset_follows_androids_spline(t, 4000.0, 2156.95, 1540.68)
}

// Android's fling, as its `OverScroller` plans it: the curve model with the
// preset's numbers gives the same distance and duration.
the_android_fling_preset_follows_androids_spline :: proc(t: ^testing.T, speed, distance, ms: f64) {
	fling := MOMENTUM_DECAY_ANDROID_FLING
	glide, glides := glide_plan_plan(speed, &fling)
	testing.expect(t, glides)
	testkit.expect_abs_diff_eq(t, glide.distance, distance, epsilon = distance * 1e-4)
	testkit.expect_abs_diff_eq(t, time.duration_seconds(glide.duration) * 1000.0, ms, epsilon = ms * 1e-4)
	testing.expect_value(t, glide.easing, MOMENTUM_EASING_ANDROID_FLING)
	// It starts at the release speed.
	testkit.expect_abs_diff_eq(t, glide.distance * glide_plan_speed(&glide, 0), speed, epsilon = speed * 1e-3)
}

@(test)
camera__transform__tests__momentum__the_android_fling_preset_respects_speed_and_distance_limits :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	fling := MOMENTUM_DECAY_ANDROID_FLING
	expect_absent(t, glide_plan_plan(40.0, &fling))
	// A release that would glide past the maximum distance glides it, at
	// the speed that does.
	fling.max_distance = 24.024
	short, glides := glide_plan_plan(1000.0, &fling)
	testing.expect(t, glides)
	testkit.expect_abs_diff_eq(t, short.distance, 24.024, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, time.duration_seconds(short.duration) * 1000.0, 228.800, epsilon = 0.01)
}

@(test)
camera__transform__tests__momentum__the_pans_default_friction_limits_its_release :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(1000, 1000)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 0.0), zoom = 8.0})

	// Slower than the pan's 200 px/s minimum: no glide.
	slow := panning(sc(150.0, 0.0), MOMENTUM_DECAY_PAN)
	start_momentum(&transform, &slow)
	testing.expect(t, !transform_in_transition(&transform))

	// Faster than its 10 000 px/s cap glides as the cap does.
	glide :: proc(speed: f64) -> f64 {
		transform := sized(1000, 1000)
		defer transform_destroy(&transform)
		transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 0.0), zoom = 8.0})
		start := view_center(&transform.state.view, .Unwrapped)
		momentum := panning(sc(speed, 0.0), MOMENTUM_DECAY_PAN)
		start_momentum(&transform, &momentum)
		transform_update_transitions(&transform, nil)
		return view_center(&transform.state.view, .Unwrapped).lon - start.lon
	}
	testkit.expect_abs_diff_eq(t, glide(20_000.0), glide(10_000.0), epsilon = 1e-9)
	testing.expect(t, abs(glide(10_000.0)) > abs(glide(5_000.0)))
}

// A curve pans along the release, its distance on screen.
@(test)
camera__transform__tests__momentum__a_curve_pans_along_the_release :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(1000, 1000)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{center = ll(10.0, 20.0), zoom = 8.0})
	center_ := view_center(&transform.state.view, .Wrapped)
	momentum := panning(sc(300.0, -400.0), even(500.0, 1 * time.Second))
	start := start_clock(&transform)
	start_momentum(&transform, &momentum)
	transform_update_transitions(&transform, time.tick_add(start, 500 * time.Millisecond))
	point := transform_lat_lng_to_screen_coordinate(&transform, &center_)
	testkit.expect_abs_diff_eq(t, point.x, 500.0 + 150.0, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, point.y, 500.0 - 200.0, epsilon = 1e-6)
	transform_update_transitions(&transform, time.tick_add(start, 1 * time.Second))
	point = transform_lat_lng_to_screen_coordinate(&transform, &center_)
	testkit.expect_abs_diff_eq(t, point.x, 500.0 + 300.0, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, point.y, 500.0 - 400.0, epsilon = 1e-6)
	testing.expect(t, !transform_in_transition(&transform))
}

@(test)
camera__transform__tests__momentum__polar_unbounded_pan_momentum_stays_at_mercator_pole :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Starting beyond ±LATITUDE_MAX under `Constrain_Mode.None`: a horizontal
	// 1,000 px momentum step snaps latitude once to LATITUDE_MAX, never
	// multiplying that correction across substeps into the opposite hemisphere.
	unbounded :: proc(limits: ^Camera_Limits) {limits.constrain_mode = .None}
	transform := sized(1000, 1000)
	defer transform_destroy(&transform)
	testing.expect(t, limit(&transform, unbounded) == nil)
	transform_jump_to(&transform, &Camera_Options{center = ll(89.0, 0.0), zoom = 4.0})
	start := start_clock(&transform)
	east := panning(sc(1000.0, 0.0), even(1000.0, 1 * time.Second))
	start_momentum(&transform, &east)
	transform_update_transitions(&transform, time.tick_add(start, 1 * time.Second))
	landed := view_center(&transform.state.view, .Unwrapped)
	testkit.expect_abs_diff_eq(t, landed.lat, mln_style.LATITUDE_MAX, epsilon = 1e-6)
	testing.expectf(t, landed.lon < 0.0, "expected westward center shift for +x screen pan, got %v", landed)

	// Starting inside LATITUDE_MAX and panning north across it also clamps at
	// LATITUDE_MAX instead of overshooting past the Mercator tile boundary.
	north := sized(1000, 1000)
	defer transform_destroy(&north)
	testing.expect(t, limit(&north, unbounded) == nil)
	transform_jump_to(&north, &Camera_Options{center = ll(84.5, 0.0), zoom = 4.0})
	start = start_clock(&north)
	northward := panning(sc(0.0, 1000.0), even(1000.0, 1 * time.Second))
	start_momentum(&north, &northward)
	transform_update_transitions(&north, time.tick_add(start, 1 * time.Second))
	landed_north := view_center(&north.state.view, .Unwrapped)
	testkit.expect_abs_diff_eq(t, landed_north.lat, mln_style.LATITUDE_MAX, epsilon = 1e-6)
}

// A resize during an anchored glide moves the picture as a resize at rest
// does, and the glide goes on around its anchor's location at the pixel the
// resize moved it to.
@(test)
camera__transform__tests__momentum__a_resize_during_an_anchored_glide_holds_the_anchor_where_the_resize_moved_it :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(1000, 800)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{center = ll(10.0, 20.0), zoom = 8.0})
	anchor := sc(200.0, 600.0)
	held := location_at(&transform, anchor, .Unwrapped)
	momentum: Momentum_Plan
	momentum.zoom.glide = plain(f64(2.0))
	momentum.zoom.anchor = anchor
	start := start_clock(&transform)
	start_momentum(&transform, &momentum)
	transform_update_transitions(&transform, time.tick_add(start, 50 * time.Millisecond))
	testing.expect(t, transform_in_transition(&transform))

	testing.expect(t, transform_resize(&transform, {600, 500}) == nil)
	moved := transform_lat_lng_to_screen_coordinate(&transform, &held)
	zoom := view_zoom(&transform.state.view)
	transform_update_transitions(&transform, time.tick_add(start, 3 * time.Second))
	testing.expect(t, view_zoom(&transform.state.view) > zoom)
	pixel := transform_lat_lng_to_screen_coordinate(&transform, &held)
	testkit.expect_abs_diff_eq(t, pixel.x, moved.x, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, pixel.y, moved.y, epsilon = 1e-6)
}

@(test)
camera__transform__tests__momentum__resolve_release_applies_min_speed_detent_gain_carry_and_axis_gating :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// A release on every axis.
	resolve :: proc(transform: ^Transform, release: Camera_Release, caught: Camera_Velocity) -> Momentum_Plan {
		release := release
		release.axes = CAMERA_RELEASE_DEFAULT.axes
		return transform_resolve_release(transform, &release, caught)
	}
	// The speed of a part that glides.
	glide_velocity :: proc(t: ^testing.T, glide: Maybe(Momentum_Glide($T)), loc := #caller_location) -> T {
		part, glides := glide.?
		testing.expect(t, glides, "the part doesn't glide", loc = loc)
		return part.velocity
	}

	transform := sized(1000, 1000)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{zoom = 8.0, bearing = 0.0})
	// Mark bearing as driven during an active gesture so snap eligibility is active.
	_, err := transform_apply_camera_delta(&transform, &Camera_Delta{bearing = 1.0, phase = .Begin})
	testing.expect(t, err == .None)

	caught := Camera_Velocity {
		pan     = sc(400.0, 0.0),
		zoom    = 1.0,
		bearing = 80.0,
		pitch   = 10.0,
	}

	// Same-direction pan & bearing carry caught speed; opposite-direction does not.
	same := resolve(&transform, {pan = sc(300.0, 0.0), bearing = 100.0}, caught)
	testing.expect_value(t, glide_velocity(t, same.pan), sc(700.0, 0.0))
	testkit.expect_abs_diff_eq(t, glide_velocity(t, same.bearing.glide), 180.0, epsilon = 1e-9)
	testing.expect_value(t, same.bearing.snap, DETENT_BEARING)

	opposite := resolve(&transform, {pan = sc(-300.0, 0.0), bearing = -100.0}, caught)
	testing.expect_value(t, glide_velocity(t, opposite.pan), sc(-300.0, 0.0))
	testkit.expect_abs_diff_eq(t, glide_velocity(t, opposite.bearing.glide), -100.0, epsilon = 1e-9)

	// Releases below min_speed do not glide or inherit caught velocity.
	slow := resolve(&transform, {pan = sc(100.0, 0.0), bearing = 50.0}, caught)
	testing.expect(t, slow.pan == nil)
	testing.expect(t, slow.bearing.glide == nil)

	// Inferred release scales bearing by the north detent gain (0.5 at ~0°)
	// before checking min_speed (60°/s), so 80°/s drops to ~40°/s and is rejected.
	inferred := resolve(&transform, {inferred = true, bearing = 80.0}, caught)
	testing.expect(t, inferred.bearing.glide == nil)
	// Explicit platform flings (inferred: false) bypass detent gain.
	explicit := resolve(&transform, {inferred = false, bearing = 80.0}, caught)
	testkit.expect_abs_diff_eq(t, glide_velocity(t, explicit.bearing.glide), 160.0, epsilon = 1e-9)

	// Disabling an axis in `release.axes` suppresses both glide and snap.
	gated_release := CAMERA_RELEASE_DEFAULT
	gated_release.axes = {
		pan     = false,
		zoom    = true,
		bearing = false,
		pitch   = true,
	}
	gated_release.pan = sc(500.0, 0.0)
	gated_release.bearing = 100.0
	gated := transform_resolve_release(&transform, &gated_release, caught)
	testing.expect(t, gated.pan == nil)
	testing.expect(t, gated.bearing.glide == nil)
	testing.expect(t, gated.bearing.snap == nil)
}

@(test)
camera__transform__tests__momentum__set_momentum_rejects_invalid_decay_and_preserves_existing :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(1000, 1000)
	defer transform_destroy(&transform)
	decay := MOMENTUM_DECAY_ANDROID_FLING
	decay.max_speed = -1.0
	momentum := CAMERA_MOMENTUM_DEFAULT
	momentum.pan = decay
	testing.expect(t, transform_set_momentum(&transform, &momentum) != nil)
	testing.expect_value(t, transform.momentum, CAMERA_MOMENTUM_DEFAULT)
}
