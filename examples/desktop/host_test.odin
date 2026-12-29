#+test
#+private file
package mln_examples_desktop

// The window of these tests is closed: its scale factor and size are zero, so
// only what doesn't ask it for either is checked.

import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// An app whose window is open at a pixel ratio of 2, and whose controls take
// the points around (20, 20). Free it with `host_destroy`.
host_open :: proc() -> Host {
	context.allocator = support.process_allocator()
	ui := ui_context_create()
	for _ in 0 ..< 2 {
		ui_context_begin_pass(ui, raw_input_default())
		area := area_begin(ui, area_anchored(ui, "target", .Left_Top, {10.0, 10.0}, .Foreground))
		_, _ = ui_allocate_exact_size(area, {50.0, 20.0}, .Click)
		area_end(area)
		output := ui_context_end_pass(ui)
		full_output_destroy(&output)
	}
	open := Open {
		window      = support.arc_create(Window{}, window_destroy, context.allocator),
		inbox       = inbox_create(),
		pixel_ratio = 2.0,
	}
	open.controls_input.ui = ui
	open.controls_input.input = raw_input_default()
	open.touches.items = make([dynamic]u32)
	return {open = open}
}

// Sends `event` to `host`, and returns the messages that the render thread
// gets of it but the controls' input, in temp memory.
sent :: proc(host: ^Host, event: Window_Event) -> []Message {
	host_window_event(host, event)
	taken := inbox_take(host.open.?.inbox)
	defer delete(taken)
	messages := make([dynamic]Message, context.temp_allocator)
	for &message in taken {
		if _, ok := message.(Message_Ui); ok {
			message_destroy(&message)
		} else {
			append(&messages, message)
		}
	}
	return messages[:]
}

// The only message of `event`, which is an input of the map.
sent_input :: proc(t: ^testing.T, host: ^Host, event: Window_Event, loc := #caller_location) -> mln_engine.Input {
	messages := sent(host, event)
	if len(messages) == 1 {
		if message, ok := messages[0].(Message_Input); ok {
			return message.input
		}
	}
	testing.expectf(t, false, "not one input: %v", messages, loc = loc)
	return mln_engine.Input_Delta_Cancel{}
}

expect_none :: proc(t: ^testing.T, host: ^Host, event: Window_Event, loc := #caller_location) {
	messages := sent(host, event)
	testing.expectf(t, len(messages) == 0, "not the map's: %v", messages, loc = loc)
}

moved :: proc(x, y: f64) -> Window_Event {
	return Window_Event_Cursor_Moved{{x, y}}
}

button :: proc(state: Element_State, button: Mouse_Button) -> Window_Event {
	return Window_Event_Mouse_Input{state, button}
}

touched :: proc(id: u64, phase: Touch_Phase, x, y: f64) -> Window_Event {
	return Touch{phase = phase, location = {x, y}, id = id}
}

@(test)
port__host__sizes_round_to_the_nearest_pixel :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, physical_size_to_logical({1025, 1027}, 2.0), Logical_Size(u32){513, 514})
	testing.expect_value(t, physical_size_to_logical({1000, 0}, 1.5), Logical_Size(u32){667, 0})
	testing.expect_value(t, logical_size_to_physical({800.0, 600.2}, 1.25), Physical_Size{1000, 750})
	testing.expect_value(t, logical_size_to_physical({-1.0, 1e12}, 1.0), Physical_Size{0, max(u32)})
}

@(test)
port__host__an_inbox_keeps_messages_in_order_until_they_are_taken :: proc(t: ^testing.T) {
	testkit.begin(t)
	inbox := inbox_create()
	defer support.arc_release(inbox)
	testing.expect(t, inbox_is_empty(inbox))
	inbox_send(inbox, Message_Focused{true})
	inbox_send(inbox, Message_Close{})
	testing.expect(t, !inbox_is_empty(inbox))
	messages := inbox_take(inbox)
	defer delete(messages)
	testing.expect(t, inbox_is_empty(inbox))
	if testing.expect_value(t, len(messages), 2) {
		testing.expect_value(t, messages[0].(Message_Focused), Message_Focused{true})
		_, closes := messages[1].(Message_Close)
		testing.expect(t, closes)
	}
	// Its last owner frees what nobody took.
	inbox_send(inbox, Message_Fetch_Result{1, {value = support_text("body"), err = support_text("why")}})
}

support_text :: proc(text: string) -> string {
	bytes := make([]u8, len(text), support.process_allocator())
	copy(bytes, text)
	return string(bytes)
}

