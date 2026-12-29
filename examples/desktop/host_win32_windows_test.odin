#+build windows
#+test
#+private file
package mln_examples_desktop

import win32 "core:sys/windows"
import "core:testing"
import "core:time"

import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import raw_window_handle "mln:third_party/raw_window_handle"

foreign import user32 "system:User32.lib"

@(default_calling_convention = "system")
foreign user32 {
	CountClipboardFormats :: proc() -> i32 ---
	SetKeyboardState :: proc(state: [^]win32.BYTE) -> win32.BOOL ---
}

@(test)
port__host_win32__the_keys_are_where_they_are_on_the_keyboard :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		scancode: u8,
		extended: bool,
		key:      Maybe(Key_Code),
	}
	cases := [?]Case {
		{0x00, false, nil},
		{0x01, false, .Escape},
		{0x02, false, .Digit1},
		{0x10, false, .Key_Q},
		{0x1c, false, .Enter},
		{0x1c, true, .Numpad_Enter},
		{0x1d, true, .Control_Right},
		{0x2c, false, .Key_Z},
		{0x35, false, .Slash},
		{0x35, true, .Numpad_Divide},
		{0x38, true, .Alt_Right},
		{0x3b, false, .F1},
		{0x45, false, nil}, // Pause
		{0x45, true, .Num_Lock},
		{0x48, false, .Numpad8},
		{0x48, true, .Arrow_Up},
		{0x4b, true, .Arrow_Left},
		{0x53, true, .Delete},
		{0x58, false, .F12},
		{0x5b, false, nil},
		{0x5b, true, .Super_Left},
		{0x64, false, .F13},
		{0x6e, false, .F23},
		{0x76, false, .F24},
		{0x7d, false, .Intl_Yen},
		{0xff, true, nil},
	}
	for case_ in cases {
		key := key_code_from_windows_scancode(case_.scancode, case_.extended)
		testing.expectf(t, key == case_.key, "%#x (%v) is %v, not %v", case_.scancode, case_.extended, key, case_.key)
	}
}

// Runs the event loop's own turns until `inbox` has a message that `matches`,
// which it returns, or 10 seconds passed. It drops the messages before it.
wait_for :: proc(
	t: ^testing.T,
	event_loop: ^Event_Loop,
	host: ^Host,
	what: string,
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
	testing.expectf(t, false, "%s comes", what, loc = loc)
	return
}

