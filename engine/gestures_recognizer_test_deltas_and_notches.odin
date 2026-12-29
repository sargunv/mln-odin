#+test
#+private file
package mln_engine

import "core:c/libc"
import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:slice"
import "core:testing"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

location :: proc(lat, lon: f64) -> mln_style.Lat_Lng {
	lat_lng, err := mln_style.lat_lng_make(lat, lon)
	fmt.assertf(err == nil, "%v, %v is no location", lat, lon)
	return lat_lng
}

// `notch` as the only notch, for `transform_set_notches` to own.
zoom_notches :: proc(notch: Notch) -> Camera_Notches {
	notches := CAMERA_NOTCHES_NONE
	notches.zoom = slice.clone_to_dynamic([]Notch{notch})
	return notches
}

// The default notches with `notch` as the zoom's, for `transform_set_notches`
// to own.
default_and_zoom_notches :: proc(notch: Notch) -> Camera_Notches {
	notches := camera_notches_default()
	delete(notches.zoom)
	notches.zoom = slice.clone_to_dynamic([]Notch{notch})
	return notches
}

// `detent` without its snap as the bearing's, and no other detent.
bearing_detents_without_snap :: proc(detent: Detent) -> Camera_Detents {
	bearing := detent
	bearing.snap_tolerance = 0.0
	result := CAMERA_DETENTS_NONE
	result.bearing = bearing
	return result
}

// Holds the camera's frame clock at `time_`.
hold_frame_clock :: proc(rig: ^Rig, time_: time.Tick) {
	clock := transform_frame_clock(&rig.input.camera.transform)
	defer transform_frame_clock_destroy(&clock)
	transform_frame_clock_hold(&clock, time_)
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__cancelled_deltas_dont_glide_and_a_touch_takes_over :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	for _ in 0 ..< 10 {
		rig.now += 16.0
		rig_pinch(&rig, math.pow(f64(2.0), 0.05), 0.0)
	}
	testing.expect(t, gesture_recognizer_handle(&rig.input, Input_Delta_Cancel{}, rig.now))
	testing.expect_value(t, rig_settle(&rig), 0)
	testing.expect(t, !transform_is_gesture_in_progress(&rig.input.camera.transform))
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), 12.5, epsilon = 1e-9)
	testing.expect(t, !gesture_recognizer_handle(&rig.input, Input_Delta_Cancel{}, rig.now), "nothing under way")

	// A touch takes the gesture over: the pinch joins it, and ends with it,
	// at the touch's speed.
	rig_pinch(&rig, 2.0, 0.0)
	rig_down(&rig, 1, .Touch, 300.0, 300.0)
	rig.now += 16.0
	rig_pinch(&rig, 2.0, 0.0)
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), 14.5, epsilon = 1e-9)
	testing.expect(t, !rig_delta_end(&rig, nil))
	testing.expect(t, !gesture_recognizer_handle(&rig.input, Input_Delta_Cancel{}, rig.now))
	rig_up(&rig, 1, 300.0, 300.0)
	rig_settle(&rig)
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), 14.5, epsilon = 1e-9)
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__cancelled_deltas_leave_a_pending_tap_to_confirm :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	position := p(200.0, 200.0)
	rig_down(&rig, 1, .Mouse, position.x, position.y)
	rig_up(&rig, 1, position.x, position.y)
	tap := gesture_recognizer_take_events(&rig.input)
	defer delete(tap)
	testing.expectf(t, slice.equal(tap[:], []Gesture_Event{Gesture_Event_Tap{id = 1, position = position}}), "%v", tap)
	// A trackpad pinch starts inside the double-tap interval of 300 ms, and
	// the platform takes it away.
	rig.now += 50.0
	rig_pinch(&rig, 1.1, 0.0)
	testing.expect(t, gesture_recognizer_handle(&rig.input, Input_Delta_Cancel{}, rig.now))
	rig.now += 250.0
	gesture_recognizer_tick(&rig.input, rig.now)
	single_tap := gesture_recognizer_take_events(&rig.input)
	defer delete(single_tap)
	testing.expectf(
		t,
		slice.equal(single_tap[:], []Gesture_Event{Gesture_Event_Single_Tap{id = 1, position = position}}),
		"%v",
		single_tap,
	)
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__a_fling_releases_the_deltas_under_way_at_its_speed :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	{
		// Scrolls at 10 px per 16 ms, 625 px/s, then the platform's fling at
		// 1000 px/s, as Android Auto sends them.
		rig := rig_make()
		defer rig_destroy(&rig)
		ground := rig_unproject(&rig, p(400.0, 300.0))
		for _ in 0 ..< 8 {
			rig.now += 16.0
			rig_scroll(&rig, 10.0)
		}
		testing.expect(t, rig_delta_end(&rig, Fling{pan = p(1000.0, 0.0)}))
		testing.expect(t, !gesture_recognizer_is_active(&rig.input))
		rig_settle(&rig)
		testkit.expect_abs_diff_eq(
			t,
			rig_project(&rig, ground).x - 480.0,
			recognizer_test_glide(1000.0),
			epsilon = 0.01,
		)
		// One gesture, then its glide.
		seen := make([dynamic]Camera_Change_Source)
		defer delete(seen)
		for change in rig.input.camera.changes {
			append(&seen, change.source)
		}
		clear(&rig.input.camera.changes)
		if testing.expect(t, len(seen) > 0) {
			for source in seen[:len(seen) - 1] {
				testing.expectf(t, source == .Gesture, "%v", seen)
			}
			testing.expect_value(t, seen[len(seen) - 1], Camera_Change_Source.Momentum)
		}
	}

	// Without a fling, the scrolls glide at their own speed.
	rig := rig_make()
	defer rig_destroy(&rig)
	ground := rig_unproject(&rig, p(400.0, 300.0))
	for _ in 0 ..< 8 {
		rig.now += 16.0
		rig_scroll(&rig, 10.0)
	}
	testing.expect(t, rig_delta_end(&rig, nil))
	rig_settle(&rig)
	testkit.expect_abs_diff_eq(t, rig_project(&rig, ground).x - 480.0, recognizer_test_glide(625.0), epsilon = 0.01)
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__a_fling_without_deltas_is_a_gesture_of_its_own :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	{
		rig := rig_make()
		defer rig_destroy(&rig)
		animation := Animation_Options {
			duration = 500 * time.Millisecond,
		}
		transform_ease_to(&rig.input.camera.transform, &Camera_Options{bearing = 45.0}, &animation)
		ground := rig_unproject(&rig, p(200.0, 200.0))
		fling := Fling {
			anchor = p(200.0, 200.0),
			pan    = p(1000.0, 0.0),
			zoom   = 2.0,
		}
		testing.expect(t, rig_delta_end(&rig, fling))
		testing.expect(
			t,
			transform_is_gesture_in_progress(&rig.input.camera.transform),
			"the gesture lasts through its glide",
		)
		rig_settle(&rig)
		testing.expect(t, !transform_is_gesture_in_progress(&rig.input.camera.transform))
		testing.expectf(t, rig_bearing(&rig) == 0.0, "the fling stopped the camera's animation: %v", rig_bearing(&rig))
		testing.expectf(t, rig_zoom(&rig) > 12.2, "%v", rig_zoom(&rig))
		// The pan glides, and the zoom holds the fling's position.
		moved := rig_project(&rig, ground)
		testing.expectf(t, moved.x - 200.0 > recognizer_test_glide(1000.0) - 1.0, "%v", moved)
	}

	// A fling of parts that are off, or with no speed, does nothing, and
	// nothing under way has nothing to end.
	off := GESTURE_OPTIONS_DEFAULT
	off.axes.pan = false
	rig := rig_with(&off)
	defer rig_destroy(&rig)
	testing.expect(t, !rig_delta_end(&rig, Fling{pan = p(1000.0, 0.0)}))
	testing.expect(t, !rig_delta_end(&rig, Fling{}))
	testing.expect(t, !rig_delta_end(&rig, nil))
	testing.expect(t, !transform_is_gesture_in_progress(&rig.input.camera.transform))
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__discrete_deltas_finish_their_ease_after_they_end :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	rig_send(&rig, key(p(0.0, 0.0), 30.0, 0.0))
	rig_frame(&rig)
	testing.expect(t, rig_delta_end(&rig, nil))
	rig_settle(&rig)
	testkit.expect_abs_diff_eq(t, rig_bearing(&rig), 30.0, epsilon = 1e-9)
	testing.expect(t, !transform_is_gesture_in_progress(&rig.input.camera.transform))
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__a_discrete_delta_eases_around_its_position :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	zoom := rig_zoom(&rig)
	at := p(100.0, 100.0)
	ground := rig_unproject(&rig, at)
	// A detent toward the user zooms in.
	rig_send(&rig, detents(at, -1.0))
	testing.expectf(t, rig_zoom(&rig) == zoom, "the delta eases from the next frame: %v, not %v", rig_zoom(&rig), zoom)
	steps := make([dynamic]f64)
	defer delete(steps)
	last := zoom
	for _ in 0 ..< 13 {
		rig_frame(&rig)
		append(&steps, rig_zoom(&rig) - last)
		last = rig_zoom(&rig)
		// Each step holds the anchor to within rounding, which adds up.
		under := rig_project(&rig, ground)
		testing.expectf(t, distance(under, at) < 1e-5, "%v", under)
	}
	// 200 ms: at 13 frames of 16 ms it has arrived.
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), zoom + f64(1.0) / f64(3.0), epsilon = 1e-9)
	testing.expectf(t, slice.all_of_proc(steps[:], proc(step: f64) -> bool {return step >= 0.0}), "%v", steps)
	testing.expectf(t, steps[0] < f64(1.0) / f64(6.0), "it eases in: %v", steps)
	// Deltas are one gesture until 200 ms after their last input and ease.
	testing.expect(t, transform_is_gesture_in_progress(&rig.input.camera.transform))
	rig_settle(&rig)
	testing.expect(t, !transform_is_gesture_in_progress(&rig.input.camera.transform))
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__a_discrete_delta_mid_ease_adds_up_without_slowing :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	zoom := rig_zoom(&rig)
	at := p(400.0, 300.0)
	rig_send(&rig, detents(at, -1.0))
	last := zoom
	speed := 0.0
	for _ in 0 ..< 6 {
		rig_frame(&rig)
		speed = rig_zoom(&rig) - last
		last = rig_zoom(&rig)
	}
	// A second detent 96 ms in: the zoom keeps going at least as fast.
	rig_send(&rig, detents(at, -1.0))
	rig_frame(&rig)
	after := rig_zoom(&rig) - last
	testing.expectf(t, after >= speed - 1e-9, "%v after %v", after, speed)
	rig_settle(&rig)
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), zoom + f64(2.0) / f64(3.0), epsilon = 1e-9)
}

