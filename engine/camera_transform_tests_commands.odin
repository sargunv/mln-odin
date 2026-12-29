#+test
#+private file
package mln_engine

import "core:fmt"
import "core:math"
import "core:slice"
import "core:testing"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// Commands: eases and flights, how they share the camera's properties,
// how they end, the changes they report, and the time they start at.

// `mln_style.unit_bezier_make`'s coefficients for (1/3, 1/3) and (2/3, 2/3),
// precomputed; `port__camera__transform__tests__commands__const_asserts`
// recomputes them.
LINEAR :: mln_style.Unit_Bezier {
	cx = 1.0,
	bx = 0.0,
	ax = 0.0,
	cy = 1.0,
	by = 0.0,
	ay = 0.0,
}

@(test)
port__camera__transform__tests__commands__const_asserts :: proc(t: ^testing.T) {
	testkit.begin(t)
	third, two_thirds := f64(1.0) / f64(3.0), f64(2.0) / f64(3.0)
	testing.expect_value(t, LINEAR, mln_style.unit_bezier_make(third, third, two_thirds, two_thirds))
}

eased_options :: proc(easing: mln_style.Unit_Bezier, duration: time.Duration) -> Animation_Options {
	animation := Animation_Options {
		duration = duration,
	}
	animation.easing = easing
	return animation
}

// An ease and a flight move toward their target at every frame and end on
// it, completed, at rest; a center beside an anchor wins over it.
// An animation's bearing starts within half a turn of where it ends, so
// the camera turns the short way, even for bearings almost exactly half a
// turn apart.
@(test)
camera__transform__tests__commands__an_animated_bearing_turns_the_short_way :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The angle, then the anchor.
	angles := [?][2]f64{{0.0, 0.1}, {3.0, -3.0}, {-3.0, 3.0}, {0.067_782_776_064_696_74, -3.089_962_991_320_071}}
	for pair in angles {
		angle, anchor := pair[0], pair[1]
		normalized := normalize_angle(angle, anchor)
		testing.expectf(t, abs(normalized - anchor) <= math.PI, "%v near %v: %v", angle, anchor, normalized)
		testkit.expect_abs_diff_eq(
			t,
			support.rem_euclid(normalized, 2.0 * math.PI),
			support.rem_euclid(angle, 2.0 * math.PI),
			epsilon = 1e-9,
		)
	}
}

@(test)
camera__transform__tests__commands__eases_and_flights_end_on_their_target :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(1000, 1000)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{center = ll(-45.0, -135.0), zoom = 10.0})
	Case :: struct {
		fly:    bool,
		target: mln_style.Lat_Lng,
		zoom:   f64,
	}
	cases := [?]Case{{false, ll(45.0, 135.0), 20.0}, {true, ll(-45.0, -135.0), 10.0}}
	for c in cases {
		target := c.target
		animation := Animation_Options {
			duration = 1 * time.Second,
		}
		ended := end_log_install(&animation)
		camera := Camera_Options {
			center = target,
			zoom   = c.zoom,
		}
		from := center(&transform).lat
		start := start_clock(&transform)
		if c.fly {
			transform_fly_to(&transform, &camera, &animation, false)
		} else {
			transform_ease_to(&transform, &camera, &animation)
		}
		for quarter in 1 ..= 3 {
			run_to(&transform, start, f64(quarter) / 4.0)
			testing.expect(t, transform_in_transition(&transform))
			latitude := center(&transform).lat
			target_latitude := target.lat
			testing.expectf(
				t,
				latitude >= support.min_num(from, target_latitude) &&
				latitude <= support.max_num(from, target_latitude),
				"%v",
				latitude,
			)
			testing.expect(t, !end_log_take_finish(&ended, &transform))
		}
		run_to(&transform, start, 1.0)
		testing.expect(t, !transform_in_transition(&transform))
		testing.expect(t, end_log_take_finish(&ended, &transform))
		end, has_ended := end_log_get(&ended, &transform)
		testing.expect(t, has_ended)
		testing.expect_value(t, Transition_Outcome.Completed, end.outcome)
		testkit.expect_ulps_eq(t, target.lat, center(&transform).lat)
		testkit.expect_ulps_eq(t, target.lon, center(&transform).lon)
		testkit.expect_abs_diff_eq(t, c.zoom, view_zoom(&transform.state.view), epsilon = 1e-5)
	}

	start := start_clock(&transform)
	second := Animation_Options {
		duration = 1 * time.Second,
	}
	transform_ease_to(&transform, &Camera_Options{center = ll(0.0, 0.0), anchor = sc(0.0, 0.0), zoom = 20.0}, &second)
	run_to(&transform, start, 1.0)
	testkit.expect_ulps_eq(t, 0.0, center(&transform).lat)
	testkit.expect_ulps_eq(t, 0.0, center(&transform).lon)
}

@(test)
camera__transform__tests__commands__commands_on_different_properties_run_independently :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(1000, 1000)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{zoom = 8.0, center_altitude = 120.0})
	zoom := eased_options(LINEAR, 2 * time.Second)
	zoom_finished := end_log_install(&zoom)
	zoom_start := start_clock(&transform)
	transform_ease_to(&transform, &Camera_Options{zoom = 12.0}, &zoom)
	transform_update_transitions(&transform, time.tick_add(zoom_start, 500 * time.Millisecond))
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 9.0, epsilon = 1e-5)

	center_ := eased_options(LINEAR, 8 * time.Second)
	center_finished := end_log_install(&center_)
	center_start := start_clock(&transform)
	transform_ease_to(&transform, &Camera_Options{center = ll(20.0, 30.0)}, &center_)
	testing.expect_value(t, end_log_count(&zoom_finished, &transform), 0)
	transform_update_transitions(&transform, time.tick_add(zoom_start, 2 * time.Second))
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 12.0, epsilon = 1e-5)
	testing.expect(t, view_center(&transform.state.view, .Wrapped).lon > 0.0)
	testing.expect(t, view_center(&transform.state.view, .Wrapped).lon < 30.0)
	testkit.expect_abs_diff_eq(t, view_center_altitude(&transform.state.view), 120.0, epsilon = 1e-5)
	testing.expect_value(t, end_log_count(&zoom_finished, &transform), 1)
	testing.expect_value(t, end_log_count(&center_finished, &transform), 0)
	testing.expect(t, transform_is_panning(&transform))
	testing.expect(t, !transform_is_scaling(&transform))
	testing.expect(t, transform_in_transition(&transform))
	transform_update_transitions(&transform, time.tick_add(center_start, 8 * time.Second))
	testkit.expect_abs_diff_eq(t, view_center(&transform.state.view, .Wrapped).lat, 20.0, epsilon = 1e-5)
	testkit.expect_abs_diff_eq(t, view_center(&transform.state.view, .Wrapped).lon, 30.0, epsilon = 1e-5)
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 12.0, epsilon = 1e-5)
	testing.expect_value(t, end_log_count(&center_finished, &transform), 1)
	testing.expect(t, !transform_in_transition(&transform))
}

@(test)
camera__transform__tests__commands__ease_with_an_easing_follows_it__case_1_linear :: proc(t: ^testing.T) {
	testkit.begin(t)
	ease_with_an_easing_follows_it(t, LINEAR)
}

@(test)
camera__transform__tests__commands__ease_with_an_easing_follows_it__case_2_ease_out :: proc(t: ^testing.T) {
	testkit.begin(t)
	ease_with_an_easing_follows_it(t, mln_style.unit_bezier_make(0.0, 0.0, 0.58, 1.0))
}

