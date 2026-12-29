#+test
#+private file
package mln_engine

import "core:c/libc"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:testing"
import "core:time"
import "mln:support"
import "mln:support/testkit"

expect_events :: proc(
	t: ^testing.T,
	rig: ^Rig,
	expected: []Gesture_Event,
	message := "the events",
	loc := #caller_location,
) {
	events := gesture_recognizer_take_events(&rig.input)
	defer delete(events)
	testing.expectf(
		t,
		slice.equal(events[:], expected),
		"%s: expected %v, got %v",
		message,
		expected,
		events,
		loc = loc,
	)
}

expect_box :: proc(t: ^testing.T, rig: ^Rig, expected: Maybe([2]Screen_Coordinate), loc := #caller_location) {
	testing.expect_value(t, gesture_recognizer_box_zoom(&rig.input), expected, loc = loc)
}

@(test)
gestures__recognizer__recognizer_test__pan_and_drag__dragging_pans_and_glides_on :: proc(t: ^testing.T) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	ground := rig_unproject(&rig, p(400.0, 300.0))
	rig_down(&rig, 1, .Mouse, 400.0, 300.0)
	testing.expect(t, transform_is_gesture_in_progress(&rig.input.camera.transform))
	for i in 1 ..= 10 {
		rig.now += 16.0
		rig_to(&rig, 1, 400.0 + 10.0 * f64(i), 300.0)
		rig_frame(&rig)
	}
	// The ground under the pointer follows it.
	under := rig_project(&rig, ground)
	testing.expectf(t, distance(under, p(500.0, 300.0)) < 1e-6, "%v", under)
	rig_up(&rig, 1, 500.0, 300.0)
	// The gesture lasts until its glide ends.
	testing.expect(t, transform_is_gesture_in_progress(&rig.input.camera.transform))
	frames_ := rig_settle(&rig)
	testing.expect(t, !transform_is_gesture_in_progress(&rig.input.camera.transform))
	// 10 px every 32 ms, released a frame after the last move: the window
	// starts at the move 112 ms before the release, 30 px back, so
	// 267.9 px/s on average. The pan friction (half-life
	// 140 ms, stopping at 10 px/s) glides (267.9 − 10) / (ln 2 / 0.14 s) =
	// 52.1 px over ln(26.79) / (ln 2 / 0.14 s) = 664 ms.
	testing.expectf(t, frames_ >= 40 && frames_ <= 43, "momentum runs for a while: %d", frames_)
	after := rig_project(&rig, ground)
	glide := (f64(30.0) / f64(0.112) - 10.0) / (f64(math.LN2) / f64(0.14))
	testkit.expect_abs_diff_eq(t, after.x, 500.0 + glide, epsilon = 0.01)
	testkit.expect_abs_diff_eq(t, after.y, 300.0, epsilon = 1e-6)
	events := gesture_recognizer_take_events(&rig.input)
	defer delete(events)
	testing.expect(t, len(events) == 0, "a drag isn't a click")
}

@(test)
gestures__recognizer__recognizer_test__pan_and_drag__holding_still_before_release_stops_momentum :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	rig_down(&rig, 1, .Mouse, 400.0, 300.0)
	rig.now += 16.0
	rig_to(&rig, 1, 450.0, 300.0)
	rig.now += 300.0
	rig_up(&rig, 1, 450.0, 300.0)
	testing.expect(t, !transform_in_transition(&rig.input.camera.transform))
	testing.expect(t, !transform_is_gesture_in_progress(&rig.input.camera.transform))
}

@(test)
gestures__recognizer__recognizer_test__pan_and_drag__a_fling_during_a_pointer_gesture_does_nothing :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	rig_down(&rig, 1, .Mouse, 400.0, 300.0)
	rig.now += 16.0
	rig_to(&rig, 1, 450.0, 300.0)
	testing.expect(t, !rig_delta_end(&rig, Fling{pan = p(1000.0, 0.0)}))
	testing.expect(t, gesture_recognizer_is_active(&rig.input))
}

// Flings from `x` to the right at 10 px per 16 ms (625 px/s) and runs
// `frames_` frames of its glide.
fling_and_glide :: proc(rig: ^Rig, x, direction: f64, frames_: u32) {
	rig_down(rig, 1, .Mouse, x, 300.0)
	for i in 1 ..= 8 {
		rig.now += 16.0
		rig_to(rig, 1, x + direction * 10.0 * f64(i), 300.0)
	}
	rig_up(rig, 1, x + direction * 80.0, 300.0)
	for _ in 0 ..< frames_ {
		rig_frame(rig)
	}
}

@(test)
gestures__recognizer__recognizer_test__pan_and_drag__a_flick_that_catches_a_glide_carries_its_speed :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	alone: f64
	{
		rig := rig_make()
		defer rig_destroy(&rig)
		alone = rig_fling(&rig, 100.0, 10.0)
		// 10 px per 16 ms is 625 px/s.
		testkit.expect_abs_diff_eq(t, alone, recognizer_test_glide(625.0), epsilon = 0.01)
	}

	// Caught 96 ms into its glide, which has slowed to 625 · 2^(−96/140)
	// px/s, a flick the same way adds that speed.
	again: f64
	{
		rig := rig_make()
		defer rig_destroy(&rig)
		fling_and_glide(&rig, 100.0, 1.0, 6)
		again = rig_fling(&rig, 300.0, 10.0)
		caught := 625.0 * libc.exp2(f64(-0.096) / f64(0.14))
		testkit.expect_abs_diff_eq(t, again, recognizer_test_glide(625.0 + caught), epsilon = 0.01)
	}

	// A flick the other way adds nothing.
	{
		rig := rig_make()
		defer rig_destroy(&rig)
		fling_and_glide(&rig, 300.0, -1.0, 6)
		back := rig_fling(&rig, 100.0, 10.0)
		testkit.expect_abs_diff_eq(t, back, alone, epsilon = 0.01)
	}

	// Repeated flicks compound up to the pan's 10 000 px/s cap at most.
	{
		rig := rig_make()
		defer rig_destroy(&rig)
		for _ in 0 ..< 20 {
			fling_and_glide(&rig, 100.0, 1.0, 1)
		}
		compounded := rig_fling(&rig, 300.0, 10.0)
		testing.expectf(
			t,
			compounded > again && compounded <= recognizer_test_glide(10_000.0) + 0.01,
			"%v",
			compounded,
		)
	}

	// A glide that a command stopped before the press carries nothing.
	{
		rig := rig_make()
		defer rig_destroy(&rig)
		fling_and_glide(&rig, 100.0, 1.0, 6)
		transform_cancel_transitions_with_id(&rig.input.camera.transform, GESTURE_OPTIONS_DEFAULT.transition_id)
		after_cancel := rig_fling(&rig, 300.0, 10.0)
		testkit.expect_abs_diff_eq(t, after_cancel, alone, epsilon = 0.01)
	}
}

