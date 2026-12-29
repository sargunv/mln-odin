package mln_examples_desktop

// The window: its event loop on the main thread, and the render thread
// (view.odin) that drives the map and presents it.
//
// The main thread only turns window events into `Message`s for the render
// thread and carries out what the render thread asks of the window (on
// macOS a layer, its title, its size, the controls' cursor and links). Frames
// wait for the display on the render thread: on macOS, waiting in
// `-[CAMetalLayer nextDrawable]` on the main thread holds up the window's
// input with it, and a trackpad's first moves arrive ~100 ms late
// (rust-windowing/winit#1737).
//
// Every event goes to the controls' input (`Controls_Input`), which the render
// thread's controls (ui.odin) take. The map gets the pointer's events where
// the controls weren't, as of their last frame: a press over a control is the
// control's, and a press on the map keeps the pointer the map's until it is
// released, wherever it moves.
//
// Positions reach the map in its logical pixels: physical pixels divided by
// the pixel ratio the map was created with. The map keeps that ratio when the
// window moves to a display with another scale factor; the controls follow the
// window's.
//
// This file holds what no platform owns: the sizes, keys and events that the
// app reads, and the controls' input. host_appkit_darwin.odin holds the window,
// the event loop and what else is AppKit's, host_x11_linux.odin what is X11's and
// host_win32_windows.odin what is Win32's; host_stub.odin stands in for them
// elsewhere.

import "core:fmt"
import "core:math"
import "core:strings"
import "core:sync"
import "core:time"

import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:sys/platform"
@(require) import raw_window_handle "mln:third_party/raw_window_handle"

// A size in physical pixels.
@(private)
Physical_Size :: struct {
	width:  u32,
	height: u32,
}

// A position in physical pixels, from the top left of the window's content.
@(private)
Physical_Position :: struct {
	x: f64,
	y: f64,
}

// A size in logical pixels.
@(private)
Logical_Size :: struct($P: typeid) {
	width:  P,
	height: P,
}

// The size in logical pixels, each side rounded to the nearest.
@(private, require_results)
physical_size_to_logical :: proc(size: Physical_Size, scale_factor: f64) -> Logical_Size(u32) {
	return {
		width = support.saturating_cast(u32, math.round(f64(size.width) / scale_factor)),
		height = support.saturating_cast(u32, math.round(f64(size.height) / scale_factor)),
	}
}

// The size in physical pixels, each side rounded to the nearest.
@(private, require_results)
logical_size_to_physical :: proc(size: Logical_Size(f64), scale_factor: f64) -> Physical_Size {
	return {
		width = support.saturating_cast(u32, math.round(size.width * scale_factor)),
		height = support.saturating_cast(u32, math.round(size.height * scale_factor)),
	}
}

// Whether a key or a button went down or up.
@(private)
Element_State :: enum {
	Pressed,
	Released,
}

// A mouse's button.
@(private)
Mouse_Button :: enum {
	Left,
	Right,
	Middle,
	Back,
	Forward,
	Other,
}

// Where a touch, a scroll or a trackpad gesture is in its life.
@(private)
Touch_Phase :: enum {
	Started,
	Moved,
	Ended,
	Cancelled,
}

// A touch, as far as this app reads it.
@(private)
Touch :: struct {
	phase:    Touch_Phase,
	location: Physical_Position,
	// The finger's, unique among those that are down.
	id:       u64,
}

// How far a wheel or a trackpad scrolled. A positive y scrolls up.
@(private)
Mouse_Scroll_Delta :: union #no_nil {
	Mouse_Scroll_Delta_Line_Delta,
	Mouse_Scroll_Delta_Pixel_Delta,
}

// A wheel's detents, in lines.
@(private)
Mouse_Scroll_Delta_Line_Delta :: distinct [2]f32

// A trackpad's or a precise wheel's scrolling, in physical pixels.
@(private)
Mouse_Scroll_Delta_Pixel_Delta :: distinct Physical_Position

// The position of a key on the keyboard, whatever the layout types there.
// These are the keys that AppKit reports.
@(private)
Key_Code :: enum {
	Backquote,
	Backslash,
	Bracket_Left,
	Bracket_Right,
	Comma,
	Digit0,
	Digit1,
	Digit2,
	Digit3,
	Digit4,
	Digit5,
	Digit6,
	Digit7,
	Digit8,
	Digit9,
	Equal,
	Intl_Yen,
	Key_A,
	Key_B,
	Key_C,
	Key_D,
	Key_E,
	Key_F,
	Key_G,
	Key_H,
	Key_I,
	Key_J,
	Key_K,
	Key_L,
	Key_M,
	Key_N,
	Key_O,
	Key_P,
	Key_Q,
	Key_R,
	Key_S,
	Key_T,
	Key_U,
	Key_V,
	Key_W,
	Key_X,
	Key_Y,
	Key_Z,
	Minus,
	Period,
	Quote,
	Semicolon,
	Slash,
	Alt_Left,
	Alt_Right,
	Backspace,
	Caps_Lock,
	Control_Left,
	Control_Right,
	Enter,
	Super_Left,
	Super_Right,
	Shift_Left,
	Shift_Right,
	Space,
	Tab,
	Delete,
	End,
	Home,
	Insert,
	Page_Down,
	Page_Up,
	Arrow_Down,
	Arrow_Left,
	Arrow_Right,
	Arrow_Up,
	Num_Lock,
	Numpad0,
	Numpad1,
	Numpad2,
	Numpad3,
	Numpad4,
	Numpad5,
	Numpad6,
	Numpad7,
	Numpad8,
	Numpad9,
	Numpad_Add,
	Numpad_Decimal,
	Numpad_Divide,
	Numpad_Enter,
	Numpad_Equal,
	Numpad_Multiply,
	Numpad_Subtract,
	Escape,
	Fn,
	Audio_Volume_Down,
	Audio_Volume_Up,
	F1,
	F2,
	F3,
	F4,
	F5,
	F6,
	F7,
	F8,
	F9,
	F10,
	F11,
	F12,
	F13,
	F14,
	F15,
	F16,
	F17,
	F18,
	F19,
	F20,
	F21,
	F22,
	F23,
	F24,
}

// A modifier key.
@(private)
Modifiers_State_Flag :: enum u32 {
	Shift,
	Control,
	Alt,
	Super,
}

// The modifier keys that are held.
@(private)
Modifiers_State :: distinct bit_set[Modifiers_State_Flag;u32]

