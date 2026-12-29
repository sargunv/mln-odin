#+build linux
#+test
#+private file
package mln_examples_desktop

import "core:c"
import "core:os"
import "core:testing"
import "core:time"

import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import "mln:sys/platform"
import "mln:sys/x11"
import raw_window_handle "mln:third_party/raw_window_handle"
import "vendor:x11/xlib"

@(test)
port__host_x11__the_keys_are_where_they_are_on_the_keyboard :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		scancode: u32,
		key:      Maybe(Key_Code),
	}
	cases := [?]Case {
		{0, nil},
		{1, .Escape},
		{2, .Digit1},
		{10, .Digit9},
		{11, .Digit0},
		{16, .Key_Q},
		{25, .Key_P},
		{30, .Key_A},
		{38, .Key_L},
		{44, .Key_Z},
		{50, .Key_M},
		{59, .F1},
		{68, .F10},
		{70, nil}, // Scroll Lock
		{71, .Numpad7},
		{73, .Numpad9},
		{77, .Numpad6},
		{79, .Numpad1},
		{81, .Numpad3},
		{88, .F12},
		{105, .Arrow_Left},
		{183, .F13},
		{194, .F24},
		{195, nil},
	}
	for case_ in cases {
		testing.expectf(
			t,
			key_code_from_scancode(case_.scancode) == case_.key,
			"%d is %v, not %v",
			case_.scancode,
			key_code_from_scancode(case_.scancode),
			case_.key,
		)
	}
}

@(test)
port__host_x11__the_scale_factor_is_the_settings_or_the_displays :: proc(t: ^testing.T) {
	testkit.begin(t)
	scale, ok := settings_scale_factor("Xft.antialias:\t1\nXft.dpi:\t144\nXft.rgba:\tnone\n")
	testing.expect(t, ok)
	testing.expect_value(t, scale, 1.5)
	for resources in ([?]string{"", "Xft.antialias:\t1", "Xft.dpi:\tmany", "Xft.dpi:\t0", "Xft.dpi:\t-96"}) {
		_, ok = settings_scale_factor(resources)
		testing.expect(t, !ok, resources)
	}

	// 24" at 1080p, 13.3" at 1080p, 27" at 4K.
	testing.expect_value(t, monitor_scale_factor({1920, 1080}, {531, 299}), 1.0)
	testing.expect_value(t, monitor_scale_factor({1920, 1080}, {294, 165}), 21.0 / 12.0)
	testing.expect_value(t, monitor_scale_factor({3840, 2160}, {597, 336}), 20.0 / 12.0)
	// Sizes that a projector, a television and a virtual machine tell.
	testing.expect_value(t, monitor_scale_factor({1920, 1080}, {0, 0}), 1.0)
	testing.expect_value(t, monitor_scale_factor({1920, 1080}, {1600, 900}), 1.0)
	testing.expect_value(t, monitor_scale_factor({1920, 1080}, {16, 9}), 1.0)
}

// The parts of the XTEST extension, which types and points as a device does.
Xtest_Api :: struct {
	FakeKeyEvent:    proc "c" (display: ^xlib.Display, keycode: c.uint, press: b32, delay: c.ulong) -> c.int,
	FakeButtonEvent: proc "c" (display: ^xlib.Display, button: c.uint, press: b32, delay: c.ulong) -> c.int,
	FakeMotionEvent: proc "c" (display: ^xlib.Display, screen, x, y: c.int, delay: c.ulong) -> c.int,
}

// Runs the event loop's own turns until `inbox` has a message that `matches`,
// which it returns, or 10 seconds passed. It drops the messages before it.
wait_for :: proc(
	t: ^testing.T,
	event_loop: ^Event_Loop,
	host: ^Host,
	matches: proc(message: ^Message) -> bool,
	loc := #caller_location,
) -> (
	found: Message,
	ok: bool,
) {
	deadline := time.tick_add(mln_style.clock_now(nil), 10 * time.Second)
	for time.tick_diff(mln_style.clock_now(nil), deadline) > 0 {
		event_loop_turn(event_loop, host, 100)
		messages := inbox_take(host.open.?.inbox)
		for &message in messages {
			if !ok && matches(&message) {
				found, ok = message, true
				message = Message_Close{}
			}
		}
		support.destroy_list(&messages, message_destroy)
		if ok {
			return
		}
	}
	testing.expect(t, false, "the event comes", loc = loc)
	return
}

