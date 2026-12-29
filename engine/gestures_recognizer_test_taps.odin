#+test
#+private file
package mln_engine

import "core:slice"
import "core:testing"
import "core:time"
import "mln:support/testkit"

// Takes the events and frees their list.
expect_events :: proc(t: ^testing.T, rig: ^Rig, expected: []Gesture_Event, loc := #caller_location) {
	events := gesture_recognizer_take_events(&rig.input)
	defer delete(events)
	testing.expectf(t, slice.equal(events[:], expected), "expected %v, got %v", expected, events, loc = loc)
}

discard_events :: proc(rig: ^Rig) {
	delete(gesture_recognizer_take_events(&rig.input))
}

@(test)
gestures__recognizer__recognizer_test__taps__taps_report_and_a_double_tap_zooms_in_around_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	rig_down(&rig, 1, .Mouse, 200.0, 200.0)
	rig_to(&rig, 1, 201.0, 200.0)
	rig_up(&rig, 1, 201.0, 200.0)
	position := p(201.0, 200.0)
	expect_events(t, &rig, {Gesture_Event_Tap{id = 1, position = position}})
	rig.now += 100.0
	ground := rig_unproject(&rig, position)
	rig_down(&rig, 1, .Mouse, 201.0, 200.0)
	rig_up(&rig, 1, 201.0, 200.0)
	double := [?]Gesture_Event {
		Gesture_Event_Tap{id = 1, position = position},
		Gesture_Event_Double_Tap{id = 1, position = position},
	}
	expect_events(t, &rig, double[:])
	rig_settle(&rig)
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), 13.0, epsilon = 1e-9)
	under := rig_project(&rig, ground)
	testing.expectf(t, distance(under, position) < 1e-6, "%v", under)

	// A third tap starts over.
	rig.now += 100.0
	rig_down(&rig, 1, .Mouse, 201.0, 200.0)
	rig_up(&rig, 1, 201.0, 200.0)
	expect_events(t, &rig, {Gesture_Event_Tap{id = 1, position = position}})
}

@(test)
gestures__recognizer__recognizer_test__taps__the_zoom_out_mode_turns_a_double_tap_out :: proc(t: ^testing.T) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	rig_send(&rig, Modes{zoom_out = true})
	for _ in 0 ..< 2 {
		rig_down(&rig, 1, .Mouse, 200.0, 200.0)
		rig_up(&rig, 1, 200.0, 200.0)
		rig.now += 100.0
	}
	rig_settle(&rig)
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), 11.0, epsilon = 1e-9)
}

@(test)
gestures__recognizer__recognizer_test__taps__a_press_held_still_is_a_long_press_and_no_tap :: proc(t: ^testing.T) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	rig_down(&rig, 1, .Touch, 200.0, 200.0)
	next := gesture_recognizer_next_tick(&rig.input)
	testing.expectf(t, next == Next_Tick(rig.now + 500.0), "the press is timed: %v", next)
	// Frames time the press: 32 × 16 ms passes 500 ms.
	for _ in 0 ..< 32 {
		rig_frame(&rig)
	}
	position := p(200.0, 200.0)
	expect_events(t, &rig, {Gesture_Event_Long_Press{id = 1, position = position}})
	testing.expect_value(t, gesture_recognizer_next_tick(&rig.input), nil)
	rig_up(&rig, 1, 200.0, 200.0)
	// Its lift is no tap, and starts no double tap.
	rig.now += 100.0
	rig_down(&rig, 1, .Touch, 200.0, 200.0)
	rig_up(&rig, 1, 200.0, 200.0)
	expect_events(t, &rig, {Gesture_Event_Tap{id = 1, position = position}})

	// Without frames, a press held that long reports its long press as it
	// lifts, and still no tap.
	rig.now += 1000.0
	gesture_recognizer_tick(&rig.input, rig.now)
	discard_events(&rig)
	rig_down(&rig, 1, .Touch, 200.0, 200.0)
	rig.now += 600.0
	rig_up(&rig, 1, 200.0, 200.0)
	expect_events(t, &rig, {Gesture_Event_Long_Press{id = 1, position = position}})

	// A press that moves past the click tolerance is a drag, not a long press.
	rig.now += 1000.0
	rig_down(&rig, 1, .Touch, 200.0, 200.0)
	rig.now += 16.0
	rig_to(&rig, 1, 220.0, 200.0)
	for _ in 0 ..< 40 {
		rig_frame(&rig)
	}
	rig_up(&rig, 1, 220.0, 200.0)
	expect_events(t, &rig, {})
}