@(test)
gestures__recognizer__recognizer_test__pan_and_drag__a_tap_that_catches_a_zoom_in_glide_stops_it :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	for _ in 0 ..< 8 {
		rig.now += 16.0
		rig_pinch(&rig, math.pow(f64(2.0), 0.05), 0.0)
	}
	testing.expect(t, rig_delta_end(&rig, nil))
	rig_frame(&rig)
	rig_frame(&rig)
	testing.expect(t, transform_in_transition(&rig.input.camera.transform))

	// A tap catches the zoom-in glide and must not restart it on lift.
	rig_down(&rig, 1, .Touch, 400.0, 300.0)
	rig.now += 16.0
	rig_up(&rig, 1, 400.0, 300.0)
	caught_zoom := rig_zoom(&rig)
	testing.expect(t, !transform_in_transition(&rig.input.camera.transform))
	rig_settle(&rig)
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), caught_zoom, epsilon = 1e-9)
}

@(test)
gestures__recognizer__recognizer_test__pan_and_drag__braking_before_the_release_still_glides_forward :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// 50 px in 16 ms, then 2 px more 8 ms later, released 1 ms after. A
	// least-squares quadratic read that as −2750 px/s, a glide backwards;
	// the average is 52 px in 25 ms.
	rig := rig_make()
	defer rig_destroy(&rig)
	ground := rig_unproject(&rig, p(100.0, 300.0))
	rig_down(&rig, 1, .Mouse, 100.0, 300.0)
	rig.now += 16.0
	rig_to(&rig, 1, 150.0, 300.0)
	rig.now += 8.0
	rig_to(&rig, 1, 152.0, 300.0)
	rig.now += 1.0
	rig_up(&rig, 1, 152.0, 300.0)
	rig_settle(&rig)
	moved := rig_project(&rig, ground).x - 152.0
	testkit.expect_abs_diff_eq(t, moved, recognizer_test_glide(f64(52.0) / f64(0.025)), epsilon = 0.01)
}

@(test)
gestures__recognizer__recognizer_test__pan_and_drag__a_short_flick_glides_at_its_average_speed :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Speeding up, x = t² / 60 px over 60 ms: 60 px in 60 ms is 1000 px/s,
	// though the final slope is 2000 px/s, which a least-squares quadratic
	// reads.
	rig := rig_make()
	defer rig_destroy(&rig)
	ground := rig_unproject(&rig, p(100.0, 300.0))
	rig_down(&rig, 1, .Mouse, 100.0, 300.0)
	for i in 1 ..= 6 {
		at := 10.0 * f64(i)
		rig.now += 10.0
		rig_to(&rig, 1, 100.0 + at * at / 60.0, 300.0)
	}
	rig_up(&rig, 1, 160.0, 300.0)
	rig_settle(&rig)
	moved := rig_project(&rig, ground).x - 160.0
	testkit.expect_abs_diff_eq(t, moved, recognizer_test_glide(1000.0), epsilon = 0.01)
}

@(test)
gestures__recognizer__recognizer_test__pan_and_drag__turning_near_north_settles_on_north :: proc(t: ^testing.T) {
	testkit.begin(t)
	turn :: proc(rig: ^Rig, degrees: f64) {
		rig_down(rig, 1, .Touch, 300.0, 300.0)
		rig_down(rig, 2, .Touch, 500.0, 300.0)
		for i in 1 ..= 10 {
			sin, cos := support.sin_cos(-math.to_radians(f64(i) / 10.0 * degrees))
			dx, dy := cos * 100.0, sin * 100.0
			rig.now += 16.0
			rig_to(rig, 1, 400.0 - dx, 300.0 - dy)
			rig_to(rig, 2, 400.0 + dx, 300.0 + dy)
		}
	}
	{
		rig := rig_make()
		defer rig_destroy(&rig)
		// Turn 19.5° counterclockwise: 14° arm the rotation, 5.5° turn the map.
		turn(&rig, 19.5)
		turned := rig_bearing(&rig)
		testing.expectf(t, turned >= 3.0 && turned < 7.0, "%v", turned)
		// Held still, then released: no glide, but the bearing settles.
		rig.now += 300.0
		rig_up(&rig, 1, 0.0, 0.0)
		rig_up(&rig, 2, 0.0, 0.0)
		frames_ := rig_settle(&rig)
		testkit.expect_abs_diff_eq(t, rig_bearing(&rig), 0.0, epsilon = 1e-9)
		testing.expectf(t, frames_ >= 17 && frames_ <= 20, "300 ms: %d", frames_)
	}

	// Beyond 7°, it stays.
	{
		rig := rig_make()
		defer rig_destroy(&rig)
		turn(&rig, 30.0)
		rig.now += 300.0
		turned := rig_bearing(&rig)
		rig_up(&rig, 1, 0.0, 0.0)
		rig_up(&rig, 2, 0.0, 0.0)
		rig_settle(&rig)
		testing.expectf(t, turned > 7.0 && rig_bearing(&rig) == turned, "%v", turned)
	}
}

@(test)
gestures__recognizer__recognizer_test__pan_and_drag__a_box_zoom_drag_zooms_to_its_box :: proc(t: ^testing.T) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	zoom := rig_zoom(&rig)
	middle := rig_unproject(&rig, p(300.0, 250.0))
	rig_down_with(&rig, 1, .Mouse, 100.0, 100.0, BOX)
	rig.now += 16.0
	rig_to(&rig, 1, 500.0, 400.0)
	expect_box(t, &rig, [2]Screen_Coordinate{{100.0, 100.0}, {500.0, 400.0}})
	// The box draws; the map stays.
	testing.expect_value(t, rig_zoom(&rig), zoom)
	rig_up(&rig, 1, 500.0, 400.0)
	expect_box(t, &rig, nil)
	rig_settle(&rig)
	// 400 × 300 px in 800 × 600: one level in, on the box's middle.
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), zoom + 1.0, epsilon = 1e-9)
	at := rig_project(&rig, middle)
	testing.expectf(t, distance(at, p(400.0, 300.0)) < 1e-6, "%v", at)
	events := gesture_recognizer_take_events(&rig.input)
	defer delete(events)
	testing.expect(t, len(events) == 0, "a box isn't a tap")

	// Cancelling the pointer, as a host does on Escape, drops it.
	rig_down_with(&rig, 1, .Mouse, 100.0, 100.0, BOX)
	rig_to(&rig, 1, 300.0, 300.0)
	rig_send(&rig, Input_Pointer_Cancel{id = 1})
	expect_box(t, &rig, nil)
	rig_settle(&rig)
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), zoom + 1.0, epsilon = 1e-9)
}