// A timed ease with an easing moves the center along the straight line at
// the easing's pace, rather than at the pace of a flight, which is slow,
// then fast, then slow even at a constant zoom.
ease_with_an_easing_follows_it :: proc(t: ^testing.T, easing: mln_style.Unit_Bezier) {
	easing := easing
	transform := sized(1000, 1000)
	defer transform_destroy(&transform)
	from := ll(48.0, 11.0)
	to := ll(48.002, 11.003)
	transform_jump_to(&transform, &Camera_Options{center = from, zoom = 15.5})
	scale := view_scale(&transform.state.view)
	start_point := mln_style.world_mapping_project(&mln_style.mercator, &from, scale)
	end_point := mln_style.world_mapping_project(&mln_style.mercator, &to, scale)
	animation := eased_options(easing, 4 * time.Second)
	start := start_clock(&transform)
	transform_ease_to(&transform, &Camera_Options{center = to}, &animation)
	for quarter in 1 ..< 4 {
		progress := f64(quarter) / 4.0
		transform_update_transitions(
			&transform,
			time.tick_add(start, time.Duration(quarter) * 1000 * time.Millisecond),
		)
		location := view_center(&transform.state.view, .Unwrapped)
		point := mln_style.world_mapping_project(&mln_style.mercator, &location, scale)
		expected := mln_style.unit_bezier_solve(&easing, progress, 0.001)
		testkit.expect_abs_diff_eq(
			t,
			(point.x - start_point.x) / (end_point.x - start_point.x),
			expected,
			epsilon = 1e-5,
		)
		testkit.expect_abs_diff_eq(
			t,
			(point.y - start_point.y) / (end_point.y - start_point.y),
			expected,
			epsilon = 1e-5,
		)
		testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 15.5, epsilon = 1e-9)
	}
	transform_update_transitions(&transform, time.tick_add(start, 4 * time.Second))
	testing.expect(t, !transform_in_transition(&transform))
	landed := view_center(&transform.state.view, .Wrapped)
	testkit.expect_abs_diff_eq(t, landed.lat, to.lat, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, landed.lon, to.lon, epsilon = 1e-9)
}

@(test)
camera__transform__tests__commands__a_command_that_loses_a_property_keeps_the_others_and_their_timing :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(1000, 1000)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{zoom = 8.0})
	animation := eased_options(LINEAR, 4 * time.Second)
	finished := end_log_install(&animation)
	start := start_clock(&transform)
	transform_ease_to(&transform, &Camera_Options{zoom = 12.0, bearing = 80.0}, &animation)
	transform_update_transitions(&transform, time.tick_add(start, 1 * time.Second))
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 9.0, epsilon = 1e-5)
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 20.0, epsilon = 1e-5)
	transform_jump_to(&transform, &Camera_Options{zoom = 10.0})
	testing.expect_value(t, end_log_count(&finished, &transform), 0)
	testing.expect(t, transform_is_rotating(&transform))
	testing.expect(t, !transform_is_scaling(&transform))
	transform_update_transitions(&transform, time.tick_add(start, 2 * time.Second))
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 10.0, epsilon = 1e-5)
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 40.0, epsilon = 1e-5)
	transform_update_transitions(&transform, time.tick_add(start, 4 * time.Second))
	testing.expect_value(t, end_log_count(&finished, &transform), 1)
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 80.0, epsilon = 1e-5)
	transform_cancel_transitions(&transform)
	testing.expect_value(t, end_log_count(&finished, &transform), 1)
}

@(test)
camera__transform__tests__commands__a_flight_and_an_anchor_tie_the_center_to_their_other_properties :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(1000, 1000)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{zoom = 8.0})
	flight := eased_options(LINEAR, 4 * time.Second)
	flight_finished := end_log_install(&flight)
	start := start_clock(&transform)
	transform_fly_to(&transform, &Camera_Options{center = ll(20.0, 30.0), zoom = 12.0, roll = 20.0}, &flight, false)
	transform_update_transitions(&transform, time.tick_add(start, 1 * time.Second))
	testkit.expect_abs_diff_eq(t, mln_style.rad2deg(view_roll(&transform.state.view)), 5.0, epsilon = 1e-5)
	center_ := view_center(&transform.state.view, .Wrapped)
	transform_jump_to(&transform, &Camera_Options{zoom = 10.0})
	testing.expect_value(t, end_log_count(&flight_finished, &transform), 0) // Roll remains after the coupled flight ends.
	transform_update_transitions(&transform, time.tick_add(start, 4 * time.Second))
	testkit.expect_abs_diff_eq(t, view_center(&transform.state.view, .Wrapped).lat, center_.lat, epsilon = 1e-5)
	testkit.expect_abs_diff_eq(t, view_center(&transform.state.view, .Wrapped).lon, center_.lon, epsilon = 1e-5)
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 10.0, epsilon = 1e-5)
	testkit.expect_abs_diff_eq(t, mln_style.rad2deg(view_roll(&transform.state.view)), 20.0, epsilon = 1e-5)
	testing.expect_value(t, end_log_count(&flight_finished, &transform), 1)

	anchor_animation := Animation_Options {
		duration = 4 * time.Second,
	}
	anchor_finished := end_log_install(&anchor_animation)
	anchor := sc(200.0, 300.0)
	fixed, err := transform_screen_coordinate_to_lat_lng(&transform, &anchor, .Wrapped)
	testing.expect(t, err == nil)
	start = start_clock(&transform)
	transform_ease_to(&transform, &Camera_Options{zoom = 12.0, anchor = anchor}, &anchor_animation)
	transform_update_transitions(&transform, time.tick_add(start, 1 * time.Second))
	pixel := transform_lat_lng_to_screen_coordinate(&transform, &fixed)
	testkit.expect_abs_diff_eq(t, pixel.x, anchor.x, epsilon = 1e-5)
	testkit.expect_abs_diff_eq(t, pixel.y, anchor.y, epsilon = 1e-5)
	transform_jump_to(&transform, &Camera_Options{bearing = 70.0})
	rotated_pixel := transform_lat_lng_to_screen_coordinate(&transform, &fixed)
	testkit.expect_abs_diff_eq(t, rotated_pixel.x, anchor.x, epsilon = 1e-5)
	testkit.expect_abs_diff_eq(t, rotated_pixel.y, anchor.y, epsilon = 1e-5)
	testing.expect_value(t, end_log_count(&anchor_finished, &transform), 0)
	transform_jump_to(&transform, &Camera_Options{center = ll(10.0, 15.0)})
	testing.expect_value(t, end_log_count(&anchor_finished, &transform), 1)
	testing.expect(t, !transform_in_transition(&transform))
	testkit.expect_abs_diff_eq(t, view_center(&transform.state.view, .Wrapped).lat, 10.0, epsilon = 1e-5)

	transform_ease_to(&transform, &Camera_Options{center = ll(20.0, 30.0), anchor = anchor}, &anchor_animation)
	two_seconds := Animation_Options {
		duration = 2 * time.Second,
	}
	transform_ease_to(&transform, &Camera_Options{zoom = 14.0}, &two_seconds)
	testing.expect_value(t, end_log_count(&anchor_finished, &transform), 1) // Explicit center ignores the anchor.
	transform_cancel_transitions(&transform)
	testing.expect_value(t, end_log_count(&anchor_finished, &transform), 2)
}