// A key that went down, repeats or went up.
@(private)
Key_Event :: struct {
	// Nil for a key without a `Key_Code`.
	physical_key: Maybe(Key_Code),
	// What the layout types with the key, heeding Shift and Alt; empty for a
	// named key, and for one that types nothing.
	logical_key:  string, // Owned.
	// What the press types; empty for a release.
	text:         string, // Owned.
	state:        Element_State,
	repeat:       bool,
}

// What happens to the window, on its thread, as far as this app and its
// controls act on it.
//
// Its strings come from `support.process_allocator()`: free it with
// `window_event_destroy`.
@(private)
Window_Event :: union #no_nil {
	Window_Event_Resized,
	Window_Event_Redraw_Requested,
	Window_Event_Close_Requested,
	Window_Event_Focused,
	Window_Event_Keyboard_Input,
	Window_Event_Modifiers_Changed,
	Window_Event_Cursor_Moved,
	Window_Event_Cursor_Left,
	Window_Event_Mouse_Wheel,
	Window_Event_Mouse_Input,
	Window_Event_Pinch_Gesture,
	Window_Event_Rotation_Gesture,
	Touch,
	Window_Event_Scale_Factor_Changed,
}

// The content's new size.
@(private)
Window_Event_Resized :: distinct Physical_Size

// The window lost what it showed, as one does on X11 that another covered.
@(private)
Window_Event_Redraw_Requested :: struct {}

@(private)
Window_Event_Close_Requested :: struct {}

@(private)
Window_Event_Focused :: distinct bool

@(private)
Window_Event_Keyboard_Input :: struct {
	event:        Key_Event, // Owned.
	// Made up when the focus changes, as X11's releases are; AppKit's never
	// are.
	is_synthetic: bool,
}

@(private)
Window_Event_Modifiers_Changed :: distinct Modifiers_State

@(private)
Window_Event_Cursor_Moved :: struct {
	position: Physical_Position,
}

@(private)
Window_Event_Cursor_Left :: struct {}

@(private)
Window_Event_Mouse_Wheel :: struct {
	delta: Mouse_Scroll_Delta,
	phase: Touch_Phase,
}

@(private)
Window_Event_Mouse_Input :: struct {
	state:  Element_State,
	button: Mouse_Button,
}

// A trackpad's magnification: `delta` is the scale's change, positive to
// zoom in.
@(private)
Window_Event_Pinch_Gesture :: struct {
	delta: f64,
	phase: Touch_Phase,
}

// A trackpad's rotation: `delta` is in degrees, counterclockwise.
@(private)
Window_Event_Rotation_Gesture :: struct {
	delta: f32,
	phase: Touch_Phase,
}

@(private)
Window_Event_Scale_Factor_Changed :: struct {
	scale_factor: f64,
}

@(private)
window_event_destroy :: proc(self: ^Window_Event) {
	if input, ok := self.(Window_Event_Keyboard_Input); ok {
		delete(input.event.logical_key, support.process_allocator())
		delete(input.event.text, support.process_allocator())
	}
	self^ = {}
}

// The window to open.
@(private)
Window_Attributes :: struct {
	title:      string, // Borrowed: valid for the call that takes the attributes.
	inner_size: Logical_Size(f64),
	// On the current display.
	fullscreen: bool,
	resizable:  bool,
}

// What the controls made of an event.
@(private = "file")
Event_Response :: struct {
	// The event is the controls', such as a key while they edit text.
	consumed: bool,
	// The controls need a frame because of the event.
	repaint:  bool,
}

// How many points a wheel's line scrolls.
@(private = "file")
LINE_SCROLL_SPEED :: f32(40)

// The controls' side of the window. It turns the window's events into the
// controls' input, and carries out what they ask of the window.
//
// The controls take no composed text (IME), files, theme or pinch events; a
// touch reaches them as the pointer it emulates.
//
// Free it with `controls_input_destroy`.
@(private = "file")
Controls_Input :: struct {
	ui:                    ^Ui_Context, // Strong.
	start_time:            time.Tick,
	// The input since `controls_input_take` last took it.
	input:                 Raw_Input, // Owned.
	// The current modifier state, stamped onto the events.
	modifiers:             Modifiers,
	pointer_pos_in_points: Maybe([2]f32),
	current_cursor_icon:   Maybe(Cursor_Icon),
	// Set while a touch is translated to the pointer. Only one is at any
	// time.
	pointer_touch_id:      Maybe(u64),
}

// Input for `ui`, unfocused until the window says otherwise. Takes ownership of
// `ui`, a strong reference; the input is from `support.process_allocator()`, as
// it crosses to the render thread.
@(private = "file", require_results)
controls_input_make :: proc(ui: ^Ui_Context, native_pixels_per_point: f32) -> Controls_Input {
	input := raw_input_default(support.process_allocator())
	input.focused = false // the window tells when it has the focus
	input.pixels_per_point = native_pixels_per_point
	return {ui = ui, start_time = mln_style.clock_now(nil), input = input}
}

@(private = "file")
controls_input_destroy :: proc(self: ^Controls_Input) {
	support.arc_release(self.ui)
	raw_input_destroy(&self.input)
	self^ = {}
}

// Takes the accumulated input, with the time and the size of `window`. The
// caller frees it with `raw_input_destroy`.
@(private = "file", require_results)
controls_input_take :: proc(self: ^Controls_Input, window: ^Window) -> Raw_Input {
	elapsed := time.tick_diff(self.start_time, mln_style.clock_now(nil))
	self.input.time = time.duration_seconds(elapsed)

	screen_size_in_pixels := window_inner_size(window)
	screen_size_in_points :=
		[2]f32{f32(screen_size_in_pixels.width), f32(screen_size_in_pixels.height)} / pixels_per_point(window)

	self.input.screen_rect = nil
	if screen_size_in_points.x > 0 && screen_size_in_points.y > 0 {
		self.input.screen_rect = rect_from_min_size({0, 0}, screen_size_in_points)
	}
	self.input.pixels_per_point = f32(window_scale_factor(window))
	return raw_input_take(&self.input)
}