// Spins the wheel at `at` faster than detents ease, 10 detents a frame for
// a second (`direction` 1 zooms out), then turns back a detent; returns the
// zoom it reached and the zoom once the detent back settles. Each detent
// retargets the ease to the limit, which the zoom closes in on.
spin_into_a_limit_and_back :: proc(rig: ^Rig, at: Screen_Coordinate, direction: f64) -> (limit, back: f64) {
	for _ in 0 ..< 60 {
		rig_send(rig, detents(at, 10.0 * direction))
		rig_frame(rig)
	}
	limit = rig_zoom(rig)
	rig_send(rig, detents(at, -direction))
	rig_settle(rig)
	return limit, rig_zoom(rig)
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__notches_past_a_zoom_limit_dont_hold_the_zoom_there :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	at := p(400.0, 300.0)
	// The zoom, then the direction.
	for pair in ([?][2]f64{{2.0, 1.0}, {20.0, -1.0}}) {
		zoom, direction := pair[0], pair[1]
		rig := rig_make()
		defer rig_destroy(&rig)
		transform_jump_to(&rig.input.camera.transform, &Camera_Options{zoom = zoom})
		limit, back := spin_into_a_limit_and_back(&rig, at, direction)
		to_min, to_max := gesture_camera_zoom_headroom(&rig.input.camera.gesture_camera)
		testkit.expect_abs_diff_eq(t, limit, back + (to_min if direction > 0.0 else to_max), epsilon = 1e-6)
		testkit.expect_abs_diff_eq(t, back, limit + direction / 3.0, epsilon = 1e-6)
	}
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__notches_on_the_globe_zoom_out_to_the_floor_at_the_center_latitude :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	transform_set_projection(&rig.input.camera.transform, view_projection_vertical_perspective())
	transform_jump_to(&rig.input.camera.transform, &Camera_Options{center = location(60.0, 20.0), zoom = 1.0})
	limit, back := spin_into_a_limit_and_back(&rig, p(400.0, 300.0), 1.0)
	// The floor at 60° is a level below the plain minimum.
	min_zoom := transform_state_min_zoom(&rig.input.camera.transform.state)
	testkit.expect_abs_diff_eq(t, limit, min_zoom - 1.0, epsilon = 1e-6)
	testing.expectf(t, limit < min_zoom - 0.5, "%v", limit)
	testkit.expect_abs_diff_eq(t, back, limit + f64(1.0) / f64(3.0), epsilon = 1e-6)
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__notches_zoom_out_to_the_floor_screen_bounds_set :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	bounds := mln_style.lat_lng_bounds_hull(location(52.3, 4.8), location(52.4, 5.0))
	limits := rig.input.camera.transform.state.limits
	limits.bounds = bounds
	limits.constrain_mode = .Screen
	testing.expect(t, transform_set_limits(&rig.input.camera.transform, limits) == nil)
	transform_jump_to(&rig.input.camera.transform, &Camera_Options{center = location(52.35, 4.9), zoom = 14.0})
	limit, back := spin_into_a_limit_and_back(&rig, p(400.0, 300.0), 1.0)
	// The bounds fill the 800 px width at about 11.46, far above the plain
	// minimum.
	state := &rig.input.camera.transform.state
	domain := transform_state_domain(state)
	floor, has_floor := camera_domain_screen_floor(&domain)
	testing.expect(t, has_floor)
	testkit.expect_abs_diff_eq(t, limit, floor, epsilon = 1e-6)
	testing.expectf(t, limit > transform_state_min_zoom(state) + 10.0, "%v", limit)
	testkit.expect_abs_diff_eq(t, back, limit + f64(1.0) / f64(3.0), epsilon = 1e-6)
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__a_continuous_delta_moves_at_once_at_most_a_level_a_step :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	at := p(100.0, 100.0)
	zoom := rig_zoom(&rig)
	rig_send(&rig, pixels(at, -30.0))
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), zoom + 0.1, epsilon = 1e-9)
	// One huge delta zooms at most a level.
	zoom = rig_zoom(&rig)
	rig_send(&rig, pixels(at, -10_000.0))
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), zoom + 1.0, epsilon = 1e-9)
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__continuous_and_discrete_deltas_mix :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Each delta is what its host says, not classified by the first deltas
	// of a scroll.
	rig := rig_make()
	defer rig_destroy(&rig)
	zoom := rig_zoom(&rig)
	for _ in 0 ..< 10 {
		rig.now += 16.0
		rig_send(&rig, pixels(p(400.0, 300.0), -2.0))
	}
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), zoom + f64(20.0) / f64(300.0), epsilon = 1e-9)
	zoom = rig_zoom(&rig)
	rig_send(&rig, detents(p(400.0, 300.0), -1.0))
	testing.expectf(t, rig_zoom(&rig) == zoom, "eased: %v, not %v", rig_zoom(&rig), zoom)
	rig_settle(&rig)
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), zoom + f64(1.0) / f64(3.0), epsilon = 1e-9)
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__deltas_zoom_around_where_the_pointer_is_now :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	rig_send(&rig, pixels(p(100.0, 100.0), -30.0))
	at := p(600.0, 400.0)
	ground := rig_unproject(&rig, at)
	rig_send(&rig, pixels(at, -30.0))
	under := rig_project(&rig, ground)
	testing.expectf(t, distance(under, at) < 1e-6, "%v", under)
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__a_delta_stops_the_cameras_animations :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	animation := Animation_Options {
		duration = 500 * time.Millisecond,
	}
	transform_ease_to(&rig.input.camera.transform, &Camera_Options{bearing = 45.0}, &animation)
	rig_send(&rig, detents(p(400.0, 300.0), 1.0))
	testing.expect(t, !transform_in_transition(&rig.input.camera.transform))
	testing.expect(t, transform_is_gesture_in_progress(&rig.input.camera.transform))
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__discrete_deltas_pan_turn_and_tilt :: proc(t: ^testing.T) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	rig_send(&rig, key(p(0.0, 0.0), 15.0, 10.0))
	rig_settle(&rig)
	testkit.expect_abs_diff_eq(t, rig_bearing(&rig), 15.0, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, rig_pitch(&rig), 10.0, epsilon = 1e-9)
	ground := rig_unproject(&rig, p(400.0, 300.0))
	rig_send(&rig, key(p(100.0, 0.0), 0.0, 0.0))
	rig_settle(&rig)
	moved := rig_project(&rig, ground)
	testing.expectf(t, distance(moved, p(500.0, 300.0)) < 1e-6, "%v", moved)
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__input_interrupts_animations :: proc(t: ^testing.T) {
	testkit.begin(t)
	animation := Animation_Options {
		duration = 500 * time.Millisecond,
	}
	{
		rig := rig_make()
		defer rig_destroy(&rig)
		transform_ease_to(&rig.input.camera.transform, &Camera_Options{zoom = 4.0}, &animation)
		rig_frame(&rig)
		rig_down(&rig, 1, .Mouse, 10.0, 10.0)
		testing.expect(t, !transform_in_transition(&rig.input.camera.transform))
	}

	// Or only the recognizer's own.
	options := GESTURE_OPTIONS_DEFAULT
	options.interrupt_animations = false
	rig := rig_with(&options)
	defer rig_destroy(&rig)
	transform_ease_to(&rig.input.camera.transform, &Camera_Options{zoom = 4.0}, &animation)
	rig_frame(&rig)
	rig_down(&rig, 1, .Mouse, 10.0, 10.0)
	testing.expect(t, transform_in_transition(&rig.input.camera.transform))
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__a_cancelled_pointer_stops_the_gesture_and_the_cameras_animations :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	rig_down(&rig, 1, .Mouse, 400.0, 300.0)
	rig.now += 16.0
	rig_to(&rig, 1, 450.0, 300.0)
	// An animation the app starts mid-gesture.
	animation := Animation_Options {
		duration = 500 * time.Millisecond,
	}
	transform_ease_to(&rig.input.camera.transform, &Camera_Options{bearing = 45.0}, &animation)
	rig_send(&rig, Input_Pointer_Cancel{id = 1})
	testing.expect(t, !transform_is_gesture_in_progress(&rig.input.camera.transform))
	testing.expect(t, !transform_in_transition(&rig.input.camera.transform), "no glide, and the animation stopped")
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__a_delta_during_a_drag_leaves_the_drag_going :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	zoom := rig_zoom(&rig)
	rig_down(&rig, 1, .Mouse, 400.0, 300.0)
	for i in 1 ..= 4 {
		rig.now += 16.0
		rig_to(&rig, 1, 400.0 + 10.0 * f64(i), 300.0)
	}
	// A key mid-drag eases its delta within the drag's gesture.
	rig_send(&rig, zoom_delta(p(400.0, 300.0), true, 1.0))
	testing.expect(t, transform_is_gesture_in_progress(&rig.input.camera.transform))
	for i in 5 ..= 8 {
		rig.now += 16.0
		rig_to(&rig, 1, 400.0 + 10.0 * f64(i), 300.0)
		rig_frame(&rig)
	}
	testing.expect(t, transform_is_gesture_in_progress(&rig.input.camera.transform))
	// The release still glides, and the gesture lasts until it ends.
	rig_up(&rig, 1, 480.0, 300.0)
	testing.expect(t, transform_in_transition(&rig.input.camera.transform))
	testing.expect(t, transform_is_gesture_in_progress(&rig.input.camera.transform))
	rig_settle(&rig)
	testing.expect(t, !transform_is_gesture_in_progress(&rig.input.camera.transform))
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), zoom + 1.0, epsilon = 1e-9)
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__a_command_through_the_recognizer_stops_its_eases :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	rig_send(&rig, key(p(0.0, 0.0), 30.0, 0.0))
	rig_frame(&rig)
	north := Camera_Update {
		mode = .Ease,
		camera = Camera_Options{bearing = 0.0},
		animation = Animation_Options{duration = 100 * time.Millisecond},
		phase = .None,
	}
	gesture_recognizer_step_to(&rig.input, &north)
	rig_settle(&rig)
	testkit.expect_abs_diff_eq(t, rig_bearing(&rig), 0.0, epsilon = 1e-9)
}