@(test)
camera__transform__tests__commands__commands_on_focus_pitch_and_field_of_view_compose :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := fixed_sized(1000, 1000)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{zoom = 8.0})
	animation := eased_options(LINEAR, 4 * time.Second)
	start := start_clock(&transform)
	transform_ease_to(&transform, &Camera_Options{focus = Focus{0.3, 0.8}}, &animation)
	transform_ease_to(&transform, &Camera_Options{pitch = 60.0, fov = 45.0}, &animation)
	end := time.tick_add(start, 4 * time.Second)
	transform_update_transitions(&transform, end)
	testing.expect_value(t, view_focus(&transform.state.view), Focus{0.3, 0.8})
	testkit.expect_abs_diff_eq(t, mln_style.rad2deg(view_fov(&transform.state.view)), 45.0, epsilon = 1e-5)
	testkit.expect_abs_diff_eq(t, view_pitch(&transform.state.view), mln_style.deg2rad(60.0), epsilon = 1e-5)
	testing.expect(t, !transform_in_transition(&transform))
}

// A command's log and its tag.
Take_Tagged_Tag :: struct {
	log: ^End_Log, // Borrowed: valid until the test ends.
	tag: i32,
}

// Takes what the transform reported: 0 for each did-change, and the tag of
// each command's end that `tags` names by transition id. In temp memory.
take_tagged :: proc(transform: ^Transform, tags: []Take_Tagged_Tag) -> []i32 {
	taken := make([dynamic]i32, context.temp_allocator)
	for event in transform_drain_events(transform) {
		#partial switch end in event {
		case Transform_Event_Camera_Did_Change:
			append(&taken, 0)
		case Command_End:
			for tag in tags {
				if end.transition_id == tag.log.transition_id {
					append(&taken, tag.tag)
					break
				}
			}
		case:
		}
	}
	return taken[:]
}

@(test)
camera__transform__tests__commands__a_still_image_finishes_each_command_before_its_change :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	position := Animation_Options {
		duration = 5 * time.Second,
	}
	position_log := end_log_install(&position)
	bearing := Animation_Options {
		duration = 10 * time.Second,
	}
	bearing_log := end_log_install(&bearing)
	tags := [?]Take_Tagged_Tag{{&position_log, 1}, {&bearing_log, 2}}
	transform_ease_to(&transform, &Camera_Options{center = ll(20.0, 30.0), zoom = 12.0}, &position)
	transform_ease_to(&transform, &Camera_Options{bearing = 60.0}, &bearing)
	_ = transform_drain_events(&transform)
	transform_jump_to(&transform, &Camera_Options{zoom = 10.0})
	after_jump := take_tagged(&transform, tags[:])
	testing.expectf(t, slice.equal(after_jump, []i32{0}), "%v", after_jump)

	// Static maps advance to the maximum time point for a still image. Each
	// command finishes before its own did-change notification, even when
	// another command has replaced one of its properties.
	transform_update_transitions(&transform, nil)
	after_still := take_tagged(&transform, tags[:])
	testing.expectf(t, slice.equal(after_still, []i32{1, 0, 2, 0}), "%v", after_still)
	testkit.expect_abs_diff_eq(t, view_center(&transform.state.view, .Wrapped).lat, 20.0, epsilon = 1e-5)
	testkit.expect_abs_diff_eq(t, view_center(&transform.state.view, .Wrapped).lon, 30.0, epsilon = 1e-5)
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 10.0, epsilon = 1e-5)
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 60.0, epsilon = 1e-5)
	testing.expect(t, !transform_in_transition(&transform))
	transform_cancel_transitions(&transform)
	after_cancel := take_tagged(&transform, tags[:])
	testing.expectf(t, len(after_cancel) == 0, "%v", after_cancel)
}

@(test)
camera__transform__tests__commands__cancel_transitions_by_id_leaves_others_running :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(1000, 1000)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{zoom = 8.0})
	zoom := Animation_Options {
		duration = 4 * time.Second,
	}
	zoom.transition_id = 1
	zoom_finished := end_log_install(&zoom)
	bearing := Animation_Options {
		duration = 4 * time.Second,
	}
	bearing.transition_id = 2
	bearing_finished := end_log_install(&bearing)
	start := start_clock(&transform)
	transform_ease_to(&transform, &Camera_Options{zoom = 12.0}, &zoom)
	transform_ease_to(&transform, &Camera_Options{bearing = 80.0}, &bearing)
	transform_update_transitions(&transform, time.tick_add(start, 1 * time.Second))
	zoom_at_cancel := view_zoom(&transform.state.view)
	did_changes :: proc(transform: ^Transform) -> int {
		count := 0
		for change in take_changes(transform) {
			if change.kind == 'd' {
				count += 1
			}
		}
		return count
	}
	did_changes(&transform)

	// Only the command with the identity finishes, once, cancelled, and the
	// other keeps animating.
	testing.expect(t, transform_cancel_transitions_with_id(&transform, 1))
	testing.expect_value(t, outcome(&transform, &zoom_finished), Maybe(Transition_Outcome)(.Cancelled))
	testing.expect_value(t, end_log_count(&bearing_finished, &transform), 0)
	testing.expect_value(t, did_changes(&transform), 1)
	testing.expect(t, transform_in_transition(&transform))
	testing.expect(t, !transform_is_scaling(&transform))
	testing.expect(t, transform_is_rotating(&transform))

	// An identity that no running command carries finishes nothing and
	// reports no change.
	testing.expect(t, !transform_cancel_transitions_with_id(&transform, 1))
	testing.expect(t, !transform_cancel_transitions_with_id(&transform, 3))
	testing.expect_value(t, end_log_count(&zoom_finished, &transform), 1)
	testing.expect_value(t, did_changes(&transform), 0)
	testing.expect(t, transform_in_transition(&transform))

	transform_update_transitions(&transform, time.tick_add(start, 4 * time.Second))
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), zoom_at_cancel, epsilon = 1e-5)
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 80.0, epsilon = 1e-5)
	testing.expect_value(t, end_log_count(&zoom_finished, &transform), 1)
	testing.expect_value(t, end_log_count(&bearing_finished, &transform), 1)
	testing.expect(t, !transform_in_transition(&transform))
}

LEAST_POSITIVE :: f64(0h0000_0000_0000_0001)

// A flight whose derived duration is too long for a `time.Duration` jumps, as a
// flight past `max_duration` does; one merely long flies.
@(test)
camera__transform__tests__commands__a_flight_too_long_to_time_jumps :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	camera := Camera_Options {
		zoom = 1.0,
	}
	for velocity in ([?]f64{LEAST_POSITIVE, 1e-12}) {
		transform_jump_to(&transform, &Camera_Options{zoom = 0.0})
		animation, ended := record_end()
		animation.velocity = velocity
		transform_fly_to(&transform, &camera, &animation, false)
		testing.expect_value(t, outcome(&transform, &ended), Maybe(Transition_Outcome)(.Completed))
		testkit.expect_ulps_eq(t, view_zoom(&transform.state.view), 1.0)
		testing.expect(t, !transform_in_transition(&transform))
	}

	transform_jump_to(&transform, &Camera_Options{zoom = 0.0})
	transform_fly_to(&transform, &camera, &Animation_Options{velocity = 1e-9}, false)
	testing.expect(t, transform_in_transition(&transform))
	transform_cancel_transitions(&transform)

	transform_jump_to(&transform, &Camera_Options{zoom = 0.0})
	transform_fly_to(
		&transform,
		&camera,
		&Animation_Options{velocity = LEAST_POSITIVE, duration = time.Duration(0)},
		false,
	)
	testkit.expect_ulps_eq(t, view_zoom(&transform.state.view), 1.0)
	testing.expect(t, !transform_in_transition(&transform))
}