// Adds what `event` means to the controls to their input. Borrows `event`.
@(private = "file", require_results)
controls_input_on_window_event :: proc(
	self: ^Controls_Input,
	window: ^Window,
	event: ^Window_Event,
) -> Event_Response {
	// Whether the controls take the pointer, `open_over_controls` says; the
	// app reads `consumed` of a key only.
	switch &event in event {
	case Window_Event_Scale_Factor_Changed:
		self.input.pixels_per_point = f32(event.scale_factor)
	case Window_Event_Mouse_Input:
		controls_input_on_mouse_button_input(self, event.state, event.button)
	case Window_Event_Mouse_Wheel:
		controls_input_on_mouse_wheel(self, window, event.delta)
	case Window_Event_Cursor_Moved:
		controls_input_on_cursor_moved(self, window, event.position)
	case Window_Event_Cursor_Left:
		self.pointer_pos_in_points = nil
		append(&self.input.events, Event_Pointer_Gone{})
	case Touch:
		controls_input_on_touch(self, window, &event)
	case Window_Event_Keyboard_Input:
		if event.is_synthetic && event.event.state == .Pressed {
			// Made-up key presses when the focus changes represent no real
			// key presses and are ignored
			// (https://github.com/rust-windowing/winit/issues/3543).
			break
		}
		wants_keyboard_input := ui_context_wants_keyboard_input(self.ui)
		controls_input_on_keyboard_input(self, &event.event)
		// The Tab key is always the controls'.
		return {consumed = wants_keyboard_input || event.event.physical_key == .Tab, repaint = true}
	case Window_Event_Focused:
		// What the event says can be out of date
		// (https://github.com/rust-windowing/winit/issues/4371).
		focused := bool(event)
		when ODIN_OS == .Darwin {
			focused = window_has_focus(window)
		}
		self.input.focused = focused
		if !focused {
			// Avoid sticky modifiers when focus is lost.
			self.modifiers = {}
			self.input.modifiers = {}
		}
	case Window_Event_Modifiers_Changed:
		state := Modifiers_State(event)
		COMMAND :: Modifiers_State_Flag.Super when ODIN_OS == .Darwin else Modifiers_State_Flag.Control
		self.modifiers = {}
		if .Alt in state do self.modifiers += {.Alt}
		if .Control in state do self.modifiers += {.Ctrl}
		if .Shift in state do self.modifiers += {.Shift}
		if COMMAND in state do self.modifiers += {.Command}
		self.input.modifiers = self.modifiers
	case Window_Event_Resized, Window_Event_Redraw_Requested, Window_Event_Close_Requested:
	case Window_Event_Pinch_Gesture, Window_Event_Rotation_Gesture:
	}
	return {repaint = true}
}

@(private = "file")
controls_input_on_mouse_button_input :: proc(self: ^Controls_Input, state: Element_State, button: Mouse_Button) {
	pos, in_window := self.pointer_pos_in_points.?
	if !in_window {
		return
	}
	if translated, ok := translate_mouse_button(button); ok {
		append(
			&self.input.events,
			Event_Pointer_Button {
				pos = pos,
				button = translated,
				pressed = state == .Pressed,
				modifiers = self.modifiers,
			},
		)
	}
}

@(private = "file")
controls_input_on_cursor_moved :: proc(self: ^Controls_Input, window: ^Window, pos_in_pixels: Physical_Position) {
	scale := pixels_per_point(window)
	pos_in_points := [2]f32{f32(pos_in_pixels.x) / scale, f32(pos_in_pixels.y) / scale}
	self.pointer_pos_in_points = pos_in_points
	append(&self.input.events, Event_Pointer_Moved(pos_in_points))
}

@(private = "file")
controls_input_on_touch :: proc(self: ^Controls_Input, window: ^Window, touch: ^Touch) {
	// If we're not yet translating a touch or we're translating this very
	// touch, emulate the mouse.
	if translated, ok := self.pointer_touch_id.?; ok && translated != touch.id {
		return
	}
	switch touch.phase {
	case .Started:
		self.pointer_touch_id = touch.id
		// First move the pointer to the right location
		controls_input_on_cursor_moved(self, window, touch.location)
		controls_input_on_mouse_button_input(self, .Pressed, .Left)
	case .Moved:
		controls_input_on_cursor_moved(self, window, touch.location)
	case .Ended:
		self.pointer_touch_id = nil
		controls_input_on_mouse_button_input(self, .Released, .Left)
		// The pointer should vanish completely to not get any
		// hover effects
		self.pointer_pos_in_points = nil
		append(&self.input.events, Event_Pointer_Gone{})
	case .Cancelled:
		self.pointer_touch_id = nil
		self.pointer_pos_in_points = nil
		append(&self.input.events, Event_Pointer_Gone{})
	}
}

@(private = "file")
controls_input_on_mouse_wheel :: proc(self: ^Controls_Input, window: ^Window, delta: Mouse_Scroll_Delta) {
	points: [2]f32
	switch delta in delta {
	case Mouse_Scroll_Delta_Line_Delta:
		points = LINE_SCROLL_SPEED * ([2]f32)(delta)
	case Mouse_Scroll_Delta_Pixel_Delta:
		points = [2]f32{f32(delta.x), f32(delta.y)} / pixels_per_point(window)
	}
	append(&self.input.events, Event_Mouse_Wheel{delta = points, modifiers = self.modifiers})
}

@(private = "file")
controls_input_on_keyboard_input :: proc(self: ^Controls_Input, event: ^Key_Event) {
	pressed := event.state == .Pressed
	if code, ok := latin_key_code(event); ok && pressed && is_command_only(self.modifiers) {
		#partial switch code {
		case .Key_X:
			append(&self.input.events, Event_Cut{})
			return
		case .Key_C:
			append(&self.input.events, Event_Copy{})
			return
		case .Key_V:
			if contents, has_text := clipboard_text(context.temp_allocator); has_text {
				unified, _ := strings.replace_all(contents, "\r\n", "\n", context.temp_allocator)
				if unified != "" {
					append(&self.input.events, Event_Paste(strings.clone(unified, self.input.allocator)))
				}
			}
			return
		}
	}
	if key, ok := key_from_key_event(event); ok {
		append(&self.input.events, Event_Key{key = key, pressed = pressed, modifiers = self.modifiers})
	}

	// Make sure there is text, and that it is not control characters
	// (e.g. delete is sent as "\u{f728}" on macOS).
	if event.text == "" {
		return
	}
	for chr in event.text {
		if !is_printable_char(chr) {
			return
		}
	}
	// We get here when the user presses Cmd-C (copy), ctrl-W, etc. too.
	// We need to ignore these characters that are side-effects of commands.
	is_cmd := self.modifiers & {.Ctrl, .Command} != {}
	if pressed && !is_cmd {
		append(&self.input.events, Event_Text(strings.clone(event.text, self.input.allocator)))
	}
}