// An element of `notch_events`.
Notch_Events_Result :: struct {
	axis:   Camera_Axis,
	value:  f64,
	kind:   u32,
	source: Notch_Source,
}

// The notches reported since the last call: the axis, the value, the kind, and
// whether they fired during active input or post-release momentum. The list is
// in temp memory.
notch_events :: proc(rig: ^Rig) -> []Notch_Events_Result {
	events := make([dynamic]Notch_Events_Result, context.temp_allocator)
	for n in rig.input.camera.notches {
		append(&events, Notch_Events_Result{n.axis, n.value, n.kind, n.source})
	}
	clear(&rig.input.camera.notches)
	return events[:]
}

expect_notch_events :: proc(t: ^testing.T, rig: ^Rig, expected: []Notch_Events_Result, loc := #caller_location) {
	events := notch_events(rig)
	testing.expectf(t, slice.equal(events, expected), "expected %v, got %v", expected, events, loc = loc)
}

// Twists two fingers `degrees` counterclockwise around (400, 300), a frame
// per move, holds still, and lifts them.
twist :: proc(rig: ^Rig, degrees: f64) {
	rig_down(rig, 1, .Touch, 300.0, 300.0)
	rig_down(rig, 2, .Touch, 500.0, 300.0)
	for i in 1 ..= 10 {
		angle := -math.to_radians(f64(i) / 10.0 * degrees)
		sin, cos := support.sin_cos(angle)
		dx, dy := cos * 100.0, sin * 100.0
		rig.now += 16.0
		rig_to(rig, 1, 400.0 - dx, 300.0 - dy)
		rig_to(rig, 2, 400.0 + dx, 300.0 + dy)
		rig_frame(rig)
	}
	rig.now += 300.0
	rig_up(rig, 1, 0.0, 0.0)
	rig_up(rig, 2, 0.0, 0.0)
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__a_twist_and_its_snap_report_the_notches_they_reach :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	{
		// The twist starts at north, which is silent, turns away, and the snap
		// settles back on it with `.Momentum` source.
		rig := rig_make()
		defer rig_destroy(&rig)
		twist(&rig, 19.5)
		expect_notch_events(t, &rig, {})
		rig_settle(&rig)
		expect_notch_events(t, &rig, {{.Bearing, 0.0, 0, .Momentum}})
	}

	// A twist across north reports it as `.Active` while fingers are down.
	rig := rig_make()
	defer rig_destroy(&rig)
	transform_jump_to(&rig.input.camera.transform, &Camera_Options{bearing = -10.0})
	notches := CAMERA_NOTCHES_NONE
	notches.bearing = slice.clone_to_dynamic([]Notch{{spacing = 90.0, offset = 0.0, kind = 3}})
	testing.expect(t, transform_set_notches(&rig.input.camera.transform, notches) == nil)
	twist(&rig, 40.0)
	expect_notch_events(t, &rig, {{.Bearing, 0.0, 3, .Active}})
	rig_settle(&rig)
	expect_notch_events(t, &rig, {})
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__notch_cooldown_uses_the_maps_clock_even_between_ticks :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	test_camera_detents(&rig.input.camera, CAMERA_DETENTS_NONE)
	transform_jump_to(&rig.input.camera.transform, &Camera_Options{bearing = -5.0})
	rig_pinch(&rig, 1.0, -10.0)
	expect_notch_events(t, &rig, {{.Bearing, 0.0, 0, .Active}})
	rig.now += 100.0
	rig_pinch(&rig, 1.0, 10.0)
	expect_notch_events(t, &rig, {})
	hold_frame_clock(&rig, time.tick_add(rig.time, 50 * time.Millisecond))
	rig_pinch(&rig, 1.0, -10.0)
	expect_notch_events(t, &rig, {{.Bearing, 0.0, 0, .Active}})
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__editing_notches_preserves_the_cooldown_on_each_axis :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	test_camera_detents(&rig.input.camera, CAMERA_DETENTS_NONE)
	transform_jump_to(&rig.input.camera.transform, &Camera_Options{bearing = -5.0})
	rig_pinch(&rig, 1.0, -10.0)
	expect_notch_events(t, &rig, {{.Bearing, 0.0, 0, .Active}})
	testing.expect(
		t,
		transform_set_notches(
			&rig.input.camera.transform,
			default_and_zoom_notches({spacing = 1.0, offset = 0.5, kind = 7}),
		) ==
		nil,
	)
	hold_frame_clock(&rig, time.tick_add(rig.time, 49 * time.Millisecond))
	rig_pinch(&rig, 2.0, 10.0)
	expect_notch_events(t, &rig, {{.Zoom, 12.5, 7, .Active}})
	testing.expect(
		t,
		transform_set_notches(
			&rig.input.camera.transform,
			default_and_zoom_notches({spacing = 1.0, offset = 0.5, kind = 8}),
		) ==
		nil,
	)
	hold_frame_clock(&rig, time.tick_add(rig.time, 50 * time.Millisecond))
	rig_pinch(&rig, 0.5, -10.0)
	expect_notch_events(t, &rig, {{.Bearing, 0.0, 0, .Active}})
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__a_notch_crossed_on_the_final_move_before_lift_is_active :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	momentum := CAMERA_MOMENTUM_DEFAULT
	momentum.bearing = nil
	testing.expect(t, transform_set_momentum(&rig.input.camera.transform, &momentum) == nil)
	test_camera_detents(&rig.input.camera, CAMERA_DETENTS_NONE)
	transform_jump_to(&rig.input.camera.transform, &Camera_Options{bearing = -5.0})

	// Move across 0° and lift immediately without an intervening frame tick.
	rig_down_action(&rig, 1, .Mouse, 200.0, 200.0, .Rotate, {})
	rig.now += 16.0
	rig_to(&rig, 1, 220.0, 200.0)
	rig.now += 16.0
	rig_up(&rig, 1, 220.0, 200.0)
	expect_notch_events(t, &rig, {{.Bearing, 0.0, 0, .Active}})
	rig_settle(&rig)
	expect_notch_events(t, &rig, {})
}