// A flight longer than `max_duration`, by a set or a derived duration,
// jumps; a shorter one flies as without it; an ease ignores it.
@(test)
camera__transform__tests__commands__fly_past_max_duration_jumps :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	target := Camera_Options {
		center = ll(40.0, -74.0),
		zoom   = 10.0,
	}
	flight :: proc(target: ^Camera_Options, animation: Animation_Options) -> time.Duration {
		Captures :: struct {
			target:    ^Camera_Options, // Borrowed: valid until `duration_of` returns.
			animation: Animation_Options,
		}
		captures := Captures{target, animation}
		return duration_of(proc(transform: ^Transform, env: ^Captures) {
				err := transform_resize(transform, {512, 512})
				fmt.assertf(err == nil, "512 by 512 is no size")
				transform_fly_to(transform, env.target, &env.animation, false)
			}, &captures)
	}
	natural := flight(&target, Animation_Options{})
	testing.expect(t, natural > 1 * time.Second)

	// Under the cap: the same flight.
	capped := Animation_Options {
		max_duration = natural + 1 * time.Millisecond,
	}
	testing.expect_value(t, flight(&target, capped), natural)
	animation, ended := record_end()
	capped_with_id := capped
	capped_with_id.transition_id = animation.transition_id
	transform_fly_to(&transform, &target, &capped_with_id, false)
	testing.expect(t, transform_in_transition(&transform))
	transform_cancel_transitions(&transform)
	testing.expect_value(t, outcome(&transform, &ended), Maybe(Transition_Outcome)(.Cancelled))

	// Over it, derived or set: a jump.
	set := Animation_Options {
		duration = 2 * time.Second,
	}
	set.max_duration = 1 * time.Second
	// A flight under a millisecond has no such limit.
	derived := Animation_Options {
		max_duration = natural - 1 * time.Millisecond if natural >= 1 * time.Millisecond else nil,
	}
	for over in ([?]Animation_Options{derived, set}) {
		transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 0.0), zoom = 0.0})
		end, over_ended := record_end()
		over_with_id := over
		over_with_id.transition_id = end.transition_id
		transform_fly_to(&transform, &target, &over_with_id, false)
		testing.expect(t, !transform_in_transition(&transform))
		testing.expect_value(t, outcome(&transform, &over_ended), Maybe(Transition_Outcome)(.Completed))
		testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 10.0, epsilon = 1e-9)
		testkit.expect_abs_diff_eq(t, view_center(&transform.state.view, .Wrapped).lat, 40.0, epsilon = 1e-9)
		testkit.expect_abs_diff_eq(t, view_center(&transform.state.view, .Wrapped).lon, -74.0, epsilon = 1e-9)
	}

	// An ease that reuses the flight keeps its duration.
	ease := duration_of(proc(transform: ^Transform, target: ^Camera_Options) {
			err := transform_resize(transform, {512, 512})
			fmt.assertf(err == nil, "512 by 512 is no size")
			transform_jump_to(transform, &Camera_Options{center = ll(0.0, 0.0), zoom = 0.0})
			reused := Animation_Options {
				duration = 2 * time.Second,
			}
			reused.max_duration = 1 * time.Millisecond
			transform_ease_to(transform, target, &reused)
		}, &target)
	testing.expect_value(t, ease, 2 * time.Second)
}

// How long the command that `command` starts on a new transform runs: the
// least time after its start at which it has ended. Calls `command` many times.
duration_of :: proc(command: proc(transform: ^Transform, data: $D), data: D) -> time.Duration {
	runs_at :: proc(command: proc(transform: ^Transform, data: $D), data: D, elapsed: time.Duration) -> bool {
		transform := new_transform()
		defer transform_destroy(&transform)
		start := start_clock(&transform)
		command(&transform, data)
		transform_update_transitions(&transform, time.tick_add(start, elapsed))
		return transform_in_transition(&transform)
	}
	low, high := time.Duration(0), 1 * time.Second
	if !runs_at(command, data, low) {
		return low
	}
	for runs_at(command, data, high) {
		low = high
		fmt.assertf(high <= max(time.Duration) / 2, "overflow when adding durations")
		high = high + high
	}
	for high - low > 1 {
		middle := low + (high - low) / 2
		if runs_at(command, data, middle) {
			low = middle
		} else {
			high = middle
		}
	}
	return high
}

@(test)
camera__transform__tests__commands__a_command_whose_fields_a_later_one_takes_is_replaced :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := zoom_8()
	defer transform_destroy(&transform)
	first, first_ended := record_end()
	first.duration = 1 * time.Second
	transform_ease_to(&transform, &Camera_Options{zoom = 10.0}, &first)
	second := Animation_Options {
		duration = 1 * time.Second,
	}
	transform_ease_to(&transform, &Camera_Options{zoom = 6.0}, &second)
	testing.expect_value(t, outcome(&transform, &first_ended), Maybe(Transition_Outcome)(.Replaced))
}

@(test)
camera__transform__tests__commands__a_command_that_keeps_some_fields_completes_or_is_cancelled :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Losing the zoom leaves the bearing animating to its end: completed.
	{
		transform := zoom_8()
		defer transform_destroy(&transform)
		both, ended := record_end()
		both.duration = 1 * time.Second
		start := start_clock(&transform)
		transform_ease_to(&transform, &Camera_Options{zoom = 10.0, bearing = 90.0}, &both)
		transform_jump_to(&transform, &Camera_Options{zoom = 6.0})
		testing.expect_value(t, outcome(&transform, &ended), nil)
		transform_update_transitions(&transform, time.tick_add(start, 1 * time.Second))
		testing.expect_value(t, outcome(&transform, &ended), Maybe(Transition_Outcome)(.Completed))
	}

	// Losing the zoom, then a cancellation of the bearing: cancelled.
	{
		transform := zoom_8()
		defer transform_destroy(&transform)
		both, ended := record_end()
		both.duration = 1 * time.Second
		transform_ease_to(&transform, &Camera_Options{zoom = 10.0, bearing = 90.0}, &both)
		transform_jump_to(&transform, &Camera_Options{zoom = 6.0})
		transform_cancel_transitions(&transform)
		testing.expect_value(t, outcome(&transform, &ended), Maybe(Transition_Outcome)(.Cancelled))
	}
}

@(test)
camera__transform__tests__commands__a_command_that_fails_before_it_moves_is_cancelled__case_1_nan_zoom :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_command_that_fails_before_it_moves_is_cancelled(t, &Camera_Options{zoom = math.nan_f64()})
}

@(test)
camera__transform__tests__commands__a_command_that_fails_before_it_moves_is_cancelled__case_2_focus_past_the_visible_area :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_command_that_fails_before_it_moves_is_cancelled(t, &Camera_Options{zoom = 9.0, focus = Focus{0.5, 1.5}})
}

@(test)
camera__transform__tests__commands__a_command_that_fails_before_it_moves_is_cancelled__case_3_nan_focus :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_command_that_fails_before_it_moves_is_cancelled(
		t,
		&Camera_Options{zoom = 9.0, focus = Focus{math.nan_f64(), 0.5}},
	)
}