@(test)
gestures__recognizer__recognizer_test__taps__a_double_tap_zooms_in_and_a_two_finger_tap_out_unless_their_zoom_is_0 :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	tap_twice :: proc(rig: ^Rig) {
		rig_down(rig, 1, .Touch, 300.0, 300.0)
		rig_up(rig, 1, 300.0, 300.0)
		rig.now += 150.0
		rig_down(rig, 1, .Touch, 305.0, 302.0)
		rig_up(rig, 1, 305.0, 302.0)
	}
	tap_two :: proc(rig: ^Rig) {
		rig.now += 1000.0
		rig_down(rig, 1, .Touch, 300.0, 300.0)
		rig_down(rig, 2, .Touch, 400.0, 300.0)
		rig.now += 60.0
		rig_up(rig, 1, 300.0, 300.0)
		rig_up(rig, 2, 400.0, 300.0)
	}
	double := Gesture_Event(Gesture_Event_Double_Tap{id = 1, position = p(305.0, 302.0)})
	two_finger := Gesture_Event(Gesture_Event_Two_Finger_Tap{position = p(350.0, 300.0)})
	{
		rig := rig_make()
		defer rig_destroy(&rig)
		tap_twice(&rig)
		events := gesture_recognizer_take_events(&rig.input)
		defer delete(events)
		testing.expectf(t, slice.contains(events[:], double), "%v", events)
		rig_settle(&rig)
		testkit.expect_abs_diff_eq(t, rig_zoom(&rig), 13.0, epsilon = 1e-9)
		tap_two(&rig)
		expect_events(t, &rig, {two_finger})
		rig_settle(&rig)
		testkit.expect_abs_diff_eq(t, rig_zoom(&rig), 12.0, epsilon = 1e-9)
	}

	// Disabled taps still report and leave the zoom to the host.
	options := GESTURE_OPTIONS_DEFAULT
	options.gestures.double_tap.enabled = false
	options.gestures.two_finger_tap.enabled = false
	rig := rig_with(&options)
	defer rig_destroy(&rig)
	tap_twice(&rig)
	tap_two(&rig)
	events := gesture_recognizer_take_events(&rig.input)
	defer delete(events)
	testing.expectf(t, slice.contains(events[:], double), "%v", events)
	testing.expectf(t, slice.contains(events[:], two_finger), "%v", events)
	rig_settle(&rig)
	testing.expect_value(t, rig_zoom(&rig), 12.0)
}

@(test)
gestures__recognizer__recognizer_test__taps__tap_and_drag_zooms_around_the_center :: proc(t: ^testing.T) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	zoom := rig_zoom(&rig)
	center := p(400.0, 300.0)
	ground := rig_unproject(&rig, center)
	tap_drag(&rig, 200.0, 200.0, 128.0, false)
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), zoom + 1.0, epsilon = 1e-9)
	under := rig_project(&rig, ground)
	testing.expectf(t, distance(under, center) < 1e-6, "%v", under)

	// The glide of a release zooms on around the center too.
	tap_drag(&rig, 200.0, 200.0, 128.0, true)
	testing.expectf(t, rig_zoom(&rig) > zoom + 2.0, "%v", rig_zoom(&rig))
	under = rig_project(&rig, ground)
	testing.expectf(t, distance(under, center) < 1e-6, "%v", under)
}

a_second_press_held_still_is_a_long_press_and_no_double_tap :: proc(t: ^testing.T, timed: bool) {
	rig := rig_make()
	defer rig_destroy(&rig)
	rig_down(&rig, 1, .Touch, 300.0, 300.0)
	rig_up(&rig, 1, 300.0, 300.0)
	rig.now += 100.0
	discard_events(&rig)
	rig_down(&rig, 1, .Touch, 300.0, 300.0)
	next := gesture_recognizer_next_tick(&rig.input)
	testing.expectf(t, next == Next_Tick(rig.now + 500.0), "the second press is timed: %v", next)
	if timed {
		for _ in 0 ..< 32 {
			rig_frame(&rig)
		}
	} else {
		rig.now += 600.0
	}
	rig_up(&rig, 1, 300.0, 300.0)
	position := p(300.0, 300.0)
	expect_events(t, &rig, {Gesture_Event_Long_Press{id = 1, position = position}})
	rig_settle(&rig)
	testing.expect_value(t, rig_zoom(&rig), 12.0)
}