@(test)
port__host__one_wake_ends_one_wait :: proc(t: ^testing.T) {
	testkit.begin(t)
	inbox := inbox_create(support.process_allocator())
	defer support.arc_release(inbox)
	past := Maybe(time.Tick)(mln_style.clock_now(nil))
	inbox_wake(inbox)
	inbox_wait(inbox, nil)
	testing.expect(t, !inbox.state.woken, "the wait took the wake")
	inbox_wait(inbox, past)

	testing.expect(t, !inbox_take_refresh(inbox))
	inbox_wake_for_refresh(inbox)
	inbox_wait(inbox, nil)
	testing.expect(t, inbox_take_refresh(inbox))
	testing.expect(t, !inbox_take_refresh(inbox), "a refresh is taken once")

	// A message wakes a thread that sleeps, or ends its next wait.
	Waiter :: struct {
		inbox: ^Inbox,
		done:  sync.Sema,
	}
	waiter := Waiter {
		inbox = inbox,
	}
	thread_ := thread.create_and_start_with_poly_data(&waiter, proc(waiter: ^Waiter) {
		inbox_wait(waiter.inbox, nil)
		sync.sema_post(&waiter.done)
	})
	inbox_send(inbox, Message_Close{})
	sync.sema_wait(&waiter.done)
	thread.join(thread_)
	thread.destroy(thread_)
	testing.expect(t, !inbox_is_empty(inbox), "a wait takes no message")
}

@(test)
port__host__the_mouse_drags_the_map_but_not_through_the_controls :: proc(t: ^testing.T) {
	testkit.begin(t)
	host := host_open()
	defer host_destroy(&host)
	open := &host.open.?

	move := sent_input(t, &host, moved(400.0, 300.0)).(mln_engine.Input_Pointer_Move)
	testing.expect_value(t, move, mln_engine.Input_Pointer_Move{id = 0, position = {200.0, 150.0}})
	down := sent_input(t, &host, button(.Pressed, .Right)).(mln_engine.Input_Pointer_Down)
	testing.expect_value(t, down.id, 0)
	testing.expect_value(t, down.kind, mln_engine.Pointer_Kind.Mouse)
	testing.expect_value(t, down.position, mln_engine.Screen_Coordinate{200.0, 150.0})
	testing.expect_value(t, down.drag_action, mln_engine.Drag_Action.Rotate)
	testing.expect_value(t, down.flags, mln_engine.Pointer_Flags{})
	// What the other buttons do is nothing to the map, and the left one was
	// not down.
	expect_none(t, &host, button(.Pressed, .Middle))
	expect_none(t, &host, button(.Released, .Left))
	up := sent_input(t, &host, button(.Released, .Right)).(mln_engine.Input_Pointer_Up)
	testing.expect_value(t, up, mln_engine.Input_Pointer_Up{id = 0, position = {200.0, 150.0}})
	expect_none(t, &host, button(.Released, .Right))

	// A press on the controls is theirs, but a drag may end there.
	open.cursor_points = {20.0, 20.0}
	expect_none(t, &host, button(.Pressed, .Left))
	expect_none(t, &host, button(.Released, .Left))
	open.cursor_points = {500.0, 500.0}
	down = sent_input(t, &host, button(.Pressed, .Left)).(mln_engine.Input_Pointer_Down)
	testing.expect_value(t, down.drag_action, mln_engine.Drag_Action.Pan)
	open.cursor_points = {20.0, 20.0}
	_ = sent_input(t, &host, button(.Released, .Left)).(mln_engine.Input_Pointer_Up)
}

@(test)
port__host__the_wheel_zooms_by_detents_or_pixels :: proc(t: ^testing.T) {
	testkit.begin(t)
	host := host_open()
	defer host_destroy(&host)
	open := &host.open.?
	open.cursor = {30.0, 40.0}
	open.cursor_points = {500.0, 500.0}
	wheel :: proc(t: ^testing.T, host: ^Host, delta: Mouse_Scroll_Delta) -> Message_Wheel {
		messages := sent(host, Window_Event_Mouse_Wheel{delta = delta})
		if !testing.expect_value(t, len(messages), 1) {
			return {}
		}
		return messages[0].(Message_Wheel)
	}
	detents := wheel(t, &host, Mouse_Scroll_Delta_Line_Delta{5.0, -1.0})
	testing.expect(t, detents.discrete)
	testing.expect_value(t, detents.zoom, -1.0 / 3.0)
	testing.expect_value(t, detents.anchor, mln_engine.Screen_Coordinate{30.0, 40.0})
	pixels := wheel(t, &host, Mouse_Scroll_Delta_Pixel_Delta{5.0, 60.0})
	testing.expect(t, !pixels.discrete)
	testing.expect_value(t, pixels.zoom, 0.1)
	expect_none(t, &host, Window_Event_Mouse_Wheel{delta = Mouse_Scroll_Delta_Line_Delta{1.0, 0.0}})
	open.cursor_points = {20.0, 20.0}
	expect_none(t, &host, Window_Event_Mouse_Wheel{delta = Mouse_Scroll_Delta_Line_Delta{0.0, 1.0}})
}