@(test)
gestures__recognizer__recognizer_test__pan_and_drag__a_drag_reads_its_modes_as_it_starts :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Held keys select modes for every pointer: pressing, then holding the
	// key, then moving draws a box.
	rig := rig_make()
	defer rig_destroy(&rig)
	rig_down(&rig, 1, .Mouse, 100.0, 100.0)
	rig_send(&rig, BOX)
	rig_to(&rig, 1, 300.0, 300.0)
	expect_box(t, &rig, [2]Screen_Coordinate{{100.0, 100.0}, {300.0, 300.0}})
	// A change mid-drag doesn't switch it.
	rig_send(&rig, ROTATE)
	rig_to(&rig, 1, 400.0, 300.0)
	expect_box(t, &rig, [2]Screen_Coordinate{{100.0, 100.0}, {400.0, 300.0}})
	testing.expect_value(t, rig_bearing(&rig), 0.0)
	rig_send(&rig, Input_Pointer_Cancel{id = 1})

	// Rotating wins over a box.
	rig_send(&rig, BOX)
	rig_down_with(&rig, 1, .Mouse, 400.0, 300.0, ROTATE)
	rig_to(&rig, 1, 450.0, 300.0)
	expect_box(t, &rig, nil)
	testing.expectf(t, rig_bearing(&rig) > 20.0, "%v", rig_bearing(&rig))
}

@(test)
gestures__recognizer__recognizer_test__pan_and_drag__gestures_and_their_steps_report_themselves_as_gestures :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	// Takes the sources of the changes so far. Returns temp memory.
	take :: proc(rig: ^Rig) -> []Camera_Change_Source {
		changes := &rig.input.camera.changes
		sources := make([]Camera_Change_Source, len(changes), context.temp_allocator)
		for change, i in changes {
			sources[i] = change.source
		}
		clear(changes)
		return sources
	}

	// A drag and its glide.
	rig_fling(&rig, 100.0, 10.0)
	seen := take(&rig)
	if !testing.expect(t, len(seen) > 0, "the drag reports no change") {
		return
	}
	for source in seen[:len(seen) - 1] {
		testing.expectf(t, source == .Gesture, "%v", seen)
	}
	testing.expect_value(t, seen[len(seen) - 1], Camera_Change_Source.Momentum)

	// A key's delta: a gesture until it idles.
	rig_send(&rig, key(p(100.0, 0.0), 0.0, 0.0))
	testing.expect(t, transform_is_gesture_in_progress(&rig.input.camera.transform))
	rig_settle(&rig)
	testing.expect(t, !transform_is_gesture_in_progress(&rig.input.camera.transform))
	for source in take(&rig) {
		testing.expect_value(t, source, Camera_Change_Source.Gesture)
	}
}

@(test)
gestures__recognizer__recognizer_test__pan_and_drag__gestures_report_the_parts_of_the_camera_they_move :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	// Takes the changes so far; returns the parts that any of them names.
	take :: proc(rig: ^Rig) -> Camera_Parts {
		parts: Camera_Parts
		for change in rig.input.camera.changes {
			parts = camera_parts_bitor(parts, change.parts)
		}
		clear(&rig.input.camera.changes)
		return parts
	}

	// A drag and its glide pan.
	rig_fling(&rig, 100.0, 10.0)
	testing.expect_value(t, take(&rig), Camera_Parts{pan = true})

	// A double tap zooms about where it is, which doesn't pan.
	rig.now += 1000.0
	for _ in 0 ..< 2 {
		rig.now += 100.0
		rig_down(&rig, 1, .Mouse, 201.0, 200.0)
		rig_up(&rig, 1, 201.0, 200.0)
	}
	rig_settle(&rig)
	testing.expect_value(t, take(&rig), Camera_Parts{zoom = true})

	// A platform pinch zooms and turns about its center, and glides on.
	for _ in 0 ..< 10 {
		rig.now += 16.0
		rig_pinch(&rig, math.pow(f64(2.0), 0.05), -2.0)
	}
	rig_delta_end(&rig, nil)
	rig_settle(&rig)
	testing.expect_value(t, take(&rig), Camera_Parts{zoom = true, bearing = true})

	// Two fingers that move apart and turn pan too, as their midpoint moves.
	rig.now += 1000.0
	rig_down(&rig, 1, .Touch, 300.0, 300.0)
	rig_down(&rig, 2, .Touch, 500.0, 300.0)
	for i in 1 ..= 10 {
		k := f64(i) / 10.0
		rig.now += 16.0
		rig_to(&rig, 1, 300.0 - 50.0 * k, 300.0 - 50.0 * k)
		rig_to(&rig, 2, 500.0 + 50.0 * k, 300.0 + 50.0 * k)
		rig_frame(&rig)
	}
	rig.now += 500.0
	rig_up(&rig, 1, 250.0, 250.0)
	rig_up(&rig, 2, 550.0, 350.0)
	rig_settle(&rig)
	testing.expect_value(t, take(&rig), Camera_Parts{pan = true, zoom = true, bearing = true, pitch = false})

	// A key tilts.
	rig_send(&rig, key(p(0.0, 0.0), 0.0, 5.0))
	rig_settle(&rig)
	testing.expect_value(t, take(&rig), Camera_Parts{pitch = true})
}

// A mouse drag on the globe turns it around the cursor, as
// transform_move_by_with_anchor does with it, and not around the view
// center.
@(test)
gestures__recognizer__recognizer_test__pan_and_drag__a_drag_on_the_globe_turns_it_around_the_cursor :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	make_globe :: proc(moved: ^Transform) {
		transform_set_projection(moved, view_projection_vertical_perspective())
		transform_jump_to(moved, &Camera_Options{center = ll(30.0, 20.0), zoom = 1.0})
	}
	rig := rig_make()
	defer rig_destroy(&rig)
	make_globe(&rig.input.camera.transform)
	direct := transform()
	defer transform_destroy(&direct)
	make_globe(&direct)
	centered := transform()
	defer transform_destroy(&centered)
	make_globe(&centered)
	rig_down(&rig, 1, .Mouse, 480.0, 240.0)
	for i in 1 ..= 10 {
		rig.now += 16.0
		cursor := p(480.0 + 6.0 * f64(i), 240.0 + 3.0 * f64(i))
		rig_to(&rig, 1, cursor.x, cursor.y)
		_, direct_err := transform_move_by_with_anchor(
			&direct,
			&Screen_Coordinate{6.0, 3.0},
			cursor,
			&Animation_Options{},
		)
		testing.expect(t, direct_err == nil)
		_, centered_err := transform_move_by(&centered, &Screen_Coordinate{6.0, 3.0}, &Animation_Options{})
		testing.expect(t, centered_err == nil)
	}
	dragged := unwrapped_center(&rig.input.camera.transform)
	testing.expect_value(t, dragged, unwrapped_center(&direct))
	around_the_center := unwrapped_center(&centered)
	testing.expectf(
		t,
		abs(dragged.lat - around_the_center.lat) > 0.5 || abs(dragged.lon - around_the_center.lon) > 0.5,
		"%v %v",
		dragged,
		around_the_center,
	)
}