@(test)
gestures__recognizer__recognizer_test__taps__a_second_press_held_still_is_a_long_press_and_no_double_tap__case_1_during_frames :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_second_press_held_still_is_a_long_press_and_no_double_tap(t, true)
}

@(test)
gestures__recognizer__recognizer_test__taps__a_second_press_held_still_is_a_long_press_and_no_double_tap__case_2_on_lift_without_frames :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_second_press_held_still_is_a_long_press_and_no_double_tap(t, false)
}

@(test)
gestures__recognizer__recognizer_test__taps__drag_action_none_never_drags_and_cancels_tap_past_slop :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	center := rig_center(&rig)
	// Tap within slop still fires Tap.
	rig_down_action(&rig, 1, .Mouse, 200.0, 200.0, .None, {})
	rig_to(&rig, 1, 201.0, 200.0)
	rig_up(&rig, 1, 201.0, 200.0)
	expect_events(t, &rig, {Gesture_Event_Tap{id = 1, position = p(201.0, 200.0)}})

	// Dragging past slop neither moves the map nor emits a tap.
	rig.now += 1000.0
	gesture_recognizer_tick(&rig.input, rig.now)
	discard_events(&rig)
	rig_down_action(&rig, 1, .Mouse, 200.0, 200.0, .None, {})
	rig_send(&rig, BOX)
	rig.now += 16.0
	rig_to(&rig, 1, 300.0, 200.0)
	testing.expect_value(t, gesture_recognizer_box_zoom(&rig.input), nil)
	rig_up(&rig, 1, 300.0, 200.0)
	rig_settle(&rig)
	expect_events(t, &rig, {})
	testing.expect_value(t, rig_center(&rig), center)
}

double_tap_timing_is_consistent_when_quick_zoom_or_zoom_axis_is_disabled :: proc(
	t: ^testing.T,
	tap_drag_enabled, zoom_enabled: bool,
) {
	options := GESTURE_OPTIONS_DEFAULT
	options.gestures.tap_drag.enabled = tap_drag_enabled
	options.axes.zoom = zoom_enabled
	rig := rig_with(&options)
	defer rig_destroy(&rig)

	rig_down(&rig, 1, .Touch, 200.0, 200.0)
	rig_up(&rig, 1, 200.0, 200.0)
	discard_events(&rig)

	rig.now += 250.0
	rig_down(&rig, 1, .Touch, 200.0, 200.0)
	rig.now += 100.0
	rig_up(&rig, 1, 200.0, 200.0)
	events := gesture_recognizer_take_events(&rig.input)
	defer delete(events)
	double := Gesture_Event(Gesture_Event_Double_Tap{id = 1, position = p(200.0, 200.0)})
	testing.expectf(t, slice.contains(events[:], double), "%v", events)
}

@(test)
gestures__recognizer__recognizer_test__taps__double_tap_timing_is_consistent_when_quick_zoom_or_zoom_axis_is_disabled__case_1_enabled :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	double_tap_timing_is_consistent_when_quick_zoom_or_zoom_axis_is_disabled(t, true, true)
}

@(test)
gestures__recognizer__recognizer_test__taps__double_tap_timing_is_consistent_when_quick_zoom_or_zoom_axis_is_disabled__case_2_tap_drag_disabled :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	double_tap_timing_is_consistent_when_quick_zoom_or_zoom_axis_is_disabled(t, false, true)
}

@(test)
gestures__recognizer__recognizer_test__taps__double_tap_timing_is_consistent_when_quick_zoom_or_zoom_axis_is_disabled__case_3_zoom_axis_disabled :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	double_tap_timing_is_consistent_when_quick_zoom_or_zoom_axis_is_disabled(t, true, false)
}