@(test)
port__host__a_touch_is_a_pointer_of_its_own :: proc(t: ^testing.T) {
	testkit.begin(t)
	host := host_open()
	defer host_destroy(&host)
	// The mouse is pointer 0, and a touch's id folds into the rest.
	for pair in ([][2]u64{{0, 1}, {u64(max(u32)) - 1, u64(max(u32))}, {u64(max(u32)), 1}, {u64(max(u32)) + 5, 6}}) {
		id := u32(pair[1])
		down := sent_input(t, &host, touched(pair[0], .Started, 400.0, 300.0)).(mln_engine.Input_Pointer_Down)
		testing.expect_value(t, down.id, id)
		testing.expect_value(t, down.kind, mln_engine.Pointer_Kind.Touch)
		testing.expect_value(t, down.position, mln_engine.Screen_Coordinate{200.0, 150.0})
		testing.expect_value(t, down.drag_action, mln_engine.Drag_Action.Pan)
		testing.expect_value(t, down.flags, mln_engine.pointer_flags_for_kind(.Touch))
		move := sent_input(t, &host, touched(pair[0], .Moved, 402.0, 300.0)).(mln_engine.Input_Pointer_Move)
		testing.expect_value(t, move, mln_engine.Input_Pointer_Move{id = id, position = {201.0, 150.0}})
		up := sent_input(t, &host, touched(pair[0], .Ended, 404.0, 300.0)).(mln_engine.Input_Pointer_Up)
		testing.expect_value(t, up, mln_engine.Input_Pointer_Up{id = id, position = {202.0, 150.0}})
		expect_none(t, &host, touched(pair[0], .Moved, 402.0, 300.0))
		expect_none(t, &host, touched(pair[0], .Ended, 402.0, 300.0))
	}
	_ = sent_input(t, &host, touched(8, .Started, 0.0, 0.0))
	cancel := sent_input(t, &host, touched(8, .Cancelled, 0.0, 0.0)).(mln_engine.Input_Pointer_Cancel)
	testing.expect_value(t, cancel.id, 9)
	expect_none(t, &host, touched(8, .Cancelled, 0.0, 0.0))
}

@(test)
port__host__keys_go_to_the_map_with_what_is_held :: proc(t: ^testing.T) {
	testkit.begin(t)
	host := host_open()
	defer host_destroy(&host)
	key :: proc(code: Maybe(Key_Code), state: Element_State, is_synthetic := false) -> Window_Event {
		return Window_Event_Keyboard_Input {
			event = {physical_key = code, state = state, repeat = true},
			is_synthetic = is_synthetic,
		}
	}
	modes := sent_input(t, &host, Window_Event_Modifiers_Changed{.Control}).(mln_engine.Modes)
	testing.expect_value(t, modes, mln_engine.Modes{rotate = true})
	modes = sent_input(t, &host, Window_Event_Modifiers_Changed{.Shift, .Super}).(mln_engine.Modes)
	testing.expect_value(t, modes, mln_engine.Modes{box_zoom = true, zoom_out = true})
	messages := sent(&host, key(.Arrow_Left, .Pressed))
	if testing.expect_value(t, len(messages), 1) {
		message := messages[0].(Message_Key)
		testing.expect_value(t, message.code, Key_Code.Arrow_Left)
		testing.expect(t, message.pressed)
		testing.expect(t, message.repeat)
		testing.expect_value(t, message.modifiers, Modifiers_State{.Shift, .Super})
	}
	messages = sent(&host, key(.Key_L, .Released))
	if testing.expect_value(t, len(messages), 1) {
		testing.expect(t, !messages[0].(Message_Key).pressed)
	}
	// The controls take Tab, and a made-up key is nobody's.
	expect_none(t, &host, key(.Tab, .Pressed))
	expect_none(t, &host, key(.Key_L, .Pressed, true))
	expect_none(t, &host, key(nil, .Pressed))
}