// A release glides on from where its pan was held: a mouse's last position,
// two fingers' midpoint, the platform's deltas' anchor, or its fling's.
@(test)
gestures__recognizer__recognizer_test__pan_and_drag__a_release_carries_where_its_pan_was_held__case_1_mouse :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_release_carries_where_its_pan_was_held(t, proc(t: ^testing.T, rig: ^Rig) {
			rig_down(rig, 1, .Mouse, 400.0, 300.0)
			for i in 1 ..= 8 {
				rig.now += 16.0
				rig_to(rig, 1, 400.0 + 10.0 * f64(i), 300.0)
			}
			rig_up(rig, 1, 480.0, 300.0)
		}, p(480.0, 300.0))
}

@(test)
gestures__recognizer__recognizer_test__pan_and_drag__a_release_carries_where_its_pan_was_held__case_2_two_fingers :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_release_carries_where_its_pan_was_held(t, proc(t: ^testing.T, rig: ^Rig) {
			rig_down(rig, 1, .Touch, 300.0, 300.0)
			rig_down(rig, 2, .Touch, 500.0, 300.0)
			for i in 1 ..= 8 {
				rig.now += 16.0
				rig_to(rig, 1, 300.0 + 10.0 * f64(i), 300.0 + 5.0 * f64(i))
				rig_to(rig, 2, 500.0 + 10.0 * f64(i), 300.0 + 5.0 * f64(i))
			}
			rig_up(rig, 1, 380.0, 340.0)
			rig_up(rig, 2, 580.0, 340.0)
		}, p(480.0, 340.0))
}

@(test)
gestures__recognizer__recognizer_test__pan_and_drag__a_release_carries_where_its_pan_was_held__case_3_deltas :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_release_carries_where_its_pan_was_held(t, proc(t: ^testing.T, rig: ^Rig) {
			for _ in 0 ..< 8 {
				rig.now += 16.0
				pan := p(10.0, 0.0)
				rig_send(
					rig,
					Input_Delta {
						anchor = p(200.0, 150.0),
						discrete = false,
						pan = pan,
						zoom = 0.0,
						bearing = 0.0,
						pitch = 0.0,
					},
				)
			}
			testing.expect(t, rig_delta_end(rig, nil))
		}, p(200.0, 150.0))
}

@(test)
gestures__recognizer__recognizer_test__pan_and_drag__a_release_carries_where_its_pan_was_held__case_4_fling :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_release_carries_where_its_pan_was_held(t, proc(t: ^testing.T, rig: ^Rig) {
			testing.expect(t, rig_delta_end(rig, Fling{pan = p(1000.0, 0.0), anchor = p(250.0, 350.0)}))
		}, p(250.0, 350.0))
}

a_release_carries_where_its_pan_was_held :: proc(
	t: ^testing.T,
	gesture: proc(t: ^testing.T, rig: ^Rig),
	held: Screen_Coordinate,
) {
	rig := rig_make()
	defer rig_destroy(&rig)
	gesture(t, &rig)
	release, released := rig.input.camera.released.?
	if !testing.expect(t, released, "pan released") {
		return
	}
	testing.expect(t, release.pan.x != 0.0 || release.pan.y != 0.0, "no pan velocity")
	testing.expect_value(t, release.pan_anchor, held)
}

// `turns` times around a circle of `radius` px that starts and ends at
// `start`, its points at most `step` px apart. Returns memory from `allocator`;
// free it with `delete`.
@(require_results)
circles :: proc(
	start: Screen_Coordinate,
	radius, turns, step: f64,
	allocator := context.allocator,
) -> []Screen_Coordinate {
	steps := support.ceil(turns * math.TAU * radius / step)
	points := make([dynamic]Screen_Coordinate, allocator)
	for i in 0 ..= support.saturating_cast(u32, steps) {
		sin, cos := support.sin_cos(turns * math.TAU * f64(i) / steps)
		append(&points, p(start.x - radius + radius * cos, start.y + radius * sin))
	}
	return points[:]
}

// Drags the mouse along `path`, without releasing it; returns the farthest
// the location under the press got from the pointer, in px.
drag_drift :: proc(rig: ^Rig, path: []Screen_Coordinate) -> f64 {
	ground := rig_unproject(rig, path[0])
	rig_down(rig, 1, .Mouse, path[0].x, path[0].y)
	drift := f64(0.0)
	for at in path[1:] {
		rig.now += 16.0
		rig_to(rig, 1, at.x, at.y)
		drift = support.max_num(drift, distance(rig_project(rig, ground), at))
	}
	return drift
}

// With the bearing held, each step of a drag on the globe loses
// the turn its rotation would give the bearing. Left at that, the location
// grabbed ends these drags tens to hundreds of pixels from the pointer at
// zoom 2, and up to 50 px at zoom 6. The zoom follows the center's latitude
// through the drag, to keep the planet's size; the location is held at that
// zoom.
@(test)
gestures__recognizer__recognizer_test__pan_and_drag__a_drag_on_the_globe_holds_the_location_it_grabbed :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	Named_Path :: struct {
		name:   string,
		points: []Screen_Coordinate, // Owned.
	}
	paths := [?]Named_Path {
		{"across", line(p(250.0, 300.0), p(550.0, 300.0), 4.0)},
		{"across, above the center", line(p(250.0, 220.0), p(550.0, 220.0), 4.0)},
		{"diagonal", line(p(300.0, 200.0), p(520.0, 420.0), 4.0)},
		{"north", line(p(400.0, 250.0), p(430.0, 500.0), 4.0)},
		{"circles", circles(p(460.0, 300.0), 60.0, 3.0, 4.0)},
		{"wide circles", circles(p(520.0, 300.0), 120.0, 5.0, 4.0)},
		{"wide circles, coarse steps", circles(p(520.0, 300.0), 120.0, 5.0, 20.0)},
	}
	defer for path in paths {
		delete(path.points, context.allocator)
	}
	// At zoom 2 with a pitch, the pointer of most of these is at the planet's
	// edge or off it, where the drag doesn't hold.
	for zoom_and_pitch in ([3][2]f64{{2.0, 0.0}, {6.0, 0.0}, {6.0, 45.0}}) {
		zoom, pitch := zoom_and_pitch[0], zoom_and_pitch[1]
		for path in paths {
			if zoom == 2.0 && path.name == "north" {
				// Ends with the center near the pole.
				continue
			}
			rig := globe_rig(30.0, zoom, pitch)
			defer rig_destroy(&rig)
			drift := drag_drift(&rig, path.points)
			testing.expectf(t, drift < 0.01, "%s at zoom %v, pitch %v: %v px", path.name, zoom, pitch, drift)
			testkit.expect_abs_diff_eq(t, rig_bearing(&rig), 0.0, epsilon = 1e-9)
		}
	}
	rig := globe_rig(60.0, 2.0, 0.0)
	defer rig_destroy(&rig)
	drift := drag_drift(&rig, paths[5].points)
	testing.expectf(t, drift < 0.01, "at latitude 60: %v px", drift)
	// A drag that returns to its press returns the camera.
	returned := unwrapped_center(&rig.input.camera.transform)
	testkit.expect_abs_diff_eq(t, returned.lat, 60.0, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, returned.lon, 20.0, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), 2.0, epsilon = 1e-6)
}