// A command with a NaN zoom, or a focus that isn't valid, fails before it
// moves anything.
a_command_that_fails_before_it_moves_is_cancelled :: proc(t: ^testing.T, camera: ^Camera_Options) {
	transform := zoom_8()
	defer transform_destroy(&transform)
	animation, ended := record_end()
	transform_ease_to(&transform, camera, &animation)
	testing.expect_value(t, outcome(&transform, &ended), Maybe(Transition_Outcome)(.Cancelled))
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 8.0, epsilon = 1e-9)
	testing.expect_value(t, view_focus(&transform.state.view), FOCUS_DEFAULT)
}

@(test)
camera__transform__tests__commands__closing_the_transform_closes_its_commands :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := zoom_8()
	defer transform_destroy(&transform)
	animation, ended := record_end()
	animation.duration = 1 * time.Second
	transform_ease_to(&transform, &Camera_Options{zoom = 10.0}, &animation)
	transform_close(&transform)
	testing.expect_value(t, outcome(&transform, &ended), Maybe(Transition_Outcome)(.Closed))
	testing.expect(t, !transform_in_transition(&transform))
}

// Compares field by field, as `==` compares the padding of a
// `Take_Changes_Result` too.
expect_changes :: proc(
	t: ^testing.T,
	transform: ^Transform,
	expected: []Take_Changes_Result,
	loc := #caller_location,
) {
	changes := take_changes(transform)
	equal := len(changes) == len(expected)
	if equal {
		for change, i in changes {
			a, b := change.change, expected[i].change
			equal &&=
				change.kind == expected[i].kind &&
				a.mode == b.mode &&
				a.source == b.source &&
				a.parts == b.parts &&
				a.gesture_in_progress == b.gesture_in_progress &&
				a.transition_in_progress == b.transition_in_progress
		}
	}
	testing.expectf(t, equal, "expected %v, got %v", expected, changes, loc = loc)
}

@(test)
camera__transform__tests__commands__camera_changes_report_whether_a_command_or_a_momentum_made_them :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(1000, 1000)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 0.0), zoom = 8.0})
	take_changes(&transform)

	// A jump starts and ends at once.
	transform_jump_to(&transform, &Camera_Options{zoom = 9.0})
	expect_changes(t, &transform, {{'w', change(.Immediate, .Command)}, {'d', change(.Immediate, .Command)}})

	// An ease and a momentum run together; each change that ends one
	// reports that one's source.
	ease_start := start_clock(&transform)
	second := Animation_Options {
		duration = 1 * time.Second,
	}
	transform_ease_to(&transform, &Camera_Options{zoom = 10.0}, &second)
	// A 1.4 s glide, which outlasts the ease.
	glide := panning(sc(10_000.0, 0.0), MOMENTUM_DECAY_PAN)
	transform_start_momentum(&transform, &glide, &Animation_Options{})
	expect_changes(
		t,
		&transform,
		{
			{'w', with_motion(change(.Animated, .Command), false, true)},
			{'w', with_motion(moving(.Animated, .Momentum, PAN), false, true)},
		},
	)
	transform_update_transitions(&transform, time.tick_add(ease_start, 1 * time.Second))
	expect_changes(t, &transform, {{'d', with_motion(change(.Animated, .Command), false, true)}})
	transform_update_transitions(&transform, nil)
	expect_changes(t, &transform, {{'d', moving(.Animated, .Momentum, PAN)}})
}

@(test)
camera__transform__tests__commands__an_update_with_a_phase_reports_a_gesture_and_begin_cancels_animations :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := fixed_sized(1000, 1000)
	defer transform_destroy(&transform)
	animation, ended := record_end()
	animation.duration = 1 * time.Second
	transform_ease_to(&transform, &Camera_Options{zoom = 6.0}, &animation)

	// Update keeps the running animation.
	transform_update_camera(
		&transform,
		&Camera_Update {
			mode = .Ease,
			camera = {bearing = 30.0},
			animation = Animation_Options{duration = 300 * time.Millisecond},
			phase = .End,
		},
	)
	testing.expect_value(t, outcome(&transform, &ended), nil)
	testing.expect(t, !transform_is_gesture_in_progress(&transform))
	bearing := Camera_Parts {
		bearing = true,
	}
	changes := take_changes(&transform)
	if testing.expect(t, len(changes) != 0) {
		last := changes[len(changes) - 1].change
		testing.expect_value(t, last.source, Camera_Change_Source.Gesture)
		testing.expect_value(t, last.parts, bearing)
	}

	// Begin cancels it.
	transform_update_camera(&transform, &Camera_Update{camera = {pitch = 10.0}, phase = .Begin})
	testing.expect_value(t, outcome(&transform, &ended), Maybe(Transition_Outcome)(.Cancelled))
	testing.expect(t, transform_is_gesture_in_progress(&transform))
	testkit.expect_abs_diff_eq(t, pitch_degrees(&transform), 10.0, epsilon = 1e-9)
}

// The tests of the host's frame times compare them with the system's clock,
// which the transform reads while its clock isn't held. Their frame times
// lie ahead of it or well behind, so that how long the test takes can't
// make one fresh or stale.

@(test)
camera__transform__tests__commands__with_a_frame_time_commands_start_at_the_latest_frame :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := zoom_8()
	defer transform_destroy(&transform)
	frame := time.tick_add(mln_style.clock_now(nil), 3600 * time.Second)
	transform_set_frame_time(&transform, frame)
	// Made between frames, the ease starts at the latest frame's time, so
	// the next frame shows it one frame in.
	linear := mln_style.unit_bezier_make(0.0, 0.0, 1.0, 1.0)
	transform_ease_to(
		&transform,
		&Camera_Options{zoom = 9.0},
		&Animation_Options{duration = 160 * time.Millisecond, easing = linear},
	)
	transform_update_transitions(&transform, time.tick_add(frame, 16 * time.Millisecond))
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 8.1, epsilon = 1e-4)

	// A momentum starts there too: it still glides one frame after the
	// latest frame.
	frame = time.tick_add(frame, 1 * time.Second)
	transform_set_frame_time(&transform, frame)
	glide := panning(sc(1000.0, 0.0), MOMENTUM_DECAY_PAN)
	transform_start_momentum(&transform, &glide, &Animation_Options{})
	transform_update_transitions(&transform, time.tick_add(frame, 16 * time.Millisecond))
	testing.expect(t, transform_in_transition(&transform))
	transform_cancel_transitions(&transform)

	// Without one, commands start at `mln_style.clock_now(nil)`: neither
	// earlier nor at the last frame's time, an hour ahead.
	transform_set_frame_time(&transform, nil)
	before := mln_style.clock_now(nil)
	second := Animation_Options {
		duration = 1 * time.Second,
	}
	transform_ease_to(&transform, &Camera_Options{bearing = 10.0}, &second)
	transform_update_transitions(&transform, before)
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 0.0, epsilon = 1e-12)
	transform_update_transitions(&transform, time.tick_add(mln_style.clock_now(nil), 1 * time.Second))
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 10.0, epsilon = 1e-9)
}