@(test)
port__host__losing_the_focus_cancels_what_was_down :: proc(t: ^testing.T) {
	testkit.begin(t)
	host := host_open()
	defer host_destroy(&host)
	expect_messages :: proc(t: ^testing.T, messages: []Message, inputs: []mln_engine.Input, loc := #caller_location) {
		if !testing.expect_value(t, len(messages), len(inputs) + 1, loc) {
			return
		}
		for input, i in inputs {
			testing.expect_value(t, messages[i].(Message_Input).input, input, loc)
		}
		testing.expect_value(t, messages[len(inputs)].(Message_Focused), Message_Focused{false}, loc)
	}
	Cancel :: mln_engine.Input_Pointer_Cancel
	_ = sent(&host, button(.Pressed, .Left))
	_ = sent(&host, touched(6, .Started, 0.0, 0.0))
	_ = sent(&host, touched(2, .Started, 0.0, 0.0))
	_ = sent(&host, Window_Event_Modifiers_Changed{.Control})
	expect_messages(
		t,
		sent(&host, Window_Event_Focused(false)),
		{Cancel{id = 0}, Cancel{id = 3}, Cancel{id = 7}, mln_engine.Modes{}},
	)
	open := &host.open.?
	testing.expect_value(t, open.modifiers, Modifiers_State{})
	expect_none(t, &host, button(.Released, .Left))
	expect_none(t, &host, touched(2, .Ended, 0.0, 0.0))
	expect_messages(t, sent(&host, Window_Event_Focused(false)), {mln_engine.Modes{}})
}

@(test)
port__host__the_trackpads_two_streams_are_one_pinch :: proc(t: ^testing.T) {
	testkit.begin(t)
	host := host_open()
	defer host_destroy(&host)
	open := &host.open.?
	open.cursor = {30.0, 40.0}
	open.cursor_points = {500.0, 500.0}
	pinch :: proc(phase: Touch_Phase, delta := 0.0) -> Window_Event {
		return Window_Event_Pinch_Gesture{delta = delta, phase = phase}
	}
	rotation :: proc(phase: Touch_Phase, delta := f32(0.0)) -> Window_Event {
		return Window_Event_Rotation_Gesture{delta = delta, phase = phase}
	}
	LN_2 :: 0.693147180559945309417232121458176568

	expect_none(t, &host, pinch(.Moved, LN_2))
	delta := sent_input(t, &host, pinch(.Started)).(mln_engine.Input_Delta)
	testing.expect_value(t, delta, mln_engine.Input_Delta{anchor = mln_engine.Screen_Coordinate{30.0, 40.0}})
	delta = sent_input(t, &host, pinch(.Moved, LN_2)).(mln_engine.Input_Delta)
	testkit.expect_abs_diff_eq(t, delta.zoom, 1.0, epsilon = 1e-12)
	testing.expect_value(t, delta.bearing, 0.0)
	// A stream that joins over the controls is still the map's.
	open.cursor_points = {20.0, 20.0}
	_ = sent_input(t, &host, rotation(.Started)).(mln_engine.Input_Delta)
	delta = sent_input(t, &host, rotation(.Moved, 12.5)).(mln_engine.Input_Delta)
	// The fingers turned counterclockwise, which turns the map's bearing the
	// other way.
	testing.expect_value(t, delta.zoom, 0.0)
	testing.expect_value(t, delta.bearing, 12.5)
	expect_none(t, &host, pinch(.Ended))
	_ = sent_input(t, &host, rotation(.Cancelled)).(mln_engine.Input_Delta_Cancel)
	expect_none(t, &host, rotation(.Ended))

	// One that begins over the controls isn't.
	expect_none(t, &host, pinch(.Started))
	expect_none(t, &host, pinch(.Moved, LN_2))
	expect_none(t, &host, pinch(.Ended))
	open.cursor_points = {500.0, 500.0}
	_ = sent_input(t, &host, rotation(.Started)).(mln_engine.Input_Delta)
	_ = sent_input(t, &host, rotation(.Ended)).(mln_engine.Input_Delta_End)
}