release_inside_detent_scales_inferred_velocity_before_min_speed :: proc(t: ^testing.T, carrying: bool) {
	// Rotate into the ±12° north detent at ~80°/s raw speed (above 60°/s
	// min_speed): inside the well, detent gain halves the velocity to ~40°/s,
	// dropping the glide below `min_speed`.
	rig := rig_make()
	defer rig_destroy(&rig)
	test_camera_detents(&rig.input.camera, bearing_detents_without_snap(DETENT_BEARING))
	transform_jump_to(&rig.input.camera.transform, &Camera_Options{bearing = -14.0})
	if carrying {
		testing.expect(t, rig_delta_end(&rig, Fling{bearing = 100.0}))
		rig_frame(&rig)
		testing.expect(t, transform_in_transition(&rig.input.camera.transform))
	}
	for _ in 0 ..< 13 {
		rig.now += 16.0
		rig_send(
			&rig,
			Input_Delta{anchor = nil, discrete = false, pan = p(0.0, 0.0), zoom = 0.0, bearing = 1.28, pitch = 0.0},
		)
	}
	testing.expect(t, rig_delta_end(&rig, nil))
	bearing := rig_bearing(&rig)
	rig_settle(&rig)
	testkit.expect_abs_diff_eq(t, rig_bearing(&rig), bearing, epsilon = 1e-9)
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__release_inside_detent_scales_inferred_velocity_before_min_speed__case_1_from_rest :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	release_inside_detent_scales_inferred_velocity_before_min_speed(t, false)
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__release_inside_detent_scales_inferred_velocity_before_min_speed__case_2_carrying_a_glide :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	release_inside_detent_scales_inferred_velocity_before_min_speed(t, true)
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__idle_deltas_overscrolled_past_elastic_limit_report_momentum_notch_on_rebound :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	testing.expect(
		t,
		transform_set_notches(&rig.input.camera.transform, zoom_notches({spacing = 1.0, offset = 0.0, kind = 9})) ==
		nil,
	)
	limits := rig.input.camera.transform.state.limits
	limits.max_zoom = 12.0
	limits.elasticity = CAMERA_ELASTICITY_DEFAULT
	testing.expect(t, transform_set_limits(&rig.input.camera.transform, limits) == nil)
	transform_jump_to(&rig.input.camera.transform, &Camera_Options{zoom = 12.0})

	// Overscroll past max_zoom = 12.0 with continuous deltas, then let the
	// delta gesture idle (an `end_phase` without a release) so the elastic
	// spring rebounds back to the 12.0 notch.
	for _ in 0 ..< 8 {
		rig.now += 16.0
		rig_send(
			&rig,
			Input_Delta{anchor = nil, discrete = false, pan = p(0.0, 0.0), zoom = 0.25, bearing = 0.0, pitch = 0.0},
		)
		rig_frame(&rig)
	}
	testing.expectf(t, rig_zoom(&rig) > 12.2, "expected elastic overscroll past 12.0, got %v", rig_zoom(&rig))
	notch_events(&rig)
	// Let the deltas idle and the elastic rebound settle.
	rig_settle(&rig)
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), 12.0, epsilon = 0.02)
	events := notch_events(&rig)
	testing.expect(
		t,
		slice.contains(events, Notch_Events_Result{.Zoom, 12.0, 9, .Momentum}),
		"elastic rebound after idle deltas should report Momentum notch at 12.0",
	)
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__bearing_detent_slows_continuous_rotation_near_north_but_not_discrete_deltas :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// Continuous delta crossing north feels resistance proportional to strength.
	bearing_after :: proc(t: ^testing.T, detent: Detent) -> f64 {
		rig := rig_make()
		defer rig_destroy(&rig)
		momentum := CAMERA_MOMENTUM_DEFAULT
		momentum.bearing = nil
		testing.expect(t, transform_set_momentum(&rig.input.camera.transform, &momentum) == nil)
		test_camera_detents(&rig.input.camera, bearing_detents_without_snap(detent))
		transform_jump_to(&rig.input.camera.transform, &Camera_Options{bearing = -6.0})
		for _ in 0 ..< 12 {
			rig.now += 16.0
			rig_send(
				&rig,
				Input_Delta{anchor = nil, discrete = false, pan = p(0.0, 0.0), zoom = 0.0, bearing = 1.0, pitch = 0.0},
			)
		}
		return rig_bearing(&rig)
	}

	free := bearing_after(t, DETENT_DISABLED)
	gentle := bearing_after(t, DETENT_BEARING)
	strong := DETENT_BEARING
	strong.strength = 1.0
	full := bearing_after(t, strong)
	testkit.expect_abs_diff_eq(t, free, 6.0, epsilon = 1e-6)
	testing.expectf(t, gentle > 0.0 && gentle < free, "gentle=%v, free=%v", gentle, free)
	testing.expectf(t, full > -1.0 && full < gentle, "full=%v, gentle=%v", full, gentle)

	// Discrete deltas (e.g. keyboard rotation) bypass the detent completely.
	rig := rig_make()
	defer rig_destroy(&rig)
	rig_send(
		&rig,
		Input_Delta{anchor = nil, discrete = true, pan = p(0.0, 0.0), zoom = 0.0, bearing = 15.0, pitch = 0.0},
	)
	rig_settle(&rig)
	testkit.expect_abs_diff_eq(t, rig_bearing(&rig), 15.0, epsilon = 1e-6)
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__a_delta_reports_zoom_notches :: proc(t: ^testing.T) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	testing.expect(
		t,
		transform_set_notches(&rig.input.camera.transform, zoom_notches({spacing = 1.0, offset = 0.0, kind = 7})) ==
		nil,
	)
	for _ in 0 ..< 4 {
		rig_send(&rig, pixels(p(400.0, 300.0), -90.0))
		rig_frame(&rig)
	}
	rig_settle(&rig)
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), 13.2, epsilon = 1e-9)
	expect_notch_events(t, &rig, {{.Zoom, 13.0, 7, .Active}})
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__a_pan_reports_no_notches_on_the_zoom_it_carries_along :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// A pan on the globe changes the zoom with the center's latitude, to keep
	// the planet's size: here across a whole level, during the drag.
	rig := globe_rig(0.0, 2.5, 0.0)
	defer rig_destroy(&rig)
	testing.expect(
		t,
		transform_set_notches(&rig.input.camera.transform, zoom_notches({spacing = 1.0, offset = 0.0, kind = 7})) ==
		nil,
	)
	path := line(p(400.0, 100.0), p(400.0, 500.0), 8.0)
	defer delete(path, context.allocator)
	rig_down(&rig, 1, .Mouse, path[0].x, path[0].y)
	for at in path[1:] {
		rig.now += 16.0
		rig_to(&rig, 1, at.x, at.y)
		rig_frame(&rig)
	}
	testing.expectf(t, rig_zoom(&rig) < 1.9, "the pan carried the zoom to %v", rig_zoom(&rig))
	rig_up(&rig, 1, 400.0, 500.0)
	rig_settle(&rig)
	expect_notch_events(t, &rig, {})
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__a_zoom_glide_reports_momentum_while_a_discrete_pitch_step_resumes :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	notches := zoom_notches({spacing = 1.0, offset = 0.0, kind = 7})
	notches.pitch = slice.clone_to_dynamic([]Notch{{spacing = 90.0, offset = 5.0, kind = 8}})
	testing.expect(t, transform_set_notches(&rig.input.camera.transform, notches) == nil)
	transform_jump_to(&rig.input.camera.transform, &Camera_Options{zoom = 11.8})
	rig_send(&rig, key(p(0.0, 0.0), 0.0, 10.0))
	rig_send(&rig, zoom_delta(p(400.0, 300.0), false, 0.1))
	testing.expect(t, rig_delta_end(&rig, Fling{zoom = 2.0}))
	rig_frame(&rig)
	testing.expect(t, rig_pitch(&rig) > 0.0 && rig_zoom(&rig) < 12.0)
	rig_settle(&rig)
	events := notch_events(&rig)
	testing.expectf(t, slice.contains(events, Notch_Events_Result{.Pitch, 5.0, 8, .Active}), "%v", events)
	testing.expectf(t, slice.contains(events, Notch_Events_Result{.Zoom, 12.0, 7, .Momentum}), "%v", events)
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__a_fling_and_a_command_in_a_gesture_report_the_notches_they_reach :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	notches := zoom_notches({spacing = 1.0, offset = 0.0, kind = 7})

	{
		// A fling the platform measured moves the zoom in its glide alone.
		rig := rig_make()
		defer rig_destroy(&rig)
		testing.expect(t, transform_set_notches(&rig.input.camera.transform, camera_notches_clone(&notches)) == nil)
		transform_jump_to(&rig.input.camera.transform, &Camera_Options{zoom = 11.9})
		testing.expect(t, rig_delta_end(&rig, Fling{zoom = 2.0}))
		rig_settle(&rig)
		testing.expectf(t, rig_zoom(&rig) > 12.1, "%v", rig_zoom(&rig))
		expect_notch_events(t, &rig, {{.Zoom, 12.0, 7, .Momentum}})
	}

	// A host's command under a press is an update of the press's gesture.
	rig := rig_make()
	defer rig_destroy(&rig)
	testing.expect(t, transform_set_notches(&rig.input.camera.transform, notches) == nil)
	rig_down(&rig, 1, .Mouse, 400.0, 300.0)
	gesture_recognizer_step_to(
		&rig.input,
		&Camera_Update {
			mode = .Jump,
			camera = Camera_Options{zoom = 13.5},
			animation = Animation_Options{},
			phase = .None,
		},
	)
	rig_frame(&rig)
	expect_notch_events(t, &rig, {{.Zoom, 13.0, 7, .Active}})
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__commands_after_a_gesture_report_no_notches :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	transform_jump_to(&rig.input.camera.transform, &Camera_Options{bearing = 25.0})

	// Once a gesture's snap ends, so do its notches: a command that turns
	// back across north reports nothing.
	twist(&rig, 3.0)
	rig_settle(&rig)
	animation := Animation_Options {
		duration = 200 * time.Millisecond,
	}
	transform_ease_to(&rig.input.camera.transform, &Camera_Options{bearing = -20.0}, &animation)
	rig_settle(&rig)
	expect_notch_events(t, &rig, {})
}