// Where a drag on the globe can't hold its location (the pointer
// at the planet's edge or off it, the center near a pole, a location that
// would turn the planet much faster than the pointer moves), it carries on
// as a drag that doesn't, and takes hold again when it can. Neither change
// jumps: the center moves no more than a few px along the surface per px of
// pointer travel.
@(test)
gestures__recognizer__recognizer_test__pan_and_drag__a_drag_on_the_globe_changes_how_it_holds_without_a_jump__case_1_off_globe :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_drag_on_the_globe_changes_how_it_holds_without_a_jump(
		t,
		globe_rig(30.0, 1.0, 0.0),
		p(400.0, 300.0),
		p(720.0, 300.0),
	)
}

@(test)
gestures__recognizer__recognizer_test__pan_and_drag__a_drag_on_the_globe_changes_how_it_holds_without_a_jump__case_2_diagonally_off_globe :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_drag_on_the_globe_changes_how_it_holds_without_a_jump(
		t,
		globe_rig(30.0, 1.0, 0.0),
		p(380.0, 320.0),
		p(640.0, 80.0),
	)
}

@(test)
gestures__recognizer__recognizer_test__pan_and_drag__a_drag_on_the_globe_changes_how_it_holds_without_a_jump__case_3_sideways_at_high_latitude :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_drag_on_the_globe_changes_how_it_holds_without_a_jump(
		t,
		globe_rig(50.0, 2.0, 0.0),
		p(400.0, 130.0),
		p(700.0, 130.0),
	)
}

@(test)
gestures__recognizer__recognizer_test__pan_and_drag__a_drag_on_the_globe_changes_how_it_holds_without_a_jump__case_4_sideways_near_pole :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_drag_on_the_globe_changes_how_it_holds_without_a_jump(
		t,
		globe_rig(40.0, 2.0, 0.0),
		p(430.0, 60.0),
		p(100.0, 100.0),
	)
}

@(test)
gestures__recognizer__recognizer_test__pan_and_drag__a_drag_on_the_globe_changes_how_it_holds_without_a_jump__case_5_toward_north_pole :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_drag_on_the_globe_changes_how_it_holds_without_a_jump(
		t,
		globe_rig(60.0, 2.0, 0.0),
		p(380.0, 200.0),
		p(420.0, 520.0),
	)
}

@(test)
gestures__recognizer__recognizer_test__pan_and_drag__a_drag_on_the_globe_changes_how_it_holds_without_a_jump__case_6_pitched_toward_horizon :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_drag_on_the_globe_changes_how_it_holds_without_a_jump(
		t,
		globe_rig(30.0, 2.0, 45.0),
		p(400.0, 450.0),
		p(520.0, 230.0),
	)
}

@(test)
gestures__recognizer__recognizer_test__pan_and_drag__a_drag_on_the_globe_changes_how_it_holds_without_a_jump__case_7_pitched_sideways :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_drag_on_the_globe_changes_how_it_holds_without_a_jump(
		t,
		globe_rig(30.0, 2.0, 45.0),
		p(200.0, 400.0),
		p(700.0, 330.0),
	)
}

@(test)
gestures__recognizer__recognizer_test__pan_and_drag__a_drag_on_the_globe_changes_how_it_holds_without_a_jump__case_8_toward_south_pole :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_drag_on_the_globe_changes_how_it_holds_without_a_jump(
		t,
		globe_rig(-60.0, 3.0, 30.0),
		p(380.0, 400.0),
		p(420.0, 20.0),
	)
}

// Takes ownership of `rig`.
a_drag_on_the_globe_changes_how_it_holds_without_a_jump :: proc(t: ^testing.T, rig: Rig, from, to: Screen_Coordinate) {
	rig := rig
	defer rig_destroy(&rig)
	// There and back.
	there := line(from, to, 1.0)
	defer delete(there, context.allocator)
	back := line(to, from, 1.0)
	defer delete(back, context.allocator)
	path := slice.concatenate([][]Screen_Coordinate{there, back[1:]})
	defer delete(path, context.allocator)
	rig_down(&rig, 1, .Mouse, from.x, from.y)
	// The first step that moves the map is the jump past the click
	// tolerance, from the press.
	last := from
	fastest := f64(0.0)
	for at in path[1:] {
		rig.now += 16.0
		before := unwrapped_center(&rig.input.camera.transform)
		radius :=
			512.0 *
			libc.exp2(rig_zoom(&rig)) /
			math.TAU /
			support.max_num(math.cos(math.to_radians(before.lat)), math.cos(math.to_radians(f64(85.051_129))))
		rig_to(&rig, 1, at.x, at.y)
		after := unwrapped_center(&rig.input.camera.transform)
		if after == before {
			continue
		}
		sin_a, cos_a := support.sin_cos(math.to_radians(before.lat))
		sin_b, cos_b := support.sin_cos(math.to_radians(after.lat))
		longitude := math.to_radians(after.lon - before.lon)
		turn := libc.acos(support.clamp_nan(sin_a * sin_b + cos_a * cos_b * math.cos(longitude), -1.0, 1.0))
		fastest = support.max_num(fastest, turn * radius / distance(at, last))
		last = at
	}
	testing.expectf(t, fastest > 0.5, "%v", fastest)
	testing.expectf(t, fastest < 5.0, "the center moved %v px per px", fastest)
}

// A second finger landing, and the pinch that follows, take the
// drag's hold over without moving the map back to where the first finger
// grabbed it.
@(test)
gestures__recognizer__recognizer_test__pan_and_drag__a_finger_landing_in_a_globe_drag_doesnt_jump :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := globe_rig(30.0, 2.0, 0.0)
	defer rig_destroy(&rig)
	rig_down(&rig, 1, .Touch, 300.0, 300.0)
	for i in 1 ..= 20 {
		rig.now += 16.0
		rig_to(&rig, 1, 300.0 + 4.0 * f64(i), 300.0)
	}
	rig_down(&rig, 2, .Touch, 500.0, 200.0)
	ground := rig_unproject(&rig, p(440.0, 250.0))
	for i in 1 ..= 20 {
		rig.now += 16.0
		shift := 4.0 * f64(i)
		before := rig_project(&rig, ground)
		rig_to(&rig, 1, 380.0 + shift, 300.0)
		rig_to(&rig, 2, 500.0 + shift, 200.0)
		step := distance(rig_project(&rig, ground), before)
		testing.expectf(t, step < 6.0, "step %d: %v px", i, step)
	}
	// The pan of two fingers holds the location under their middle.
	drift := distance(rig_project(&rig, ground), p(520.0, 250.0))
	testing.expectf(t, drift < 0.5, "%v px", drift)
}