// Carries out what the controls ask after a frame: the cursor, text for the
// clipboard, a link to open. Takes ownership of `platform_output`.
@(private = "file")
controls_input_handle_platform_output :: proc(
	self: ^Controls_Input,
	window: ^Window,
	platform_output: Platform_Output,
) {
	platform_output := platform_output
	defer platform_output_destroy(&platform_output)
	for command in platform_output.commands {
		switch text in command {
		case Output_Command_Copy_Text:
			clipboard_set_text(string(text))
		case Output_Command_Open_Url:
			open_url_in_browser(string(text))
		}
	}
	controls_input_set_cursor_icon(self, window, platform_output.cursor_icon)
}

// Sets the window's cursor, if it isn't `cursor_icon` already and the pointer
// is in the window.
@(private = "file")
controls_input_set_cursor_icon :: proc(self: ^Controls_Input, window: ^Window, cursor_icon: Cursor_Icon) {
	if self.pointer_pos_in_points == nil {
		// Drop the cache so the cursor gets re-applied once the pointer comes
		// back.
		self.current_cursor_icon = nil
		return
	}
	if self.current_cursor_icon == cursor_icon {
		return
	}
	self.current_cursor_icon = cursor_icon
	window_set_cursor(window, cursor_icon)
}

// Physical pixels per point of the controls in `window`.
@(private = "file", require_results)
pixels_per_point :: proc(window: ^Window) -> f32 {
	return f32(window_scale_factor(window)) // The controls have no zoom factor.
}

// Writes what the controls read of `window` to `input`: its scale factor and
// whether it has the focus.
@(private = "file")
update_viewport_info :: proc(input: ^Raw_Input, window: ^Window) {
	input.pixels_per_point = f32(window_scale_factor(window))
	input.focused = window_has_focus(window)
}

// Whether `chr` is typed text, and not the character that AppKit sends for a
// special key.
@(private = "file", require_results)
is_printable_char :: proc(chr: rune) -> bool {
	switch chr {
	case 0xe000 ..= 0xf8ff, 0xf0000 ..= 0xffffd, 0x100000 ..= 0x10fffd:
		return false // in a private use area
	case 0 ..= 0x1f, 0x7f:
		return false // an ASCII control character
	}
	return true
}

@(private = "file", require_results)
translate_mouse_button :: proc(button: Mouse_Button) -> (pointer: Pointer_Button, ok: bool) {
	#partial switch button {
	case .Left:
		return .Primary, true
	case .Right:
		return .Secondary, true
	case .Middle:
		return .Middle, true
	}
	return {}, false
}

// The controls' key for what `event` types or, on a layout without Latin
// characters, for where its key is. Not ok for a key the controls don't use.
@(private = "file", require_results)
key_from_key_event :: proc(event: ^Key_Event) -> (key: Key, ok: bool) {
	return key_from_key_code(latin_key_code(event) or_return)
}

// The letter that `event` types, wherever the layout has it, or else where its
// key is. Not ok for a character that is one of the controls' keys but no letter,
// and for an unknown key.
//
// "Logical OR physical key" is a fallback mechanism for keyboard layouts without Latin characters: it lets them
// emit events as if the corresponding keys from the Latin layout were pressed. In this case, clipboard shortcuts
// are mapped to the physical keys that normally contain C, X, V, etc.
// See also: https://github.com/emilk/egui/issues/3653
@(private = "file", require_results)
latin_key_code :: proc(event: ^Key_Event) -> (code: Key_Code, ok: bool) {
	switch event.logical_key {
	case " ", ":", ",", "-", "−", ".", "+", "=", ";", "\\", "/", "|", "?", "!", "[", "]", "{", "}", "`", "'":
		return {}, false
	}
	if len(event.logical_key) == 1 {
		switch chr := event.logical_key[0]; chr {
		case '0' ..= '9':
			return {}, false
		case 'a' ..= 'z':
			return Key_Code(int(Key_Code.Key_A) + int(chr - 'a')), true
		case 'A' ..= 'Z':
			return Key_Code(int(Key_Code.Key_A) + int(chr - 'A')), true
		}
	}
	return event.physical_key.?
}

// Whether Command is held without Alt or Shift.
@(private = "file", require_results)
is_command_only :: proc(modifiers: Modifiers) -> bool {
	return modifiers & {.Alt, .Shift, .Command} == {.Command}
}

// The controls' key at the position `key`. Not ok for a key the controls don't
// use.
@(private = "file", require_results)
key_from_key_code :: proc(key: Key_Code) -> (logical: Key, ok: bool) {
	#partial switch key {
	case .Escape:
		return .Escape, true
	case .Tab:
		return .Tab, true
	case .Space:
		return .Space, true
	case .Backspace:
		return .Backspace, true
	case .Delete:
		return .Delete, true
	case .Enter, .Numpad_Enter:
		return .Enter, true
	case .Arrow_Left:
		return .Arrow_Left, true
	case .Arrow_Right:
		return .Arrow_Right, true
	case .Arrow_Up:
		return .Arrow_Up, true
	case .Arrow_Down:
		return .Arrow_Down, true
	case .Home:
		return .Home, true
	case .End:
		return .End, true
	case .Key_A:
		return .A, true
	}
	return {}, false
}

// A frame pacer of `window`'s display. Runs on the main thread. A strong
// reference; the error's text lives in temp memory.
@(private = "file", require_results)
frame_pacer :: proc(window: ^Window) -> (pacer: ^mln_engine.Frame_Pacer, err: mln_style.Error) {
	when ODIN_OS == .Darwin {
		handle, handle_err := window_window_handle(window)
		if handle_err != .None {
			b := strings.builder_make(context.temp_allocator)
			strings.write_string(&b, "the window has no handle: ")
			raw_window_handle.handle_error_format(&b, handle_err)
			return nil, mln_style.error_failed(strings.to_string(b))
		}
		app_kit, ok := handle.(raw_window_handle.App_Kit_Window_Handle)
		if !ok {
			return nil, mln_style.error_failed("the window is not an AppKit window")
		}
		// The handle's view is the window's NSView, and this runs on the main
		// thread with the window alive.
		return mln_engine.frame_pacer_for_view(app_kit.ns_view, nil)
	} else {
		return mln_engine.frame_pacer_create(nil)
	}
}

// The window's size before it opens, in logical pixels.
@(private = "file")
WINDOW_SIZE :: Logical_Size(f64) {
	width  = 1024.0,
	height = 768.0,
}