options_out_of_range_are_rejected :: proc(
	t: ^testing.T,
	change: proc(options: ^Gesture_Options),
	error: Invalid_Gesture_Options,
) {
	rig := rig_make()
	defer rig_destroy(&rig)
	options := GESTURE_OPTIONS_DEFAULT
	change(&options)
	testing.expect_value(t, gesture_recognizer_set_options(&rig.input, options), error)
	testing.expect_value(t, rig.input.options, GESTURE_OPTIONS_DEFAULT)
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__options_out_of_range_are_rejected__case_1_tap_drag_rate :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	options_out_of_range_are_rejected(
		t,
		proc(options: ^Gesture_Options) {options.gestures.tap_drag.zoom_per_px = math.nan_f64()},
		Invalid_Gesture_Options_Rate{},
	)
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__options_out_of_range_are_rejected__case_2_max_step_zoom :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	options_out_of_range_are_rejected(
		t,
		proc(options: ^Gesture_Options) {options.gestures.deltas.max_step_zoom = 0.0},
		Invalid_Gesture_Options_Max_Step_Zoom{},
	)
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__options_out_of_range_are_rejected__case_3_touch_slop :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	options_out_of_range_are_rejected(
		t,
		proc(options: ^Gesture_Options) {options.metrics.touch_slop = -1.0},
		Invalid_Gesture_Options_Metric("touch_slop"),
	)
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__options_out_of_range_are_rejected__case_4_long_press :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	options_out_of_range_are_rejected(
		t,
		proc(options: ^Gesture_Options) {options.metrics.long_press = 0},
		Invalid_Gesture_Options_Long_Press{},
	)
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__the_next_tick_is_every_frame_only_while_something_moves :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	{
		rig := rig_make()
		defer rig_destroy(&rig)
		testing.expect_value(t, gesture_recognizer_next_tick(&rig.input), nil)
		// A press held still waits for the long press; a drag waits for input.
		rig_down(&rig, 1, .Mouse, 200.0, 200.0)
		testing.expect_value(t, gesture_recognizer_next_tick(&rig.input), Next_Tick(rig.now + 500.0))
		rig.now += 16.0
		rig_to(&rig, 1, 250.0, 200.0)
		testing.expect_value(t, gesture_recognizer_next_tick(&rig.input), nil)
		rig.now += 300.0
		rig_up(&rig, 1, 250.0, 200.0)
		rig_settle(&rig)
		testing.expect_value(t, gesture_recognizer_next_tick(&rig.input), nil)
	}

	// A continuous delta asks only for its idle end.
	rig := rig_make()
	defer rig_destroy(&rig)
	rig_send(&rig, pixels(p(400.0, 300.0), -30.0))
	testing.expect_value(t, gesture_recognizer_next_tick(&rig.input), Next_Tick(rig.now + 200.0))
	// A discrete one asks for frames while it eases.
	rig_send(&rig, detents(p(400.0, 300.0), -1.0))
	testing.expect_value(t, gesture_recognizer_next_tick(&rig.input), Next_Tick(Next_Tick_Frame{}))
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__camera_center_anchors_hold_the_camera_center_across_gestures_and_deltas :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	options := GESTURE_OPTIONS_DEFAULT
	options.gestures.pinch.pan = false
	options.gestures.pinch.zoom_anchor = .Camera_Center
	options.gestures.pinch.rotate_anchor = .Camera_Center
	options.gestures.double_tap.anchor = .Camera_Center
	rig := rig_with(&options)
	defer rig_destroy(&rig)
	padding := Edge_Insets {
		top    = 0.0,
		left   = 0.0,
		bottom = 200.0,
		right  = 0.0,
	}
	transform_set_padding(&rig.input.camera.transform, &padding, .Center)
	focus := Focus{0.75, 0.25}
	transform_jump_to(&rig.input.camera.transform, &Camera_Options{focus = focus})
	// The bottom padding leaves 800x400 of the 800x600 view, whose point
	// three quarters across and a quarter down is (600, 100).
	camera_center := p(600.0, 100.0)
	ground := rig_unproject(&rig, camera_center)

	// Delta with a nil anchor holds the camera's center.
	rig_send(
		&rig,
		Input_Delta{anchor = nil, discrete = false, pan = p(0.0, 0.0), zoom = 1.0, bearing = 30.0, pitch = 0.0},
	)
	at := rig_project(&rig, ground)
	testing.expectf(t, distance(at, camera_center) < 1e-5, "%v", at)

	// Off-center pinch with `.Camera_Center` anchors holds the camera's center.
	rig_down(&rig, 1, .Touch, 100.0, 400.0)
	rig_down(&rig, 2, .Touch, 300.0, 400.0)
	for i in 1 ..= 10 {
		half := 100.0 + 10.0 * f64(i)
		a := f64(i) * 0.05
		rig.now += 16.0
		sin, cos := support.sin_cos(a)
		rig_to(&rig, 1, 200.0 - half * cos, 400.0 - half * sin)
		rig_to(&rig, 2, 200.0 + half * cos, 400.0 + half * sin)
	}
	rig.now += 300.0
	rig_up(&rig, 1, 100.0, 400.0)
	rig_up(&rig, 2, 300.0, 400.0)
	rig_settle(&rig)
	at = rig_project(&rig, ground)
	testing.expectf(t, distance(at, camera_center) < 1e-4, "%v", at)

	// Off-center double tap with a `.Camera_Center` anchor holds the camera's center.
	rig.now += 1000.0
	rig_down(&rig, 1, .Touch, 100.0, 500.0)
	rig_up(&rig, 1, 100.0, 500.0)
	rig.now += 150.0
	rig_down(&rig, 1, .Touch, 100.0, 500.0)
	rig_up(&rig, 1, 100.0, 500.0)
	rig_settle(&rig)
	at = rig_project(&rig, ground)
	testing.expectf(t, distance(at, camera_center) < 1e-4, "%v", at)
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__mixed_anchor_pinch_without_pan_applies_focal_before_center :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	options := GESTURE_OPTIONS_DEFAULT
	options.gestures.pinch.pan = false
	options.gestures.pinch.zoom_anchor = .Camera_Center
	options.gestures.pinch.rotate_anchor = .Focal_Point
	rig := rig_with(&options)
	defer rig_destroy(&rig)

	test_camera_detents(&rig.input.camera, CAMERA_DETENTS_NONE)
	// Off-center pinch centered at (200, 400) while camera center is (400, 300).
	focal := p(200.0, 400.0)
	rig_down(&rig, 1, .Touch, 100.0, 400.0)
	rig_down(&rig, 2, .Touch, 300.0, 400.0)
	// Arm both zoom and rotation, then measure one clean combined step.
	for i in 1 ..= 6 {
		half := 100.0 + 15.0 * f64(i)
		a := f64(i) * 0.1
		rig.now += 16.0
		sin, cos := support.sin_cos(a)
		rig_to(&rig, 1, focal.x - half * cos, focal.y - half * sin)
		rig_to(&rig, 2, focal.x + half * cos, focal.y + half * sin)
	}
	before := test_camera_camera(&rig.input.camera)
	half0 := 100.0 + 15.0 * 6.0
	a0 := f64(6.0) * f64(0.1)
	sin0, cos0 := support.sin_cos(a0)
	p1 := [2]f64{focal.x - half0 * cos0, focal.y - half0 * sin0}
	p2 := [2]f64{focal.x + half0 * cos0, focal.y + half0 * sin0}
	half1 := 100.0 + 15.0 * 7.0
	a1 := f64(7.0) * f64(0.1)
	sin1, cos1 := support.sin_cos(a1)
	p1_next := [2]f64{focal.x - half1 * cos1, focal.y - half1 * sin1}
	mid1 := (p1_next + p2) * 0.5
	v0 := p2 - p1
	v1 := p2 - p1_next
	scale := linalg.length(v1) / linalg.length(v0)
	bearing := -math.to_degrees(libc.atan2(v0.x * v1.y - v0.y * v1.x, linalg.dot(v0, v1)))

	// Expected: focal rotation runs before center zoom.
	expected := rig_with(&options)
	defer rig_destroy(&expected)
	test_camera_detents(&expected.input.camera, CAMERA_DETENTS_NONE)
	transform_jump_to(&expected.input.camera.transform, &before)
	gesture_camera_apply_camera_delta(
		&expected.input.camera.gesture_camera,
		&Camera_Delta{bearing = bearing, anchor = mid1, phase = .Update},
	)
	gesture_camera_apply_camera_delta(
		&expected.input.camera.gesture_camera,
		&Camera_Delta{scale = scale, anchor = nil, phase = .Update},
	)

	rig.now += 16.0
	rig_to(&rig, 1, p1_next.x, p1_next.y)

	actual_center := rig_center(&rig)
	expected_center := rig_center(&expected)
	testkit.expect_abs_diff_eq(t, actual_center.lat, expected_center.lat, epsilon = 1e-12)
	testkit.expect_abs_diff_eq(t, actual_center.lon, expected_center.lon, epsilon = 1e-12)
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__a_pan_delta_with_an_anchor_does_not_reanchor_an_in_flight_center_zoom_ease :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	padding := Edge_Insets {
		top    = 0.0,
		left   = 0.0,
		bottom = 200.0,
		right  = 0.0,
	}
	transform_set_padding(&rig.input.camera.transform, &padding, .Center)
	camera_center := p(400.0, 200.0)
	ground := rig_unproject(&rig, camera_center)

	rig_send(
		&rig,
		Input_Delta{anchor = nil, discrete = true, pan = p(0.0, 0.0), zoom = 1.0, bearing = 0.0, pitch = 0.0},
	)
	rig_frame(&rig)
	// Pan-only delta with an off-center cursor anchor must not reanchor the zoom ease.
	rig_send(
		&rig,
		Input_Delta {
			anchor = p(50.0, 550.0),
			discrete = false,
			pan = p(20.0, 0.0),
			zoom = 0.0,
			bearing = 0.0,
			pitch = 0.0,
		},
	)
	// Track where the ground moved to after the 20 px pan, then verify the
	// remaining zoom ease holds the camera's center (not (50, 550)).
	panned_center_ground := rig_unproject(&rig, camera_center)
	rig_settle(&rig)
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), 13.0, epsilon = 1e-6)
	panned := rig_project(&rig, panned_center_ground)
	testing.expectf(t, distance(panned, camera_center) < 1e-4, "%v", panned)
	testing.expect(t, distance(rig_project(&rig, ground), camera_center) > 10.0)
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__non_interrupting_gestures_still_carry_their_own_caught_pan_glide :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	options := GESTURE_OPTIONS_DEFAULT
	options.interrupt_animations = false

	baseline := rig_with(&options)
	defer rig_destroy(&baseline)
	alone := rig_fling(&baseline, 300.0, 10.0)

	rig := rig_with(&options)
	defer rig_destroy(&rig)
	// Start an app-owned zoom ease with a distinct transition ID.
	transform_ease_to(
		&rig.input.camera.transform,
		&Camera_Options{zoom = 14.0},
		&Animation_Options{duration = 2 * time.Second, transition_id = 77},
	)
	// Flick, glide for 96 ms, then flick again in the same direction.
	rig_down(&rig, 1, .Touch, 100.0, 300.0)
	for step in 1 ..= 6 {
		rig.now += 16.0
		rig_to(&rig, 1, 100.0 + f64(step) * 10.0, 300.0)
	}
	rig_up(&rig, 1, 160.0, 300.0)
	for _ in 0 ..< 6 {
		rig_frame(&rig)
	}
	carried := rig_fling(&rig, 300.0, 10.0)
	testing.expectf(t, carried > alone + 50.0, "expected caught-glide carry (%v) > single fling (%v)", carried, alone)
	// The app's zoom ease survived both gestures and finished at 14.0.
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), 14.0, epsilon = 1e-4)
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__disabling_an_axis_mid_gesture_prevents_snap_and_zeros_its_release :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	test_camera_detents(&rig.input.camera, CAMERA_DETENTS_NONE)
	// Rotate drag past pointer slop (3 px) to ~4° (inside the 7° north snap
	// tolerance), moving fast enough to have nonzero bearing velocity on lift.
	rig_send(
		&rig,
		Input_Pointer_Down{id = 1, kind = .Mouse, position = p(400.0, 300.0), drag_action = .Rotate, flags = {}},
	)
	rig.now += 16.0
	rig_to(&rig, 1, 408.0, 300.0)
	bearing_before_lift := rig_bearing(&rig)
	testing.expectf(t, abs(bearing_before_lift) > 1.0 && abs(bearing_before_lift) < 7.0, "%v", bearing_before_lift)

	// Disable bearing before lift.
	options := rig.input.options
	options.axes.bearing = false
	testing.expect(t, gesture_recognizer_set_options(&rig.input, options) == nil)

	rig.now += 16.0
	rig_up(&rig, 1, 408.0, 300.0)
	release, released := rig.input.camera.released.?
	testing.expect(t, released, "release recorded on lift")
	testing.expect(t, !release.axes.bearing)
	testing.expect_value(t, release.bearing, 0.0)
	rig_settle(&rig)
	testkit.expect_abs_diff_eq(t, rig_bearing(&rig), bearing_before_lift, epsilon = 1e-6)
}