@(test)
gestures__recognizer__recognizer_test__pan_and_drag__a_pan_can_glide_as_androids_fling :: proc(t: ^testing.T) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	momentum := CAMERA_MOMENTUM_DEFAULT
	momentum.pan = MOMENTUM_DECAY_ANDROID_FLING
	err := transform_set_momentum(&rig.input.camera.transform, &momentum)
	testing.expect(t, err == nil)
	// 500 px/s: Android's fling glides 0.35 × the speed × its duration.
	past := rig_fling(&rig, 100.0, 8.0)
	seconds := 0.555_182 * math.pow(f64(0.5), 0.736_267_6)
	testkit.expect_abs_diff_eq(t, past, f64(0.35) * f64(500.0) * seconds, epsilon = 1.0)
}

@(test)
gestures__recognizer__recognizer_test__pan_and_drag__a_cancelled_finger_cancels_the_whole_gesture :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// Two fingers that would tap: one is taken away, so the other's lift
	// reports no two-finger tap.
	rig := rig_make()
	defer rig_destroy(&rig)
	rig_down(&rig, 1, .Touch, 300.0, 300.0)
	rig_down(&rig, 2, .Touch, 400.0, 300.0)
	rig.now += 60.0
	rig_send(&rig, Input_Pointer_Cancel{id = 1})
	rig_up(&rig, 2, 400.0, 300.0)
	expect_events(t, &rig, {})

	// A delta that joined the gesture stops with it, and the remaining
	// finger moves nothing.
	rig_down(&rig, 1, .Touch, 300.0, 300.0)
	rig_down(&rig, 2, .Touch, 400.0, 300.0)
	rig_send(&rig, detents(p(350.0, 300.0), -3.0))
	rig_frame(&rig)
	rig_send(&rig, Input_Pointer_Cancel{id = 1})
	zoom := rig_zoom(&rig)
	ground := rig_unproject(&rig, p(400.0, 300.0))
	rig.now += 16.0
	rig_to(&rig, 2, 450.0, 300.0)
	rig_up(&rig, 2, 450.0, 300.0)
	rig_settle(&rig)
	testing.expect_value(t, rig_zoom(&rig), zoom)
	testing.expect(t, distance(rig_project(&rig, ground), p(400.0, 300.0)) < 1e-6)
	testing.expect(t, !transform_is_gesture_in_progress(&rig.input.camera.transform))
}

// A rig whose camera is a 256 pixel square view of the identity's world
// square at zoom 0, centered on the square's north edge, so that the top of
// the view is north of the square, where no location is. Free it with
// `rig_destroy`.
@(require_results)
north_of_the_identity_square :: proc() -> Rig {
	rig := rig_make()
	camera := &rig.input.camera
	transform_set_projection(&camera.transform, view_projection_planar(identity()))
	err := transform_resize(&camera.transform, {256, 256})
	fmt.assertf(err == nil, "the size is refused")
	transform_jump_to(&camera.transform, &Camera_Options{center = ll(90.0, 0.0), zoom = 0.0})
	test_camera_take_events(camera)
	return rig
}

// A drag that starts where no location is moves the map as far as the
// pointer, rather than holding the square's edge under it.
@(test)
gestures__recognizer__recognizer_test__pan_and_drag__a_drag_from_north_of_the_identity_square_pans_by_the_distance_dragged :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := north_of_the_identity_square()
	defer rig_destroy(&rig)
	pole := ll(90.0, 0.0)
	testkit.expect_abs_diff_eq(t, 128.0, rig_project(&rig, pole).y, epsilon = 1e-6)

	rig_down(&rig, 1, .Mouse, 128.0, 40.0)
	rig.now += 16.0
	rig_to(&rig, 1, 128.0, 30.0)
	// Held still past the release window, so no glide follows.
	rig.now += 1000.0
	rig_up(&rig, 1, 128.0, 30.0)
	rig_settle(&rig)

	// At zoom 0 the identity's 180 degrees are 512 pixels.
	moved := rig_center(&rig)
	testkit.expect_abs_diff_eq(t, f64(90.0) - f64(10.0) * f64(180.0) / f64(512.0), moved.lat, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, 118.0, rig_project(&rig, pole).y, epsilon = 1e-6)
}

// A zoom around a point where no location is zooms around the center,
// rather than holding the square's edge, which would slide along under the
// point as the map zooms.
@(test)
gestures__recognizer__recognizer_test__pan_and_drag__a_zoom_from_north_of_the_identity_square_zooms_around_the_center :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := north_of_the_identity_square()
	defer rig_destroy(&rig)
	rig_send(&rig, zoom_delta(p(200.0, 40.0), false, 1.0))

	testkit.expect_abs_diff_eq(t, 1.0, rig_zoom(&rig), epsilon = 1e-6)
	zoomed := rig_center(&rig)
	testkit.expect_abs_diff_eq(t, 90.0, zoomed.lat, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, 0.0, zoomed.lon, epsilon = 1e-6)
}

@(test)
gestures__recognizer__recognizer_test__pan_and_drag__zero_step_and_box_durations_apply_immediately_and_metrics_control_slop_and_timeouts :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	options := GESTURE_OPTIONS_DEFAULT
	options.gestures.deltas.step_duration = 0
	options.gestures.box_zoom.duration = 0
	options.metrics.touch_slop = 20.0
	options.metrics.pointer_slop = 2.0
	options.metrics.long_press = 250 * time.Millisecond
	rig := rig_with(&options)
	defer rig_destroy(&rig)

	// Discrete delta applies immediately when step_duration is zero.
	zoom := rig_zoom(&rig)
	rig_send(
		&rig,
		Input_Delta{anchor = nil, discrete = true, pan = p(0.0, 0.0), zoom = 1.0, bearing = 0.0, pitch = 0.0},
	)
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), zoom + 1.0, epsilon = 1e-9)

	// Box zoom jumps immediately when box_zoom.duration is zero.
	rig_down_action(&rig, 1, .Mouse, 100.0, 100.0, .Box_Zoom, Pointer_Flags{})
	rig_to(&rig, 1, 500.0, 400.0)
	rig_up(&rig, 1, 500.0, 400.0)
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), zoom + 2.0, epsilon = 1e-9)

	// Touch slop 20 px lets a 15 px touch press stay a tap, while mouse slop 2 px drags at 5 px.
	rig.now += 1000.0
	delete(gesture_recognizer_take_events(&rig.input))
	rig_down(&rig, 1, .Touch, 200.0, 200.0)
	rig_to(&rig, 1, 215.0, 200.0)
	rig_up(&rig, 1, 215.0, 200.0)
	expect_events(t, &rig, {Gesture_Event_Tap{id = 1, position = p(215.0, 200.0)}})

	// Long press fires at the custom 250 ms timeout.
	rig.now += 1000.0
	gesture_recognizer_tick(&rig.input, rig.now)
	delete(gesture_recognizer_take_events(&rig.input))
	rig_down(&rig, 1, .Touch, 200.0, 200.0)
	testing.expect_value(t, gesture_recognizer_next_tick(&rig.input), Next_Tick(rig.now + 250.0))
	rig.now += 250.0
	gesture_recognizer_tick(&rig.input, rig.now)
	expect_events(t, &rig, {Gesture_Event_Long_Press{id = 1, position = p(200.0, 200.0)}})
}