// What the main thread hands the render thread, in the order it happened.
//
// Its strings come from `support.process_allocator()`: free it with
// `message_destroy`. Crosses threads.
@(private)
Message :: union #no_nil {
	Message_Input,
	Message_Wheel,
	Message_Key,
	Message_Ui, // Owned.
	Message_Resized,
	Message_Scale_Factor,
	Message_Focused,
	Message_Close,
	Message_Fetch_Result,
}

// Input for the gesture recognizer, in the map's logical pixels.
@(private)
Message_Input :: struct {
	input: mln_engine.Input,
	at:    time.Tick,
}

// Scroll wheel or trackpad two-finger scroll zoom, in logical pixels.
// Separate from a pinch gesture so OS-synthesized scroll momentum stops at
// resting zoom limits instead of pinning elastic zoom.
@(private)
Message_Wheel :: struct {
	anchor:   mln_engine.Screen_Coordinate,
	discrete: bool,
	zoom:     f64,
	at:       time.Tick,
}

// A key that the controls didn't take went down (or repeats) or up.
@(private)
Message_Key :: struct {
	code:      Key_Code,
	pressed:   bool,
	repeat:    bool,
	modifiers: Modifiers_State,
	at:        time.Tick,
}

// The controls' input since the last.
@(private)
Message_Ui :: distinct Raw_Input

// The window's new size in physical pixels.
@(private)
Message_Resized :: distinct Physical_Size

// The window's new scale factor, as on a display of another density.
@(private)
Message_Scale_Factor :: distinct f64

@(private)
Message_Focused :: struct {
	focused: bool,
}

// The window was asked to close.
@(private)
Message_Close :: struct {}

// Completed HTTP JSON fetch for a Lab showcase.
@(private)
Message_Fetch_Result :: struct {
	request_id: u64,
	result:     String_Result, // Owned.
}

// The text, or with `err` why there is none.
@(private)
String_Result :: struct {
	value: string, // Owned.
	err:   Maybe(string), // Owned.
}

@(private)
message_destroy :: proc(self: ^Message) {
	#partial switch &message in self {
	case Message_Ui:
		raw_input_destroy((^Raw_Input)(&message))
	case Message_Fetch_Result:
		delete(message.result.value, support.process_allocator())
		if err, failed := message.result.err.?; failed {
			delete(err, support.process_allocator())
		}
	}
	self^ = {}
}

// What the render thread asks of the main thread.
//
// The strings and boxes come from `support.process_allocator()`: free it with
// `user_event_destroy`. Crosses threads.
@(private)
User_Event :: union #no_nil {
	User_Event_Make_Layer, // Owned.
	User_Event_Set_Title, // Owned.
	User_Event_Request_Size,
	User_Event_Ui, // Owned.
	User_Event_Notch,
	User_Event_Ended,
}

// A Metal layer in the window, sent back on the channel. The window's
// thread makes it.
@(private)
User_Event_Make_Layer :: distinct support.Sender(Metal_Layer_Result)

// The window's new title.
@(private)
User_Event_Set_Title :: distinct string

// The layer, or with `err` why there is none. Free it with
// `metal_layer_result_destroy`.
@(private)
Metal_Layer_Result :: struct {
	value: Metal_Layer, // Owned.
	err:   Maybe(string), // Owned: from `support.process_allocator()`.
}

@(private)
metal_layer_result_destroy :: proc(self: ^Metal_Layer_Result) {
	metal_layer_destroy(&self.value)
	if err, failed := self.err.?; failed {
		delete(err, support.process_allocator())
	}
	self^ = {}
}

@(private)
User_Event_Request_Size :: distinct Logical_Size(f64)

// What the controls ask of the window after a frame: their cursor, a link to
// open.
@(private)
User_Event_Ui :: distinct ^Platform_Output

// A gesture reached a notch: the trackpad ticks, where it can.
@(private)
User_Event_Notch :: struct {}

// The render thread has dropped the map and ended, with the error that
// stopped it opening the map, if one did.
@(private)
User_Event_Ended :: struct {
	error: Maybe(string), // Owned.
}

// Destroying a `User_Event_Make_Layer` ends the wait for its answer.
@(private)
user_event_destroy :: proc(self: ^User_Event) {
	switch &event in self {
	case User_Event_Make_Layer:
		support.sender_destroy((^support.Sender(Metal_Layer_Result))(&event))
	case User_Event_Set_Title:
		delete(string(event), support.process_allocator())
	case User_Event_Ui:
		if output := (^Platform_Output)(event); output != nil {
			platform_output_destroy(output)
			free(output, support.process_allocator())
		}
	case User_Event_Ended:
		if message, failed := event.error.?; failed {
			delete(message, support.process_allocator())
		}
	case User_Event_Request_Size, User_Event_Notch:
	}
	self^ = {}
}

// The messages the render thread hasn't taken yet, and the wakes from the map
// and display pacer. The render thread sleeps in `inbox_wait` until one comes.
//
// Always behind an Arc: made by `inbox_create`. Crosses threads.
@(private)
Inbox :: struct {
	using arc:   support.Arc,
	state_mutex: sync.Mutex,
	state:       Inbox_State, // guarded by state_mutex. Owned.
	arrived:     sync.Cond,
	// The display refreshed since the render thread asked its frame pacer.
	refreshed:   bool, // atomic
}

@(private = "file")
Inbox_State :: struct {
	messages: [dynamic]Message, // Owned.
	// A message or a wake came since the render thread last waited.
	woken:    bool,
}

// A strong reference to memory from `allocator`, which any thread may free to;
// release it with `support.arc_release`.
@(private, require_results)
inbox_create :: proc(allocator := context.allocator) -> ^Inbox {
	inbox := support.arc_create(Inbox{}, inbox_destroy, allocator)
	inbox.state.messages = make([dynamic]Message, allocator)
	return inbox
}

// Frees the messages that nobody took.
@(private)
inbox_destroy :: proc(self: ^Inbox) {
	inbox_state_destroy(&self.state)
}

@(private = "file")
inbox_state_destroy :: proc(self: ^Inbox_State) {
	support.destroy_list(&self.messages, message_destroy)
	self^ = {}
}

// Takes ownership of `message`.
@(private)
inbox_send :: proc(self: ^Inbox, message: Message) {
	{
		sync.guard(&self.state_mutex)
		append(&self.state.messages, message)
		self.state.woken = true
	}
	sync.cond_signal(&self.arrived)
}