// A held clock is the transform's time however far behind the system's
// clock it is, and frame times leave it as it is.
@(test)
camera__transform__tests__commands__a_held_clock_never_goes_stale :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := zoom_8()
	defer transform_destroy(&transform)
	clock := transform_frame_clock(&transform)
	defer transform_frame_clock_destroy(&clock)
	held := time.tick_add(mln_style.clock_now(nil), -3600 * time.Second)
	transform_frame_clock_hold(&clock, held)
	transform_set_frame_time(&transform, time.tick_add(held, 3600 * time.Second))
	expect_present(t, transform_frame_time(&transform), held)
	testing.expect_value(t, transform_clock_now(&transform), held)
	animation := Animation_Options {
		duration = 300 * time.Millisecond,
	}
	transform_ease_to(&transform, &Camera_Options{zoom = 9.0}, &animation)
	transform_update_transitions(&transform, time.tick_add(held, 300 * time.Millisecond))
	testing.expect(t, !transform_in_transition(&transform), "the ease started at the held time")
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 9.0, epsilon = 1e-9)

	transform_frame_clock_hold(&clock, nil)
	expect_absent(t, transform_frame_time(&transform))
	testing.expect(t, time.tick_diff(held, transform_clock_now(&transform)) > 0)
}

@(test)
camera__transform__tests__commands__a_stale_frame_time_doesnt_start_commands_in_the_past :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := zoom_8()
	defer transform_destroy(&transform)
	// The host set a frame time a second ago and has drawn no frame since.
	transform_set_frame_time(&transform, time.tick_add(mln_style.clock_now(nil), -1 * time.Second))
	expect_absent(t, transform_frame_time(&transform))
	before := mln_style.clock_now(nil)
	animation := Animation_Options {
		duration = 300 * time.Millisecond,
	}
	transform_ease_to(&transform, &Camera_Options{zoom = 9.0}, &animation)
	// It starts no earlier than now, so it hasn't run its course by the next
	// frame.
	transform_update_transitions(&transform, time.tick_add(before, 16 * time.Millisecond))
	testing.expect(t, transform_in_transition(&transform))
	testing.expect(t, view_zoom(&transform.state.view) < 9.0)

	// A fresh one is used, from a future frame too.
	fresh := time.tick_add(mln_style.clock_now(nil), 3600 * time.Second)
	transform_set_frame_time(&transform, fresh)
	expect_present(t, transform_frame_time(&transform), fresh)
}

// An easing that overshoots.
overshooting :: proc() -> mln_style.Unit_Bezier {
	return mln_style.unit_bezier_make(f64(1.0) / f64(3.0), 0.0, f64(2.0) / f64(3.0), 2.0)
}

@(test)
camera__transform__tests__commands__overshooting_mercator_ease_interpolates_center_and_zoom_past_target :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(1000, 1000)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 0.0), zoom = 4.0})

	start := start_clock(&transform)
	destination := ll(0.0, 10.0)
	target_zoom := 6.0
	duration := 1 * time.Second
	transform_ease_to(
		&transform,
		&Camera_Options{center = destination, zoom = target_zoom},
		&Animation_Options{duration = duration, easing = overshooting()},
	)

	// At 75% elapsed time this curve evaluates above 1.0 (~1.266), so both
	// center and zoom must overshoot past their destinations.
	transform_update_transitions(&transform, time.tick_add(start, 750 * time.Millisecond))
	testing.expect(t, transform_in_transition(&transform))
	testing.expect(t, view_center(&transform.state.view, .Unwrapped).lon > destination.lon + 1.0)
	testing.expect(t, view_zoom(&transform.state.view) > target_zoom + 0.2)

	// At completion (t == 1.0) the animation lands on the exact destination.
	transform_update_transitions(&transform, time.tick_add(start, duration))
	testing.expect(t, !transform_in_transition(&transform))
	testkit.expect_ulps_eq(t, destination.lat, view_center(&transform.state.view, .Wrapped).lat)
	testkit.expect_ulps_eq(t, destination.lon, view_center(&transform.state.view, .Wrapped).lon)
	testkit.expect_ulps_eq(t, target_zoom, view_zoom(&transform.state.view))
}

@(test)
camera__transform__tests__commands__immediate_jumps_match_timed_ease_endpoints__case_1_mercator_all_fields :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	immediate_jumps_match_timed_ease_endpoints(
		t,
		false,
		&Camera_Options {
			center = ll(37.7749, -122.4194),
			zoom = 12.5,
			bearing = 215.0,
			pitch = 45.0,
			roll = 12.0,
			fov = 42.0,
			center_altitude = 300.0,
			focus = Focus{0.3, 0.6},
			anchor = nil,
		},
	)
}

@(test)
camera__transform__tests__commands__immediate_jumps_match_timed_ease_endpoints__case_2_mercator_anchored_zoom_and_bearing :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	immediate_jumps_match_timed_ease_endpoints(
		t,
		false,
		&Camera_Options{zoom = 11.0, bearing = -35.0, anchor = sc(250.0, 320.0)},
	)
}

@(test)
camera__transform__tests__commands__immediate_jumps_match_timed_ease_endpoints__case_3_globe_center_and_zoom :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	immediate_jumps_match_timed_ease_endpoints(
		t,
		true,
		&Camera_Options{center = ll(52.52, 13.405), zoom = 4.5, bearing = 30.0, pitch = 25.0},
	)
}

immediate_jumps_match_timed_ease_endpoints :: proc(t: ^testing.T, globe: bool, target: ^Camera_Options) {
	setup :: proc(globe: bool) -> Transform {
		transform := sized(1000, 1000)
		if globe {
			transform_set_projection(&transform, view_projection_vertical_perspective())
		}
		transform_jump_to(
			&transform,
			&Camera_Options {
				center = ll(10.0, 20.0),
				zoom = f64(3.0) if globe else f64(8.0),
				bearing = 15.0,
				pitch = 10.0,
			},
		)
		return transform
	}

	jumped := setup(globe)
	defer transform_destroy(&jumped)
	transform_jump_to(&jumped, target)
	testing.expect(t, !transform_in_transition(&jumped))

	eased := setup(globe)
	defer transform_destroy(&eased)
	start := start_clock(&eased)
	animation := eased_options(LINEAR, 1 * time.Second)
	transform_ease_to(&eased, target, &animation)
	run_to(&eased, start, 1.0)
	testing.expect(t, !transform_in_transition(&eased))

	jv, ev := &jumped.state.view, &eased.state.view
	testkit.expect_abs_diff_eq(t, view_center(jv, .Wrapped).lat, view_center(ev, .Wrapped).lat, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, view_center(jv, .Wrapped).lon, view_center(ev, .Wrapped).lon, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, view_zoom(jv), view_zoom(ev), epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, view_bearing_rad(jv), view_bearing_rad(ev), epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, view_pitch(jv), view_pitch(ev), epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, view_roll(jv), view_roll(ev), epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, view_fov(jv), view_fov(ev), epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, view_center_altitude(jv), view_center_altitude(ev), epsilon = 1e-6)
	testing.expect_value(t, view_focus(jv), view_focus(ev))
}

shrink_ :: proc(transform: ^Transform) {
	err := transform_resize(transform, {600, 500})
	fmt.assertf(err == nil, "600 by 500 is no size")
}

pad :: proc(transform: ^Transform) {
	padding := insets(120.0, 0.0, 200.0, 300.0)
	transform_set_padding(transform, &padding, .Center)
}

@(test)
camera__transform__tests__commands__a_reframe_during_an_anchored_animation_holds_the_anchor_where_the_focal_point_moved_it__case_1_flat_resize :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_reframe_during_an_anchored_animation_holds_the_anchor_where_the_focal_point_moved_it(t, 0.0, shrink_)
}

@(test)
camera__transform__tests__commands__a_reframe_during_an_anchored_animation_holds_the_anchor_where_the_focal_point_moved_it__case_2_pitched_resize :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_reframe_during_an_anchored_animation_holds_the_anchor_where_the_focal_point_moved_it(t, 50.0, shrink_)
}