@(test)
gestures__recognizer__recognizer_test__deltas_and_notches__non_interrupting_begin_cancels_spring_started_by_own_cancel :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	options := GESTURE_OPTIONS_DEFAULT
	options.interrupt_animations = false
	rig := rig_with(&options)
	defer rig_destroy(&rig)
	limits := rig.input.camera.transform.state.limits
	limits.max_zoom = 12.0
	testing.expect(t, transform_set_limits(&rig.input.camera.transform, limits) == nil)
	transform_jump_to(&rig.input.camera.transform, &Camera_Options{zoom = 12.0})

	// Overscroll zoom past max_zoom, then cancel the gesture to start a return spring.
	rig_send(
		&rig,
		Input_Delta{anchor = nil, discrete = false, pan = p(0.0, 0.0), zoom = 1.0, bearing = 0.0, pitch = 0.0},
	)
	testing.expect(t, rig_zoom(&rig) > 12.1)
	rig_send(&rig, Input_Delta_Cancel{})
	testing.expect(t, transform_in_transition(&rig.input.camera.transform))
	rig_frame(&rig)

	// Starting a new gesture before the spring finishes must cancel the
	// recognizer's own cancel-generated return spring.
	rig_down(&rig, 1, .Touch, 200.0, 200.0)
	rig.now += 16.0
	rig_to(&rig, 1, 220.0, 200.0)
	held_zoom := rig_zoom(&rig)
	testing.expect(t, !transform_in_transition(&rig.input.camera.transform))
	rig_frame(&rig)
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), held_zoom, epsilon = 1e-9)
}