@(test)
gestures__recognizer__recognizer_test__taps__single_tap_confirms_after_interval_or_cancels_on_double_tap_and_tap_drag :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	pos := p(200.0, 200.0)
	{
		options := GESTURE_OPTIONS_DEFAULT
		options.metrics.double_tap_interval = 300 * time.Millisecond
		rig := rig_with(&options)
		defer rig_destroy(&rig)

		// Lone tap emits Tap immediately, asks for a tick at +300 ms, and confirms Single_Tap then.
		rig_down(&rig, 1, .Touch, pos.x, pos.y)
		rig_up(&rig, 1, pos.x, pos.y)
		expect_events(t, &rig, {Gesture_Event_Tap{id = 1, position = pos}})
		testing.expect_value(t, gesture_recognizer_next_tick(&rig.input), Next_Tick(rig.now + 300.0))
		rig.now += 299.0
		testing.expect_value(t, gesture_recognizer_tick(&rig.input, rig.now), Next_Tick(rig.now + 1.0))
		expect_events(t, &rig, {})
		rig.now += 1.0
		testing.expect_value(t, gesture_recognizer_tick(&rig.input, rig.now), nil)
		expect_events(t, &rig, {Gesture_Event_Single_Tap{id = 1, position = pos}})

		// Double tap suppresses Single_Tap for the first tap.
		rig.now += 500.0
		rig_down(&rig, 1, .Touch, pos.x, pos.y)
		rig_up(&rig, 1, pos.x, pos.y)
		discard_events(&rig)
		rig.now += 150.0
		rig_down(&rig, 1, .Touch, pos.x, pos.y)
		rig_up(&rig, 1, pos.x, pos.y)
		expect_events(
			t,
			&rig,
			{Gesture_Event_Tap{id = 1, position = pos}, Gesture_Event_Double_Tap{id = 1, position = pos}},
		)
		rig.now += 500.0
		gesture_recognizer_tick(&rig.input, rig.now)
		expect_events(t, &rig, {})

		// Tap-drag suppresses Single_Tap for the first tap.
		rig.now += 500.0
		rig_down(&rig, 1, .Touch, pos.x, pos.y)
		rig_up(&rig, 1, pos.x, pos.y)
		discard_events(&rig)
		rig.now += 150.0
		rig_down(&rig, 1, .Touch, pos.x, pos.y)
		rig.now += 16.0
		rig_to(&rig, 1, pos.x, pos.y + 64.0)
		rig_up(&rig, 1, pos.x, pos.y + 64.0)
		rig.now += 500.0
		gesture_recognizer_tick(&rig.input, rig.now)
		expect_events(t, &rig, {})

		// A far-away second press confirms the earlier tap immediately instead of dropping it.
		rig.now += 500.0
		rig_down(&rig, 1, .Touch, pos.x, pos.y)
		rig_up(&rig, 1, pos.x, pos.y)
		discard_events(&rig)
		rig.now += 100.0
		rig_down(&rig, 2, .Touch, 500.0, 500.0)
		expect_events(t, &rig, {Gesture_Event_Single_Tap{id = 1, position = pos}})
		rig_up(&rig, 2, 500.0, 500.0)
	}

	// Zero double_tap_interval confirms Single_Tap immediately on lift with no pending tick.
	zero_interval := GESTURE_OPTIONS_DEFAULT
	zero_interval.metrics.double_tap_interval = 0
	rig := rig_with(&zero_interval)
	defer rig_destroy(&rig)
	rig_down(&rig, 1, .Touch, pos.x, pos.y)
	rig_up(&rig, 1, pos.x, pos.y)
	expect_events(
		t,
		&rig,
		{Gesture_Event_Tap{id = 1, position = pos}, Gesture_Event_Single_Tap{id = 1, position = pos}},
	)
	testing.expect_value(t, gesture_recognizer_next_tick(&rig.input), nil)
}