@(test)
gestures__recognizer__recognizer_test__pan_and_drag__drag_rotate_anchor_and_rates_apply :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := GESTURE_OPTIONS_DEFAULT
	options.gestures.drag.rotate_anchor = .Focal_Point
	options.gestures.drag.rotate_bearing_per_px = 1.0
	options.gestures.drag.rotate_pitch_per_px = 0.5
	rig := rig_with(&options)
	defer rig_destroy(&rig)
	test_camera_detents(&rig.input.camera, CAMERA_DETENTS_NONE)
	press := p(200.0, 200.0)
	ground := rig_unproject(&rig, press)

	rig_down_action(&rig, 1, .Mouse, press.x, press.y, .Rotate, Pointer_Flags{})
	rig.now += 16.0
	rig_to(&rig, 1, press.x + 30.0, press.y + 20.0)
	rig.now += 300.0
	rig_up(&rig, 1, press.x + 30.0, press.y + 20.0)
	rig_settle(&rig)
	testkit.expect_abs_diff_eq(t, rig_bearing(&rig), 30.0, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, rig_pitch(&rig), 10.0, epsilon = 1e-6)
	testing.expectf(t, distance(rig_project(&rig, ground), press) < 1e-5, "%v", rig_project(&rig, ground))
}

@(test)
gestures__recognizer__recognizer_test__pan_and_drag__focal_point_rotate_drag_keeps_its_anchor_through_pitch_momentum :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	options := GESTURE_OPTIONS_DEFAULT
	options.gestures.drag.rotate_anchor = .Focal_Point
	options.gestures.drag.rotate_pitch_per_px = -0.5
	rig := rig_with(&options)
	defer rig_destroy(&rig)
	press := p(200.0, 200.0)
	ground := rig_unproject(&rig, press)

	rig_down_action(&rig, 1, .Mouse, press.x, press.y, .Rotate, Pointer_Flags{})
	for i in 1 ..= 6 {
		rig.now += 16.0
		rig_to(&rig, 1, press.x, press.y - 10.0 * f64(i))
	}
	pitch_at_release := rig_pitch(&rig)
	rig_up(&rig, 1, press.x, press.y - 60.0)
	rig_settle(&rig)
	testing.expectf(t, rig_pitch(&rig) > pitch_at_release + 5.0, "glided: %v -> %v", pitch_at_release, rig_pitch(&rig))
	testing.expectf(t, distance(rig_project(&rig, ground), press) < 1e-4, "%v", rig_project(&rig, ground))
}

@(test)
gestures__recognizer__recognizer_test__pan_and_drag__deferred_drag_holds_pan_until_decided_then_catches_up_and_glides :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	options := GESTURE_OPTIONS_DEFAULT

	// Reference: an immediate Pan drag with the exact same moves.
	immediate := rig_with(&options)
	defer rig_destroy(&immediate)
	rig_down_action(&immediate, 1, .Touch, 200.0, 200.0, .Pan, pointer_flags_for_kind(.Touch))
	// Each step's time, x and y.
	steps := [?][3]f64{{1016.0, 215.0, 200.0}, {1032.0, 240.0, 200.0}, {1048.0, 275.0, 200.0}, {1064.0, 315.0, 200.0}}
	for step in steps {
		immediate.now = step[0]
		rig_to(&immediate, 1, step[1], step[2])
	}
	immediate.now = 1072.0
	rig_up(&immediate, 1, 315.0, 200.0)
	rig_settle(&immediate)

	// Deferred drag: holds pan across slop and two moves, decides Pan at t=1052, then continues.
	deferred := rig_with(&options)
	defer rig_destroy(&deferred)
	initial := rig_center(&deferred)
	rig_down_action(&deferred, 1, .Touch, 200.0, 200.0, .Defer, pointer_flags_for_kind(.Touch))
	deferred.now = 1016.0
	testing.expect(
		t,
		gesture_recognizer_handle(
			&deferred.input,
			Input_Pointer_Move{id = 1, position = p(215.0, 200.0)},
			deferred.now,
		),
	)
	expect_events(
		t,
		&deferred,
		{Gesture_Event_Drag_Pending{id = 1, origin = p(200.0, 200.0), position = p(215.0, 200.0)}},
	)
	testing.expect_value(t, rig_center(&deferred), initial)
	testing.expect_value(t, gesture_recognizer_next_tick(&deferred.input), nil)

	// Moves while pending still hold the camera and do not re-emit Drag_Pending.
	deferred.now = 1032.0
	testing.expect(
		t,
		gesture_recognizer_handle(
			&deferred.input,
			Input_Pointer_Move{id = 1, position = p(240.0, 200.0)},
			deferred.now,
		),
	)
	deferred.now = 1048.0
	testing.expect(
		t,
		gesture_recognizer_handle(
			&deferred.input,
			Input_Pointer_Move{id = 1, position = p(275.0, 200.0)},
			deferred.now,
		),
	)
	testing.expect_value(t, rig_center(&deferred), initial)
	expect_events(t, &deferred, {})

	// Decision catches up from origin and keeps the buffered velocity samples.
	deferred.now = 1052.0
	testing.expect(
		t,
		gesture_recognizer_handle(&deferred.input, Input_Drag_Decision{id = 1, drag_action = .Pan}, deferred.now),
	)
	testing.expect(t, rig_center(&deferred).lon < initial.lon)

	deferred.now = 1064.0
	rig_to(&deferred, 1, 315.0, 200.0)
	deferred.now = 1072.0
	rig_up(&deferred, 1, 315.0, 200.0)
	rig_settle(&deferred)

	testkit.expect_abs_diff_eq(t, rig_center(&deferred).lon, rig_center(&immediate).lon, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, rig_center(&deferred).lat, rig_center(&immediate).lat, epsilon = 1e-6)
}