// Wakes the render thread for async map or background work.
@(private)
inbox_wake :: proc(self: ^Inbox) {
	{
		sync.guard(&self.state_mutex)
		self.state.woken = true
	}
	sync.cond_signal(&self.arrived)
}

// Wakes the render thread at a display refresh, to draw a frame.
@(private)
inbox_wake_for_refresh :: proc(self: ^Inbox) {
	sync.atomic_store_explicit(&self.refreshed, true, .Seq_Cst)
	inbox_wake(self)
}

// Whether the display refreshed since the last call.
@(private, require_results)
inbox_take_refresh :: proc(self: ^Inbox) -> bool {
	return sync.atomic_exchange_explicit(&self.refreshed, false, .Seq_Cst)
}

@(private, require_results)
inbox_is_empty :: proc(self: ^Inbox) -> bool {
	sync.guard(&self.state_mutex)
	return len(self.state.messages) == 0
}

// The messages, oldest first. The caller destroys each with `message_destroy`
// and deletes the list.
@(private, require_results)
inbox_take :: proc(self: ^Inbox) -> [dynamic]Message {
	sync.guard(&self.state_mutex)
	messages := self.state.messages
	self.state.messages = make([dynamic]Message, self.arc.allocator)
	return messages
}

// Sleeps until a message or a wake comes, or until `deadline`. A
// message or wake that came since the last wait ends it at once; the
// messages that wait don't.
@(private)
inbox_wait :: proc(self: ^Inbox, deadline: Maybe(time.Tick)) {
	sync.guard(&self.state_mutex)
	for !self.state.woken {
		if until, ok := deadline.?; ok {
			remaining := time.tick_diff(mln_style.clock_now(nil), until)
			if remaining <= 0 {
				break
			}
			_ = sync.cond_wait_with_timeout(&self.arrived, &self.state_mutex, remaining)
		} else {
			sync.cond_wait(&self.arrived, &self.state_mutex)
		}
	}
	self.state.woken = false
}

// Opens the window and runs the app in it until it closes. Fails if the
// app couldn't open the map.
//
// The error text lives in temp memory.
@(private)
host_run :: proc(args: Args, settings: Settings) -> Maybe(string) {
	event_loop := event_loop_make() or_return
	defer event_loop_destroy(&event_loop)
	host := Host {
		start = Host_Start{args, settings},
		proxy = event_loop_create_proxy(&event_loop),
	}
	defer host_destroy(&host)
	event_loop_run_app(&event_loop, &host) or_return
	if failure, failed := host.failure.?; failed {
		return strings.clone(failure, context.temp_allocator)
	}
	return nil
}

// The app, as the event loop knows it: the loop calls `host_resumed`,
// `host_window_event` and `host_user_event`.
//
// Free it with `host_destroy`. It stays in place while the event loop runs.
@(private)
Host :: struct {
	// What the render thread starts with, until the window opens.
	start:   Maybe(Host_Start),
	proxy:   Event_Loop_Proxy, // Owned.
	open:    Maybe(Open), // Owned.
	// Why the app couldn't open the map, once the render thread says.
	failure: Maybe(string), // Owned: from `support.process_allocator()`.
}

// What the host starts with.
@(private)
Host_Start :: struct {
	args:     Args,
	settings: Settings,
}

@(private)
host_destroy :: proc(self: ^Host) {
	event_loop_proxy_destroy(&self.proxy)
	if open, ok := &self.open.?; ok {
		open_destroy(open)
	}
	if failure, failed := self.failure.?; failed {
		delete(failure, support.process_allocator())
	}
	self^ = {}
}

// The open window, on the main thread.
@(private)
Open :: struct {
	window:         ^Window, // Strong.
	inbox:          ^Inbox, // Strong.
	controls_input: Controls_Input, // Owned.
	// The map's pixel ratio: physical pixels per logical pixel.
	pixel_ratio:    f64,
	// Where the mouse is, in the map's logical pixels and in the controls'
	// points.
	cursor:         mln_engine.Screen_Coordinate,
	cursor_points:  [2]f32,
	// The mouse buttons and touches that went down on the map.
	buttons:        bit_set[Mouse_Button],
	touches:        mln_style.Sorted_Set(u32), // Owned.
	modifiers:      Modifiers_State,
	// Whether the trackpad's pinch and rotation streams are under way:
	// macOS phases each apart, and the map gets one pinch of both.
	pinching:       bool,
	rotating:       bool,
	// The window's `CAMetalLayer`, made when a backend first asks for it.
	metal_layer:    Maybe(Metal_Layer), // Owned.
}

// Closes the window.
@(private = "file")
open_destroy :: proc(self: ^Open) {
	support.arc_release(self.window)
	support.arc_release(self.inbox)
	controls_input_destroy(&self.controls_input)
	mln_style.sorted_set_destroy(&self.touches)
	if layer, ok := &self.metal_layer.?; ok {
		metal_layer_destroy(layer)
	}
	self^ = {}
}

// The window's `CAMetalLayer`, which the backend presents to. The caller frees
// it with `metal_layer_destroy`; the error text lives in temp memory.
@(private = "file", require_results)
open_metal_layer :: proc(self: ^Open) -> (layer: Metal_Layer, err: Maybe(string)) {
	if made, ok := &self.metal_layer.?; ok {
		return metal_layer_clone(made), nil
	}
	layer = metal_layer_make(self.window) or_return
	self.metal_layer = metal_layer_clone(&layer)
	return layer, nil
}

@(private = "file", require_results)
open_logical :: proc(self: ^Open, position: Physical_Position) -> mln_engine.Screen_Coordinate {
	return {position.x / self.pixel_ratio, position.y / self.pixel_ratio}
}

// Whether `position` is over one of the controls.
@(private = "file", require_results)
open_over_controls :: proc(self: ^Open, position: Physical_Position) -> bool {
	scale := window_scale_factor(self.window)
	return over_controls(self.controls_input.ui, f32(position.x / scale), f32(position.y / scale))
}

// The controls' input so far, for the render thread.
@(private = "file")
open_send_ui_input :: proc(self: ^Open) {
	input := controls_input_take(&self.controls_input, self.window)
	update_viewport_info(&input, self.window)
	inbox_send(self.inbox, Message_Ui(input))
}

@(private = "file")
open_input :: proc(self: ^Open, input: mln_engine.Input) {
	inbox_send(self.inbox, Message_Input{input = input, at = mln_style.clock_now(nil)})
}