// Posts the window messages that the devices' input would be, so that no key or
// pointer of the desktop's takes part.
@(test)
port__host_win32__a_windows_input_reaches_the_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	event_loop, loop_err := event_loop_make()
	if !testing.expect_value(t, loop_err, nil) do return
	defer event_loop_destroy(&event_loop)
	window, window_err := active_event_loop_create_window(
		&event_loop.window_target,
		{title = "mln-rs", inner_size = {400, 300}, resizable = true},
	)
	if !testing.expect_value(t, window_err, nil) do return
	scale := window.scale_factor
	testing.expect_value(t, window_inner_size(window), logical_size_to_physical({400, 300}, scale))
	proxy := event_loop_create_proxy(&event_loop)
	host := host_with_window(window, proxy)
	defer host_destroy(&host)

	handle, handle_err := window_window_handle(window)
	testing.expect_value(t, handle_err, raw_window_handle.Handle_Error.None)
	win32_handle, is_win32 := handle.(raw_window_handle.Win32_Window_Handle)
	testing.expect(t, is_win32 && win32_handle.hwnd == int(uintptr(window.hwnd)))
	surfaces := window_gfx_window(window)
	testing.expect_value(t, surfaces, &window.gfx_window)
	support.arc_release(surfaces.owner)

	hwnd := window.hwnd
	at :: proc(x, y: i32) -> win32.LPARAM {
		return win32.LPARAM(x | y << 16)
	}
	// The pointer's own place is elsewhere, so a move comes with a leave, which
	// is let pass.
	win32.PostMessageW(hwnd, win32.WM_MOUSEMOVE, 0, at(100, 80))
	message, ok := wait_for(t, &event_loop, &host, "a move", proc(message: ^Message) -> bool {
		input := message.(Message_Input) or_return
		_ = input.input.(mln_engine.Input_Pointer_Move) or_return
		return true
	})
	if !ok do return
	expected := mln_engine.Screen_Coordinate{100 / scale, 80 / scale}
	testing.expect_value(t, message.(Message_Input).input.(mln_engine.Input_Pointer_Move).position, expected)

	// The left button drags.
	win32.PostMessageW(hwnd, win32.WM_LBUTTONDOWN, 1, at(100, 80))
	win32.PostMessageW(hwnd, win32.WM_LBUTTONUP, 0, at(100, 80))
	message, ok = wait_for(t, &event_loop, &host, "the button", proc(message: ^Message) -> bool {
		input := message.(Message_Input) or_return
		_ = input.input.(mln_engine.Input_Pointer_Down) or_return
		return true
	})
	if !ok do return
	down := message.(Message_Input).input.(mln_engine.Input_Pointer_Down)
	testing.expect_value(t, down.position, expected)
	testing.expect_value(t, down.drag_action, mln_engine.Drag_Action.Pan)

	// A wheel's detent up zooms in.
	win32.PostMessageW(hwnd, win32.WM_MOUSEMOVE, 0, at(100, 80))
	win32.PostMessageW(hwnd, win32.WM_MOUSEWHEEL, win32.WHEEL_DELTA << 16, 0)
	message, ok = wait_for(t, &event_loop, &host, "the wheel", proc(message: ^Message) -> bool {
		_, is_wheel := message.(Message_Wheel)
		return is_wheel
	})
	if !ok do return
	wheel := message.(Message_Wheel)
	testing.expect(t, wheel.discrete)
	testing.expect_value(t, wheel.zoom, 1.0 / 3.0)

	// Shift is down before a key goes down, and its mode with it.
	keys: [256]win32.BYTE
	keys[win32.VK_SHIFT] = 0x80
	SetKeyboardState(&keys[0])
	ARROW_UP :: 0x148 << 16
	win32.PostMessageW(hwnd, win32.WM_KEYDOWN, win32.VK_UP, ARROW_UP | 1)
	message, ok = wait_for(t, &event_loop, &host, "the key", proc(message: ^Message) -> bool {
		key := message.(Message_Key) or_return
		return key.code == .Arrow_Up
	})
	if !ok do return
	key := message.(Message_Key)
	testing.expect(t, key.pressed && !key.repeat)
	testing.expect_value(t, key.modifiers, Modifiers_State{.Shift})
	keys = {}
	SetKeyboardState(&keys[0])
	win32.PostMessageW(hwnd, win32.WM_KEYUP, win32.VK_UP, ARROW_UP | 0xc0000001)

	// The window's new size, which the render thread asks for.
	testing.expect(t, event_loop_proxy_send_event(&host.proxy, User_Event_Request_Size{500, 400}))
	message, ok = wait_for(t, &event_loop, &host, "the new size", proc(message: ^Message) -> bool {
		_, is_resize := message.(Message_Resized)
		return is_resize
	})
	if !ok do return
	testing.expect_value(t, Physical_Size(message.(Message_Resized)), logical_size_to_physical({500, 400}, scale))

	// The clipboard, from this app and to it, which gets the text it had back.
	// What isn't text stays.
	kept, had_text := clipboard_text(context.temp_allocator)
	if had_text || CountClipboardFormats() == 0 {
		clipboard_set_text("map é")
		text, has_text := clipboard_text(context.temp_allocator)
		testing.expect(t, has_text)
		testing.expect_value(t, text, "map é")
		clipboard_set_text(kept)
	}

	// The system's menu asks the window to close.
	win32.PostMessageW(hwnd, win32.WM_SYSCOMMAND, win32.SC_CLOSE, 0)
	_, _ = wait_for(t, &event_loop, &host, "the close", proc(message: ^Message) -> bool {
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