@(test)
camera__transform__tests__commands__a_reframe_during_an_anchored_animation_holds_the_anchor_where_the_focal_point_moved_it__case_3_flat_padding_change :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_reframe_during_an_anchored_animation_holds_the_anchor_where_the_focal_point_moved_it(t, 0.0, pad)
}

@(test)
camera__transform__tests__commands__a_reframe_during_an_anchored_animation_holds_the_anchor_where_the_focal_point_moved_it__case_4_pitched_padding_change :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_reframe_during_an_anchored_animation_holds_the_anchor_where_the_focal_point_moved_it(t, 50.0, pad)
}

// A resize or a change of the viewport's padding during an anchored
// animation moves the picture as at rest, keeping the center, and the
// animation goes on holding its anchor's location at the pixel that the
// move of the focal point took it to.
a_reframe_during_an_anchored_animation_holds_the_anchor_where_the_focal_point_moved_it :: proc(
	t: ^testing.T,
	pitch: f64,
	reframe: proc(transform: ^Transform),
) {
	transform := sized(1000, 800)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{center = ll(10.0, 20.0), zoom = 12.0, pitch = pitch})
	anchor := sc(200.0, 600.0)
	held, err := transform_screen_coordinate_to_lat_lng(&transform, &anchor, .Unwrapped)
	testing.expect(t, err == nil)
	start := start_clock(&transform)
	animation := linear_second()
	transform_ease_to(&transform, &Camera_Options{zoom = 14.0, anchor = anchor}, &animation)
	run_to(&transform, start, 0.5)

	center_before := unwrapped_center(&transform)
	reframe(&transform)
	testkit.expect_abs_diff_eq(t, unwrapped_center(&transform).lat, center_before.lat, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, unwrapped_center(&transform).lon, center_before.lon, epsilon = 1e-9)
	moved := transform_lat_lng_to_screen_coordinate(&transform, &held)

	for k in ([?]f64{0.75, 2.0}) {
		run_to(&transform, start, k)
		pixel := transform_lat_lng_to_screen_coordinate(&transform, &held)
		testkit.expect_abs_diff_eq(t, pixel.x, moved.x, epsilon = 1e-6)
		testkit.expect_abs_diff_eq(t, pixel.y, moved.y, epsilon = 1e-6)
	}
	testing.expect(t, !transform_in_transition(&transform))
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 14.0, epsilon = 1e-9)
}

@(test)
camera__transform__tests__commands__a_jump_to_the_reported_camera_changes_nothing__on_globe_1_false__padding_1_EdgeInsets__default__ :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_jump_to_the_reported_camera_changes_nothing(t, false, Edge_Insets{})
}

@(test)
camera__transform__tests__commands__a_jump_to_the_reported_camera_changes_nothing__on_globe_1_false__padding_2_insets_40_0_10_0_200_0_30_0_ :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_jump_to_the_reported_camera_changes_nothing(t, false, insets(40.0, 10.0, 200.0, 30.0))
}

@(test)
camera__transform__tests__commands__a_jump_to_the_reported_camera_changes_nothing__on_globe_2_true__padding_1_EdgeInsets__default__ :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_jump_to_the_reported_camera_changes_nothing(t, true, Edge_Insets{})
}

@(test)
camera__transform__tests__commands__a_jump_to_the_reported_camera_changes_nothing__on_globe_2_true__padding_2_insets_40_0_10_0_200_0_30_0_ :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_jump_to_the_reported_camera_changes_nothing(t, true, insets(40.0, 10.0, 200.0, 30.0))
}

// Jumping to the camera the transform reports changes nothing, whichever
// copy of the world the center is in, on Mercator and on a globe, with any
// viewport padding.
a_jump_to_the_reported_camera_changes_nothing :: proc(t: ^testing.T, on_globe: bool, padding: Edge_Insets) {
	padding := padding
	transform := globe(ll(0.0, 0.0), 2.0, 0.0, 0.0) if on_globe else sized(512, 512)
	defer transform_destroy(&transform)
	transform_set_padding(&transform, &padding, .Center)
	for longitude in ([?]f64{-190.0, 10.0, 370.0}) {
		transform_jump_to(
			&transform,
			&Camera_Options {
				center = ll(20.0, longitude),
				zoom = 3.0,
				bearing = 30.0,
				pitch = 20.0,
				focus = Focus{0.5, 0.75},
			},
		)
		camera := transform_camera_options(&transform)
		center_, has_center := camera.center.?
		testing.expect(t, has_center)
		testkit.expect_abs_diff_eq(t, longitude, center_.lon, epsilon = 1e-9)
		transform_jump_to(&transform, &camera)
		testing.expect_value(t, camera, transform_camera_options(&transform))
	}
}

@(test)
camera__transform__tests__commands__an_animation_across_the_antimeridian_lands_on_its_center__case_1_ease :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	an_animation_across_the_antimeridian_lands_on_its_center(t, false)
}

@(test)
camera__transform__tests__commands__an_animation_across_the_antimeridian_lands_on_its_center__case_2_flight :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	an_animation_across_the_antimeridian_lands_on_its_center(t, true)
}

// An animation takes the short way, here across the antimeridian, and lands
// on exactly the center it was given, in the copy of the world it was given
// in.
an_animation_across_the_antimeridian_lands_on_its_center :: proc(t: ^testing.T, flies: bool) {
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 170.0), zoom = 3.0})
	// The target, and the longitudes that the way there lies between.
	for way in ([?][3]f64{{190.0, 170.0, 190.0}, {-150.0, -170.0, -150.0}}) {
		target, from, to := way[0], way[1], way[2]
		start := start_clock(&transform)
		camera := Camera_Options {
			center = ll(0.0, target),
		}
		animation := linear_second()
		if flies {
			transform_fly_to(&transform, &camera, &animation, false)
		} else {
			transform_ease_to(&transform, &camera, &animation)
		}
		run_to(&transform, start, 0.5)
		halfway := unwrapped_center(&transform).lon
		testing.expectf(t, from < halfway && halfway < to, "%v: %v", target, halfway)
		run_to_end(&transform, start)
		testkit.expect_abs_diff_eq(t, target, unwrapped_center(&transform).lon, epsilon = 1e-9)
	}
}

@(test)
camera__transform__tests__commands__a_zoom_and_pivot_near_the_horizon_turn_about_the_post_zoom_location :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	setup :: proc() -> Transform {
		transform := fixed_sized(1000, 1000)
		transform_jump_to(&transform, &Camera_Options{zoom = 8.0, pitch = 60.0})
		return transform
	}
	anchor := sc(750.0, 20.0)
	pivot := Camera_Options {
		anchor  = anchor,
		bearing = 25.0,
		pitch   = 45.0,
	}
	sequential := setup()
	defer transform_destroy(&sequential)
	transform_jump_to(&sequential, &Camera_Options{anchor = anchor, zoom = 9.0})
	zoomed := center(&sequential)
	transform_jump_to(&sequential, &pivot)
	testing.expect(t, zoomed != center(&sequential))

	combined := setup()
	defer transform_destroy(&combined)
	zoom_and_pivot := pivot
	zoom_and_pivot.zoom = 9.0
	transform_jump_to(&combined, &zoom_and_pivot)
	testkit.expect_abs_diff_eq(t, center(&combined).lon, center(&sequential).lon, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, center(&combined).lat, center(&sequential).lat, epsilon = 1e-9)
	testing.expect_value(t, view_zoom(&combined.state.view), view_zoom(&sequential.state.view))
	testing.expect_value(t, view_pitch(&combined.state.view), view_pitch(&sequential.state.view))
	testing.expect_value(t, view_bearing_rad(&combined.state.view), view_bearing_rad(&sequential.state.view))
}