// One of the trackpad's two streams, as part of a pinch of both: each
// update zooms by `scale` and turns the fingers `rotation` degrees
// clockwise around the cursor, and the last stream to end ends the
// pinch.
@(private = "file")
open_trackpad :: proc(self: ^Open, rotating: bool, scale: f64, rotation: f64, phase: Touch_Phase) {
	active := self.pinching || self.rotating
	// A pinch that begins over the controls isn't the map's.
	over := egui_over(self.controls_input.ui, self.cursor_points)
	stream := &self.rotating if rotating else &self.pinching
	switch phase {
	case .Started:
		if over && !active {
			return
		}
		stream^ = true
	case .Moved:
		if !stream^ {
			return
		}
	case .Ended, .Cancelled:
		if !stream^ {
			return
		}
		stream^ = false
		if self.pinching || self.rotating {
			return
		}
		if phase == .Ended {
			open_input(self, mln_engine.Input_Delta_End{})
		} else {
			open_input(self, mln_engine.Input_Delta_Cancel{})
		}
		return
	}
	open_input(
		self,
		mln_engine.Input_Delta {
			anchor = self.cursor,
			discrete = false,
			pan = {},
			zoom = support.log2(scale),
			bearing = -rotation,
			pitch = 0,
		},
	)
}

@(private = "file", require_results)
egui_over :: proc(ctx: ^Ui_Context, at: [2]f32) -> bool {
	return over_controls(ctx, at.x, at.y)
}

// What held keys do: Ctrl rotates and tilts on a drag, and Shift zooms to a
// box on a drag and out on a double click.
@(private = "file", require_results)
key_modes :: proc(state: Modifiers_State) -> mln_engine.Modes {
	return {rotate = .Control in state, box_zoom = .Shift in state, zoom_out = .Shift in state}
}

// The recognizer's pointer id for a touch: the mouse is 0.
@(private = "file", require_results)
touch_id :: proc(id: u64) -> u32 {
	return u32(id % u64(max(u32))) + 1
}

// What the render thread runs over: `view__run`'s argument, and where to say
// that it ended.
@(private = "file")
Render_Thread :: struct {
	launch: Launch, // Owned, until `view__run` takes it.
	proxy:  Event_Loop_Proxy, // Owned.
}

// Frees what the thread did not take.
@(private = "file")
render_thread_destroy :: proc(self: ^Render_Thread) {
	launch_destroy(&self.launch)
	event_loop_proxy_destroy(&self.proxy)
	self^ = {}
}

// The render thread's body.
@(private = "file")
render_thread_run :: proc(self: ^Render_Thread) {
	launch := self.launch
	self.launch = {}
	ended: User_Event_Ended
	if message, failed := view__run(launch).?; failed {
		ended.error = strings.clone(message, support.process_allocator())
	}
	_ = event_loop_proxy_send_event(&self.proxy, ended)
}

// The event loop runs: opens the window and starts the render thread, once.
@(private)
host_resumed :: proc(self: ^Host, event_loop: ^Active_Event_Loop) {
	context.allocator = support.process_allocator()
	start, ok := self.start.?
	if !ok {
		return
	}
	self.start = nil
	args, settings := start.args, start.settings
	attributes := Window_Attributes {
		title      = "mln-rs",
		inner_size = WINDOW_SIZE,
		fullscreen = args.fullscreen,
		// A benchmark's frames keep the size the paths were made for.
		resizable  = args.benchmark == nil,
	}
	window, window_err := active_event_loop_create_window(event_loop, attributes)
	if message, failed := window_err.?; failed {
		fmt.eprintfln("failed to initialize window: %s", message)
		active_event_loop_exit(event_loop)
		return
	}
	pixel_ratio := window_scale_factor(window)
	// A frame per refresh of the display the window opens on.
	refresh_hz := 60.0
	if mhz, has_rate := window_refresh_rate_millihertz(window); has_rate {
		refresh_hz = f64(mhz) / 1000
	}
	inbox := inbox_create()
	ui := ui_context_create()
	controls_input := controls_input_make(support.arc_clone(ui), f32(window_scale_factor(window)))
	// Benchmark frames don't wait for the display.
	pacer: Maybe(Frame_Pacer_Result)
	if args.benchmark == nil {
		value, err := frame_pacer(window)
		pacer = Frame_Pacer_Result{value, mln_style.error_clone(err)}
	}
	frame_interval, _ := support.duration_try_from_secs_f64(1 / support.max_num(refresh_hz, 1))
	launch := Launch {
		frame_pacer    = pacer,
		ui             = ui,
		args           = args,
		settings       = settings,
		pixel_ratio    = pixel_ratio,
		size           = window_inner_size(window),
		frame_interval = frame_interval,
		start          = mln_style.clock_now(nil),
		inbox          = support.arc_clone(inbox),
		proxy          = event_loop_proxy_clone(&self.proxy),
	}
	when ODIN_OS != .Darwin {
		launch.window = support.arc_clone(window)
	}
	self.open = Open {
		window         = window,
		inbox          = inbox,
		controls_input = controls_input,
		pixel_ratio    = pixel_ratio,
		touches        = mln_style.sorted_set_make(u32, nil),
	}
	open_send_ui_input(&self.open.?)

	render := Render_Thread {
		launch = launch,
		proxy  = event_loop_proxy_clone(&self.proxy),
	}
	thread, spawn_err := mln_engine.builder_spawn(
		mln_engine.builder("render"),
		support.job_make(render, render_thread_run, render_thread_destroy),
	)
	if spawn_err != platform.NO_ERROR {
		message := strings.builder_make()
		strings.write_string(&message, "failed to start the render thread: ")
		support.write_rust_os_error(&message, i32(spawn_err))
		self.failure = strings.to_string(message)
		active_event_loop_exit(event_loop)
		return
	}
	mln_engine.join_handle_destroy(&thread) // The thread runs alone.
}