@(test)
port__host_x11__a_windows_input_reaches_the_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	display := os.get_env("DISPLAY", context.temp_allocator)
	if !testkit.require_service(t, display != "", "an X server") do return
	xtest: Xtest_Api
	library, _ := platform.library_open("libXtst.so.6")
	if !testkit.require_service(t, library != nil, "libXtst") do return
	defer platform.library_close(library)
	if !testing.expect_value(t, platform.library_table(library, &xtest, "XTest"), "") do return

	event_loop, loop_err := event_loop_make()
	if !testing.expect_value(t, loop_err, nil) do return
	defer event_loop_destroy(&event_loop)
	window, window_err := active_event_loop_create_window(
		&event_loop.window_target,
		{title = "mln-rs", inner_size = {400, 300}, resizable = true},
	)
	if !testing.expect_value(t, window_err, nil) do return
	proxy := event_loop_create_proxy(&event_loop)
	host := host_with_window(window, proxy)
	defer host_destroy(&host)

	// The handles are the window's, on a display of the surfaces' own.
	handle, handle_err := window_window_handle(window)
	testing.expect_value(t, handle_err, raw_window_handle.Handle_Error.None)
	xlib_handle, is_xlib := handle.(raw_window_handle.Xlib_Window_Handle)
	testing.expect(t, is_xlib && xlib_handle.window == c.ulong(window.window))
	surfaces := window_gfx_window(window)
	testing.expect_value(t, surfaces, &window.gfx_window)
	support.arc_release(surfaces.owner)

	api := window.connection.api
	other := api.OpenDisplay(nil)
	if !testing.expect(t, other != nil, "a second client") do return
	defer api.CloseDisplay(other)
	scale := window.scale_factor
	turn :: proc(t: ^testing.T, event_loop: ^Event_Loop, host: ^Host) {
		// Exposed, so it is on the screen.
		_, _ = wait_for(t, event_loop, host, proc(message: ^Message) -> bool {
			_, ok := message.(Message_Ui)
			return ok
		})
	}
	turn(t, &event_loop, &host)
	// Without a window manager, the keys go to the window that the pointer is in.
	point :: proc(xtest: ^Xtest_Api, api: ^x11.Api, display: ^xlib.Display, window: ^Window, x, y: int) {
		xtest.FakeMotionEvent(display, -1, c.int(window.position.x + x), c.int(window.position.y + y), 0)
		api.Flush(display)
	}
	is_move :: proc(message: ^Message) -> bool {
		input := message.(Message_Input) or_return
		_ = input.input.(mln_engine.Input_Pointer_Move) or_return
		return true
	}
	point(&xtest, api, other, window, 100, 80)
	message, ok := wait_for(t, &event_loop, &host, is_move)
	if !ok do return
	expected := mln_engine.Screen_Coordinate{100 / scale, 80 / scale}
	testing.expect_value(t, message.(Message_Input).input.(mln_engine.Input_Pointer_Move).position, expected)

	// The left button drags.
	xtest.FakeButtonEvent(other, 1, true, 0)
	xtest.FakeButtonEvent(other, 1, false, 0)
	api.Flush(other)
	message, ok = wait_for(t, &event_loop, &host, proc(message: ^Message) -> bool {
		input := message.(Message_Input) or_return
		_ = input.input.(mln_engine.Input_Pointer_Down) or_return
		return true
	})
	if !ok do return
	down := message.(Message_Input).input.(mln_engine.Input_Pointer_Down)
	testing.expect_value(t, down.position, expected)
	testing.expect_value(t, down.drag_action, mln_engine.Drag_Action.Pan)

	// A wheel's detent up zooms in.
	xtest.FakeButtonEvent(other, 4, true, 0)
	xtest.FakeButtonEvent(other, 4, false, 0)
	api.Flush(other)
	message, ok = wait_for(t, &event_loop, &host, proc(message: ^Message) -> bool {
		_, is_wheel := message.(Message_Wheel)
		return is_wheel
	})
	if !ok do return
	wheel := message.(Message_Wheel)
	testing.expect(t, wheel.discrete)
	testing.expect_value(t, wheel.zoom, 1.0 / 3.0)
	testing.expect_value(t, wheel.anchor, expected)

	// Shift goes down before a key, and its mode with it.
	SHIFT_LEFT :: 42 + 8
	ARROW_UP :: 103 + 8
	xtest.FakeKeyEvent(other, SHIFT_LEFT, true, 0)
	xtest.FakeKeyEvent(other, ARROW_UP, true, 0)
	xtest.FakeKeyEvent(other, ARROW_UP, false, 0)
	xtest.FakeKeyEvent(other, SHIFT_LEFT, false, 0)
	api.Flush(other)
	message, ok = wait_for(t, &event_loop, &host, proc(message: ^Message) -> bool {
		key := message.(Message_Key) or_return
		return key.code == .Arrow_Up
	})
	if !ok do return
	key := message.(Message_Key)
	testing.expect(t, key.pressed && !key.repeat)
	testing.expect_value(t, key.modifiers, Modifiers_State{.Shift})

	// The window's new size.
	window_request_inner_size(window, {500, 400})
	message, ok = wait_for(t, &event_loop, &host, proc(message: ^Message) -> bool {
		_, is_resize := message.(Message_Resized)
		return is_resize
	})
	if !ok do return
	testing.expect_value(t, Physical_Size(message.(Message_Resized)), logical_size_to_physical({500, 400}, scale))

	// The clipboard, from this app and to it.
	clipboard_set_text("map é")
	text, has_text := clipboard_text(context.temp_allocator)
	testing.expect(t, has_text)
	testing.expect_value(t, text, "map é")

	// A window manager asks the window to close.
	atoms := [2]xlib.Atom{}
	names := [2]cstring{"WM_PROTOCOLS", "WM_DELETE_WINDOW"}
	api.InternAtoms(other, &names[0], 2, false, &atoms[0])
	close: xlib.XEvent
	close.xclient = {
		type         = .ClientMessage,
		window       = window.window,
		message_type = atoms[0],
		format       = 32,
	}
	close.xclient.data.l[0] = int(atoms[1])
	api.SendEvent(other, window.window, false, {}, &close)
	api.Flush(other)
	_, _ = wait_for(t, &event_loop, &host, proc(message: ^Message) -> bool {
		_, closes := message.(Message_Close)
		return closes
	})
}

// An app whose window is `window`, over a map at its scale factor. Takes
// ownership of both.
host_with_window :: proc(window: ^Window, proxy: Event_Loop_Proxy) -> Host {
	context.allocator = support.process_allocator()
	open := Open {
		window      = window,
		inbox       = inbox_create(),
		pixel_ratio = window_scale_factor(window),
	}
	open.controls_input.ui = ui_context_create()
	open.controls_input.input = raw_input_default()
	open.touches.items = make([dynamic]u32)
	return {proxy = proxy, open = open}
}