@(test)
camera__transform__tests__commands__a_rejected_pivot_does_not_borrow_a_running_zooms_anchor :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := fixed_sized(1000, 1000)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{zoom = 8.0, pitch = 60.0})
	start := start_clock(&transform)
	animation := linear_second()
	transform_ease_to(&transform, &Camera_Options{zoom = 10.0, anchor = sc(700.0, 550.0)}, &animation)
	run_to(&transform, start, 0.5)
	before := center(&transform)
	testing.expect(t, before != ll(0.0, 0.0))
	transform_jump_to(&transform, &Camera_Options{bearing = 30.0, anchor = sc(600.0, -1000.0)})
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 30.0, epsilon = 1e-9)
	testing.expect_value(t, before, center(&transform))
	run_to(&transform, start, 1.0)
	testing.expect_value(t, 10.0, view_zoom(&transform.state.view))
}

@(test)
camera__transform__tests__commands__a_focus_animates_with_a_command_and_lands_where_it_was_given__case_1_ease :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_focus_animates_with_a_command_and_lands_where_it_was_given(t, false)
}

@(test)
camera__transform__tests__commands__a_focus_animates_with_a_command_and_lands_where_it_was_given__case_2_flight :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_focus_animates_with_a_command_and_lands_where_it_was_given(t, true)
}

// A command animates the focus, sliding the center to the new focal point,
// and lands it exactly where it was given.
a_focus_animates_with_a_command_and_lands_where_it_was_given :: proc(t: ^testing.T, flies: bool) {
	transform := sized(800, 600)
	defer transform_destroy(&transform)
	padding := insets(0.0, 0.0, 200.0, 0.0)
	transform_set_padding(&transform, &padding, .Center)
	transform_jump_to(&transform, &Camera_Options{center = ll(10.0, 20.0), zoom = 10.0})
	target := ll(10.1, 20.1)
	camera := Camera_Options {
		center = target,
		zoom   = 12.0,
		pitch  = 50.0,
		focus  = Focus{0.5, 0.75},
	}
	start := start_clock(&transform)
	animation := linear_second()
	if flies {
		transform_fly_to(&transform, &camera, &animation, false)
	} else {
		transform_ease_to(&transform, &camera, &animation)
	}

	run_to(&transform, start, 0.5)
	testkit.expect_abs_diff_eq(t, view_focus(&transform.state.view).x, 0.5, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, view_focus(&transform.state.view).y, 0.625, epsilon = 1e-9)
	run_to(&transform, start, 1.0)
	testing.expect(t, !transform_in_transition(&transform))
	testing.expect_value(t, view_focus(&transform.state.view), Focus{0.5, 0.75})
	// Three quarters of the way down the 400 pixels the padding leaves.
	drawn := transform_lat_lng_to_screen_coordinate(&transform, &target)
	testkit.expect_abs_diff_eq(t, drawn.x, 400.0, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, drawn.y, 300.0, epsilon = 1e-6)
}

// An easing that overshoots carries the focus to the edge of the visible
// area and no farther, and the focus lands where it was given.
@(test)
camera__transform__tests__commands__an_overshooting_ease_holds_the_focus_within_the_visible_area :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(800, 600)
	defer transform_destroy(&transform)
	start := start_clock(&transform)
	transform_ease_to(
		&transform,
		&Camera_Options{focus = Focus{0.5, 1.0}},
		&Animation_Options{duration = 1 * time.Second, easing = overshooting()},
	)

	// At 75% elapsed time this curve evaluates to about 1.27.
	run_to(&transform, start, 0.75)
	testing.expect(t, transform_in_transition(&transform))
	testing.expect_value(t, Focus{0.5, 1.0}, view_focus(&transform.state.view))
	run_to(&transform, start, 1.0)
	testing.expect(t, !transform_in_transition(&transform))
	testing.expect_value(t, Focus{0.5, 1.0}, view_focus(&transform.state.view))
}

@(test)
camera__transform__tests__commands__a_padding_change_during_a_flight_leaves_its_path_and_camera_alone__case_1_keeping_the_center :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_padding_change_during_a_flight_leaves_its_path_and_camera_alone(t, .Center)
}

@(test)
camera__transform__tests__commands__a_padding_change_during_a_flight_leaves_its_path_and_camera_alone__case_2_keeping_the_picture :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_padding_change_during_a_flight_leaves_its_path_and_camera_alone(t, .Picture)
}

// A change of the viewport's padding during a flight leaves the camera it
// reports, at once and for the rest of the flight's path, as they would be
// without it, whatever the change keeps.
a_padding_change_during_a_flight_leaves_its_path_and_camera_alone :: proc(t: ^testing.T, keep: Padding_Keep) {
	flying :: proc() -> (transform: Transform, start: time.Tick) {
		transform = sized(800, 600)
		transform_jump_to(&transform, &Camera_Options{center = ll(10.0, 20.0), zoom = 10.0})
		start = start_clock(&transform)
		camera := Camera_Options {
			center = ll(12.0, 24.0),
			zoom   = 13.0,
			pitch  = 40.0,
			focus  = Focus{0.5, 0.75},
		}
		animation := linear_second()
		transform_fly_to(&transform, &camera, &animation, false)
		run_to(&transform, start, 0.5)
		return transform, start
	}
	expected, expected_start := flying()
	defer transform_destroy(&expected)
	transform, start := flying()
	defer transform_destroy(&transform)

	padding := insets(0.0, 0.0, 300.0, 0.0)
	transform_set_padding(&transform, &padding, keep)
	testing.expect_value(t, transform_camera_options(&expected), transform_camera_options(&transform))
	for k in ([?]f64{0.75, 1.0}) {
		run_to(&expected, expected_start, k)
		run_to(&transform, start, k)
		expected_camera, camera := transform_camera_options(&expected), transform_camera_options(&transform)
		testing.expectf(t, expected_camera == camera, "%v: %v is not %v", k, camera, expected_camera)
	}
	testing.expect(t, !transform_in_transition(&transform))
}

@(test)
camera__transform__tests__commands__altitude_changes_throughout_a_stationary_animation__case_1_ease :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	altitude_changes_throughout_a_stationary_animation(t, false)
}

@(test)
camera__transform__tests__commands__altitude_changes_throughout_a_stationary_animation__case_2_flight :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	altitude_changes_throughout_a_stationary_animation(t, true)
}

altitude_changes_throughout_a_stationary_animation :: proc(t: ^testing.T, fly: bool) {
	transform := sized(1000, 1000)
	defer transform_destroy(&transform)
	start := start_clock(&transform)
	animation := eased_options(LINEAR, 1 * time.Second)
	camera := Camera_Options {
		center_altitude = 100.0,
	}
	if fly {
		transform_fly_to(&transform, &camera, &animation, false)
	} else {
		transform_ease_to(&transform, &camera, &animation)
	}
	run_to(&transform, start, 0.5)
	halfway := view_center_altitude(&transform.state.view)
	run_to(&transform, start, 1.0)
	testing.expect_value(t, view_center_altitude(&transform.state.view), 100.0)
	testkit.expect_abs_diff_eq(t, halfway, 50.0, epsilon = 1e-5)
}