@(test)
gestures__recognizer__recognizer_test__pan_and_drag__deferred_drag_resolved_to_none_holds_camera_and_fires_even_with_pan_disabled :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	for enabled in ([3][2]bool{{true, true}, {false, true}, {true, false}}) {
		axes_pan, drag_pan := enabled[0], enabled[1]
		options := GESTURE_OPTIONS_DEFAULT
		options.axes.pan = axes_pan
		options.gestures.drag.pan = drag_pan
		rig := rig_with(&options)
		defer rig_destroy(&rig)
		initial := rig_center(&rig)

		flags := pointer_flags_for_kind(.Touch)
		rig_down_action(&rig, 1, .Touch, 300.0, 300.0, .Defer, flags)
		rig.now += 16.0
		rig_to(&rig, 1, 320.0, 300.0)
		expect_events(
			t,
			&rig,
			{Gesture_Event_Drag_Pending{id = 1, origin = p(300.0, 300.0), position = p(320.0, 300.0)}},
			fmt.tprintf("axes_pan=%v, drag_pan=%v", axes_pan, drag_pan),
		)
		testing.expect(
			t,
			gesture_recognizer_handle(&rig.input, Input_Drag_Decision{id = 1, drag_action = .None}, rig.now),
		)
		rig.now += 16.0
		rig_to(&rig, 1, 420.0, 300.0)
		testing.expect_value(t, rig_center(&rig), initial)

		// A second finger with allow_pinch still pinches after Drag_Action.None.
		zoom_before := rig_zoom(&rig)
		rig_down_action(&rig, 2, .Touch, 520.0, 300.0, .Defer, flags)
		for i in 1 ..= 6 {
			rig.now += 16.0
			spread := 50.0 + 15.0 * f64(i)
			rig_to(&rig, 1, 470.0 - spread, 300.0)
			rig_to(&rig, 2, 470.0 + spread, 300.0)
		}
		testing.expectf(t, rig_zoom(&rig) > zoom_before + 0.3, "zoom=%v", rig_zoom(&rig))
		rig_up(&rig, 1, 330.0, 300.0)
		rig_up(&rig, 2, 610.0, 300.0)
	}
}

@(test)
gestures__recognizer__recognizer_test__pan_and_drag__deferred_drag_supports_rotate_box_zoom_and_held_modes :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// Resolving to Rotate catches up bearing and pitch from origin.
	{
		rig := rig_make()
		defer rig_destroy(&rig)
		bearing_before := rig_bearing(&rig)
		rig_down_action(&rig, 1, .Mouse, 200.0, 200.0, .Defer, Pointer_Flags{})
		rig.now += 16.0
		rig_to(&rig, 1, 240.0, 200.0)
		expect_events(
			t,
			&rig,
			{Gesture_Event_Drag_Pending{id = 1, origin = p(200.0, 200.0), position = p(240.0, 200.0)}},
		)
		testkit.expect_abs_diff_eq(t, rig_bearing(&rig), bearing_before, epsilon = 1e-9)
		testing.expect(
			t,
			gesture_recognizer_handle(&rig.input, Input_Drag_Decision{id = 1, drag_action = .Rotate}, rig.now),
		)
		testing.expectf(t, abs(rig_bearing(&rig)) > 10.0, "bearing=%v", rig_bearing(&rig))
		rig.now += 500.0
		rig_up(&rig, 1, 240.0, 200.0)
	}

	// Resolving to Box_Zoom activates the box from origin to current position and zooms on lift.
	{
		rig := rig_make()
		defer rig_destroy(&rig)
		zoom_before := rig_zoom(&rig)
		rig_down_action(&rig, 1, .Mouse, 200.0, 200.0, .Defer, Pointer_Flags{})
		rig.now += 16.0
		rig_to(&rig, 1, 300.0, 280.0)
		expect_box(t, &rig, nil)
		testing.expect(
			t,
			gesture_recognizer_handle(&rig.input, Input_Drag_Decision{id = 1, drag_action = .Box_Zoom}, rig.now),
		)
		expect_box(t, &rig, [2]Screen_Coordinate{{200.0, 200.0}, {300.0, 280.0}})
		rig_up(&rig, 1, 300.0, 280.0)
		rig_settle(&rig)
		testing.expectf(t, rig_zoom(&rig) > zoom_before + 1.0, "zoom=%v", rig_zoom(&rig))
	}

	// Held Modes do not bypass Defer before asking, and apply once resolved to Pan.
	{
		rig := rig_make()
		defer rig_destroy(&rig)
		gesture_recognizer_handle(&rig.input, ROTATE, rig.now)
		rig_down_action(&rig, 1, .Mouse, 200.0, 200.0, .Defer, Pointer_Flags{})
		rig.now += 16.0
		rig_to(&rig, 1, 260.0, 200.0)
		expect_events(
			t,
			&rig,
			{Gesture_Event_Drag_Pending{id = 1, origin = p(200.0, 200.0), position = p(260.0, 200.0)}},
		)
		testkit.expect_abs_diff_eq(t, rig_bearing(&rig), 0.0, epsilon = 1e-9)
		testing.expect(
			t,
			gesture_recognizer_handle(&rig.input, Input_Drag_Decision{id = 1, drag_action = .Pan}, rig.now),
		)
		testing.expectf(t, abs(rig_bearing(&rig)) > 10.0, "bearing=%v", rig_bearing(&rig))
	}
}

@(test)
gestures__recognizer__recognizer_test__pan_and_drag__deferred_drag_can_resolve_before_slop_without_emitting_pending__case_1_pan :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	deferred_drag_can_resolve_before_slop_without_emitting_pending(t, .Pan, true)
}

@(test)
gestures__recognizer__recognizer_test__pan_and_drag__deferred_drag_can_resolve_before_slop_without_emitting_pending__case_2_no_drag :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	deferred_drag_can_resolve_before_slop_without_emitting_pending(t, .None, false)
}

deferred_drag_can_resolve_before_slop_without_emitting_pending :: proc(
	t: ^testing.T,
	decision: Drag_Action,
	should_move: bool,
) {
	rig := rig_make()
	defer rig_destroy(&rig)
	initial := rig_center(&rig)
	rig_down_action(&rig, 1, .Touch, 200.0, 200.0, .Defer, pointer_flags_for_kind(.Touch))
	testing.expect(
		t,
		gesture_recognizer_handle(&rig.input, Input_Drag_Decision{id = 1, drag_action = decision}, rig.now),
	)
	// Duplicate decision after already resolved is ignored.
	testing.expect(
		t,
		!gesture_recognizer_handle(&rig.input, Input_Drag_Decision{id = 1, drag_action = .None}, rig.now),
	)
	rig.now += 16.0
	rig_to(&rig, 1, 240.0, 200.0)
	expect_events(t, &rig, {})
	testing.expectf(t, (rig_center(&rig) != initial) == should_move, "decision=%v", decision)
	rig_up(&rig, 1, 240.0, 200.0)
}

// A pointer drags once it is farther than its slop from where it
// went down, not at it.
@(test)
port__gestures__recognizer__a_drag_starts_past_the_slop :: proc(t: ^testing.T) {
	testkit.begin(t)
	slop := GESTURE_OPTIONS_DEFAULT.metrics.pointer_slop
	rig := rig_make()
	defer rig_destroy(&rig)
	start := rig_center(&rig)
	rig_down(&rig, 1, .Mouse, 200.0, 300.0)
	rig.now += 16.0
	rig_to(&rig, 1, 200.0 + slop, 300.0)
	testing.expect_value(t, rig_center(&rig), start)
	rig.now += 16.0
	rig_to(&rig, 1, 200.0 + slop + 0.25, 300.0)
	testing.expect(t, rig_center(&rig) != start)
}