@(test)
gestures__recognizer__recognizer_test__taps__confirm_tap_ignores_stale_paired_or_already_confirmed_taps :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	pos := p(200.0, 200.0)
	{
		options := GESTURE_OPTIONS_DEFAULT
		options.metrics.double_tap_interval = 300 * time.Millisecond
		rig := rig_with(&options)
		defer rig_destroy(&rig)

		// No pending tap.
		testing.expect(t, !gesture_recognizer_handle(&rig.input, Input_Confirm_Tap{id = 1}, rig.now))
		expect_events(t, &rig, {})

		// Wrong pointer id leaves the pending tap intact.
		rig_down(&rig, 1, .Touch, pos.x, pos.y)
		rig_up(&rig, 1, pos.x, pos.y)
		discard_events(&rig)
		rig.now += 10.0
		testing.expect(t, !gesture_recognizer_handle(&rig.input, Input_Confirm_Tap{id = 99}, rig.now))
		expect_events(t, &rig, {})
		testing.expect(t, gesture_recognizer_next_tick(&rig.input) != nil)

		// Input_Confirm_Tap arriving past confirm_at before tick(now) still confirms once, and
		// a subsequent tick emits nothing.
		rig.now += 350.0
		testing.expect(t, gesture_recognizer_handle(&rig.input, Input_Confirm_Tap{id = 1}, rig.now))
		expect_events(t, &rig, {Gesture_Event_Single_Tap{id = 1, position = pos}})
		testing.expect_value(t, gesture_recognizer_tick(&rig.input, rig.now), nil)
		expect_events(t, &rig, {})

		// Already confirmed via tick.
		rig.now += 500.0
		rig_down(&rig, 2, .Touch, pos.x, pos.y)
		rig_up(&rig, 2, pos.x, pos.y)
		discard_events(&rig)
		rig.now += 300.0
		gesture_recognizer_tick(&rig.input, rig.now)
		expect_events(t, &rig, {Gesture_Event_Single_Tap{id = 2, position = pos}})
		testing.expect(t, !gesture_recognizer_handle(&rig.input, Input_Confirm_Tap{id = 2}, rig.now))
		expect_events(t, &rig, {})

		// Already confirmed via a far-away second press.
		rig.now += 500.0
		rig_down(&rig, 3, .Touch, pos.x, pos.y)
		rig_up(&rig, 3, pos.x, pos.y)
		discard_events(&rig)
		rig.now += 50.0
		rig_down(&rig, 4, .Touch, 500.0, 500.0)
		expect_events(t, &rig, {Gesture_Event_Single_Tap{id = 3, position = pos}})
		testing.expect(t, !gesture_recognizer_handle(&rig.input, Input_Confirm_Tap{id = 3}, rig.now))
		expect_events(t, &rig, {})
		rig_up(&rig, 4, 500.0, 500.0)
		discard_events(&rig)
		rig.now += 500.0
		gesture_recognizer_tick(&rig.input, rig.now)
		discard_events(&rig)

		// Ignored once a pairing second press is already down (confirm_at is nil),
		// leaving both tap-drag and double tap working.
		before_zoom := rig_zoom(&rig)
		rig_down(&rig, 5, .Touch, pos.x, pos.y)
		rig_up(&rig, 5, pos.x, pos.y)
		discard_events(&rig)
		rig.now += 50.0
		rig_down(&rig, 6, .Touch, pos.x, pos.y)
		rig.now += 10.0
		testing.expect(t, !gesture_recognizer_handle(&rig.input, Input_Confirm_Tap{id = 5}, rig.now))
		expect_events(t, &rig, {})
		rig_up(&rig, 6, pos.x, pos.y)
		expect_events(
			t,
			&rig,
			{Gesture_Event_Tap{id = 6, position = pos}, Gesture_Event_Double_Tap{id = 6, position = pos}},
		)
		rig_settle(&rig)
		testing.expect(t, rig_zoom(&rig) > before_zoom)

		// Same for a pairing mouse second press (Mode_Press with confirm_at = nil).
		rig.now += 500.0
		rig_down(&rig, 7, .Mouse, pos.x, pos.y)
		rig_up(&rig, 7, pos.x, pos.y)
		discard_events(&rig)
		rig.now += 50.0
		rig_down(&rig, 8, .Mouse, pos.x, pos.y)
		rig.now += 10.0
		testing.expect(t, !gesture_recognizer_handle(&rig.input, Input_Confirm_Tap{id = 7}, rig.now))
		expect_events(t, &rig, {})
		rig_up(&rig, 8, pos.x, pos.y)
		expect_events(
			t,
			&rig,
			{Gesture_Event_Tap{id = 8, position = pos}, Gesture_Event_Double_Tap{id = 8, position = pos}},
		)
	}

	// Zero double_tap_interval confirms immediately on lift; a subsequent Input_Confirm_Tap is ignored.
	zero_interval := GESTURE_OPTIONS_DEFAULT
	zero_interval.metrics.double_tap_interval = 0
	rig := rig_with(&zero_interval)
	defer rig_destroy(&rig)
	rig_down(&rig, 1, .Touch, pos.x, pos.y)
	rig_up(&rig, 1, pos.x, pos.y)
	expect_events(
		t,
		&rig,
		{Gesture_Event_Tap{id = 1, position = pos}, Gesture_Event_Single_Tap{id = 1, position = pos}},
	)
	testing.expect(t, !gesture_recognizer_handle(&rig.input, Input_Confirm_Tap{id = 1}, rig.now))
	expect_events(t, &rig, {})
}