// Something happened to the window. Takes ownership of `event`.
@(private)
host_window_event :: proc(self: ^Host, event: Window_Event) {
	context.allocator = support.process_allocator()
	event := event
	defer window_event_destroy(&event)
	if self.open == nil {
		return
	}
	open := &self.open.?
	response := controls_input_on_window_event(&open.controls_input, open.window, &event)
	if response.repaint {
		open_send_ui_input(open)
	}
	ui := open.controls_input.ui
	switch event in event {
	// The render thread drops the map, then says it has ended.
	case Window_Event_Close_Requested:
		inbox_send(open.inbox, Message_Close{})
	case Window_Event_Resized:
		inbox_send(open.inbox, Message_Resized(event))
	case Window_Event_Scale_Factor_Changed:
		open.pixel_ratio = event.scale_factor
		inbox_send(open.inbox, Message_Scale_Factor(event.scale_factor))
	case Window_Event_Focused:
		focused := bool(event)
		if !focused {
			// Drags and keys the window can't see the end of end here.
			buttons := open.buttons
			open.buttons = {}
			if buttons != {} {
				open_input(open, mln_engine.Input_Pointer_Cancel{id = 0})
			}
			for id in mln_style.sorted_set_iter(&open.touches) {
				open_input(open, mln_engine.Input_Pointer_Cancel{id = id})
			}
			mln_style.sorted_set_clear(&open.touches)
			open.modifiers = {}
			open_input(open, mln_engine.Modes{})
		}
		inbox_send(open.inbox, Message_Focused{focused = focused})
	case Window_Event_Modifiers_Changed:
		open.modifiers = Modifiers_State(event)
		open_input(open, key_modes(open.modifiers))
	case Window_Event_Keyboard_Input:
		if event.is_synthetic || response.consumed {
			break
		}
		if code, ok := event.event.physical_key.?; ok {
			inbox_send(
				open.inbox,
				Message_Key {
					code = code,
					pressed = event.event.state == .Pressed,
					repeat = event.event.repeat,
					modifiers = open.modifiers,
					at = mln_style.clock_now(nil),
				},
			)
		}
	case Window_Event_Cursor_Moved:
		position := event.position
		open.cursor = open_logical(open, position)
		scale := window_scale_factor(open.window)
		open.cursor_points = {f32(position.x / scale), f32(position.y / scale)}
		if open.buttons != {} || !open_over_controls(open, position) {
			open_input(open, mln_engine.Input_Pointer_Move{id = 0, position = open.cursor})
		}
	// The left button drags, the right one rotates and tilts, and the
	// others mean nothing to the map.
	case Window_Event_Mouse_Input:
		drag_action: mln_engine.Drag_Action
		#partial switch event.button {
		case .Left:
			drag_action = .Pan
		case .Right:
			drag_action = .Rotate
		case:
			return
		}
		position := open.cursor
		switch event.state {
		case .Pressed:
			if !egui_over(ui, open.cursor_points) {
				open.buttons += {event.button}
				open_input(
					open,
					mln_engine.Input_Pointer_Down {
						id = 0,
						kind = .Mouse,
						position = position,
						drag_action = drag_action,
						flags = {},
					},
				)
			}
		case .Released:
			if event.button in open.buttons {
				open.buttons -= {event.button}
				open_input(open, mln_engine.Input_Pointer_Up{id = 0, position = position})
			}
		}
	// A positive y scrolls up, which zooms in. Line deltas are a
	// wheel's detents, a third of a level each, eased; pixel deltas a
	// trackpad's or a precise wheel's scrolling, 1/300 level a pixel.
	case Window_Event_Mouse_Wheel:
		discrete: bool
		zoom: f64
		switch delta in event.delta {
		case Mouse_Scroll_Delta_Line_Delta:
			discrete, zoom = true, f64(delta.y) / 3
		case Mouse_Scroll_Delta_Pixel_Delta:
			discrete, zoom = false, delta.y / open.pixel_ratio / 300
		}
		if zoom != 0 && !egui_over(ui, open.cursor_points) {
			inbox_send(
				open.inbox,
				Message_Wheel{anchor = open.cursor, discrete = discrete, zoom = zoom, at = mln_style.clock_now(nil)},
			)
		}
	case Touch:
		id := touch_id(event.id)
		position := open_logical(open, event.location)
		switch event.phase {
		case .Started:
			if !open_over_controls(open, event.location) {
				mln_style.sorted_set_insert(&open.touches, id)
				open_input(
					open,
					mln_engine.Input_Pointer_Down {
						id = id,
						kind = .Touch,
						position = position,
						drag_action = .Pan,
						flags = mln_engine.pointer_flags_for_kind(.Touch),
					},
				)
			}
		case .Moved:
			if mln_style.sorted_set_contains(&open.touches, id) {
				open_input(open, mln_engine.Input_Pointer_Move{id = id, position = position})
			}
		case .Ended:
			if mln_style.sorted_set_remove(&open.touches, id) {
				open_input(open, mln_engine.Input_Pointer_Up{id = id, position = position})
			}
		case .Cancelled:
			if mln_style.sorted_set_remove(&open.touches, id) {
				open_input(open, mln_engine.Input_Pointer_Cancel{id = id})
			}
		}
	// macOS's trackpad magnify and rotate. The rotation turns
	// counterclockwise.
	case Window_Event_Pinch_Gesture:
		open_trackpad(open, false, math.exp(event.delta), 0, event.phase)
	case Window_Event_Rotation_Gesture:
		open_trackpad(open, true, 1, -f64(event.delta), event.phase)
	// The render thread draws when it has something new, which the controls'
	// input is.
	case Window_Event_Cursor_Left:
	case Window_Event_Redraw_Requested:
	}
}

// The render thread asks something of the window. Takes ownership of `event`.
@(private)
host_user_event :: proc(self: ^Host, event_loop: ^Active_Event_Loop, event: User_Event) {
	context.allocator = support.process_allocator()
	event := event
	defer user_event_destroy(&event)
	if self.open == nil {
		return
	}
	open := &self.open.?
	switch &asked in event {
	case User_Event_Make_Layer:
		layer, err := open_metal_layer(open)
		result := Metal_Layer_Result {
			value = layer,
		}
		if message, failed := err.?; failed {
			result.err = strings.clone(message)
		}
		_ = support.sender_send(support.Sender(Metal_Layer_Result)(asked), result)
	case User_Event_Set_Title:
		window_set_title(open.window, string(asked))
	case User_Event_Notch:
		perform_notch()
	case User_Event_Ui:
		output := (^Platform_Output)(asked)
		platform_output := output^
		output^ = {}
		controls_input_handle_platform_output(&open.controls_input, open.window, platform_output)
	case User_Event_Request_Size:
		// A size that is applied at once comes back here and not as a
		// `Window_Event_Resized`.
		if size, ok := window_request_inner_size(open.window, Logical_Size(f64)(asked)); ok {
			inbox_send(open.inbox, Message_Resized(size))
		}
	case User_Event_Ended:
		self.failure = asked.error
		asked.error = nil
		active_event_loop_exit(event_loop)
	}
}