@(test)
port__host__the_controls_get_what_is_typed :: proc(t: ^testing.T) {
	testkit.begin(t)
	host := host_open()
	defer host_destroy(&host)
	open := &host.open.?
	// The controls' events of a key that types `text`.
	typed :: proc(
		host: ^Host,
		code: Key_Code,
		logical_key, text: string,
		state := Element_State.Pressed,
	) -> Raw_Input {
		host_window_event(
			host,
			Window_Event_Keyboard_Input {
				event = {
					physical_key = code,
					logical_key = support_text(logical_key),
					text = support_text(text),
					state = state,
				},
			},
		)
		messages := inbox_take(host.open.?.inbox)
		defer delete(messages)
		input: Raw_Input
		for &message in messages {
			if ui, ok := message.(Message_Ui); ok {
				input = Raw_Input(ui)
			} else {
				message_destroy(&message)
			}
		}
		return input
	}
	{
		// `A` on a French keyboard is where `Q` is elsewhere.
		input := typed(&host, .Key_Q, "a", "a")
		defer raw_input_destroy(&input)
		if testing.expect_value(t, len(input.events), 2) {
			testing.expect_value(t, input.events[0].(Event_Key), Event_Key{key = .A, pressed = true})
			testing.expect_value(t, string(input.events[1].(Event_Text)), "a")
		}
	}
	{
		// A layout without Latin letters has the key where they are.
		input := typed(&host, .Key_A, "ф", "ф")
		defer raw_input_destroy(&input)
		if testing.expect_value(t, len(input.events), 2) {
			testing.expect_value(t, input.events[0].(Event_Key), Event_Key{key = .A, pressed = true})
			testing.expect_value(t, string(input.events[1].(Event_Text)), "ф")
		}
	}
	{
		// Delete types a character that AppKit has for it, which is no text.
		input := typed(&host, .Delete, "", "\uf728")
		defer raw_input_destroy(&input)
		if testing.expect_value(t, len(input.events), 1) {
			testing.expect_value(t, input.events[0].(Event_Key), Event_Key{key = .Delete, pressed = true})
		}
	}
	{
		// The keys that move among the controls. Shift and Tab type a control
		// character.
		Case :: struct {
			code: Key_Code,
			text: string,
			key:  Key,
		}
		cases := []Case {
			{.Tab, "\u0019", .Tab},
			{.Arrow_Up, "", .Arrow_Up},
			{.Arrow_Down, "", .Arrow_Down},
			{.Numpad_Enter, "\r", .Enter},
		}
		for c in cases {
			input := typed(&host, c.code, "", c.text)
			defer raw_input_destroy(&input)
			if testing.expect_value(t, len(input.events), 1) {
				testing.expect_value(t, input.events[0].(Event_Key), Event_Key{key = c.key, pressed = true})
			}
		}
		input := typed(&host, .Space, "", " ")
		defer raw_input_destroy(&input)
		if testing.expect_value(t, len(input.events), 2) {
			testing.expect_value(t, input.events[0].(Event_Key), Event_Key{key = .Space, pressed = true})
			testing.expect_value(t, string(input.events[1].(Event_Text)), " ")
		}
	}
	{
		input := typed(&host, .Digit1, "1", "", .Released)
		defer raw_input_destroy(&input)
		testing.expect_value(t, len(input.events), 0)
	}
	COMMAND :: Modifiers_State_Flag.Super when ODIN_OS == .Darwin else Modifiers_State_Flag.Control
	_ = sent(&host, Window_Event_Modifiers_Changed{COMMAND, .Shift})
	{
		// Another shortcut.
		input := typed(&host, .Key_C, "C", "C")
		defer raw_input_destroy(&input)
		testing.expect_value(t, len(input.events), 0)
	}
	_ = sent(&host, Window_Event_Modifiers_Changed{COMMAND})
	{
		input := typed(&host, .Key_C, "c", "", .Released)
		defer raw_input_destroy(&input)
		testing.expect_value(t, len(input.events), 0)
	}
	{
		input := typed(&host, .Key_C, "c", "c")
		defer raw_input_destroy(&input)
		if testing.expect_value(t, len(input.events), 1) {
			_, copies := input.events[0].(Event_Copy)
			testing.expect(t, copies)
		}
	}
	{
		input := typed(&host, .Key_X, "x", "x")
		defer raw_input_destroy(&input)
		if testing.expect_value(t, len(input.events), 1) {
			_, cuts := input.events[0].(Event_Cut)
			testing.expect(t, cuts)
		}
	}
	{
		// A shortcut types nothing.
		input := typed(&host, .Key_A, "a", "a")
		defer raw_input_destroy(&input)
		if testing.expect_value(t, len(input.events), 1) {
			testing.expect_value(t, input.events[0].(Event_Key).key, Key.A)
		}
	}
	testing.expect_value(t, open.pixel_ratio, 2.0)
}
