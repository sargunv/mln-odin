#+test
#+private file
package mln_third_party_raw_window_handle

// Compares the texts of the handles with what the oracle printed
// (testdata/README.md).

import "core:c"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

// The oracle's cases, in its order: a name and the value it formats.
Window_Case :: struct {
	name:   string,
	handle: Raw_Window_Handle,
}

Display_Case :: struct {
	name:   string,
	handle: Raw_Display_Handle,
}

// The oracle's `window_cases`.
window_cases :: proc(allocator := context.temp_allocator) -> []Window_Case {
	return slice.clone(
		[]Window_Case {
			{"window/ui_kit", Ui_Kit_Window_Handle{ui_view = rawptr(uintptr(0x1000))}},
			{
				"window/ui_kit_with_controller",
				Ui_Kit_Window_Handle{ui_view = rawptr(uintptr(0x1000)), ui_view_controller = rawptr(uintptr(0x2000))},
			},
			{"window/app_kit", App_Kit_Window_Handle{ns_view = rawptr(uintptr(0x7f8a_1234_5670))}},
			{"window/app_kit_max_address", App_Kit_Window_Handle{ns_view = rawptr(max(uintptr))}},
			{"window/app_kit_min_address", App_Kit_Window_Handle{ns_view = rawptr(uintptr(1))}},
			{"window/orbital", Orbital_Window_Handle{window = rawptr(uintptr(0x3000))}},
			{"window/ohos_ndk", Ohos_Ndk_Window_Handle{native_window = rawptr(uintptr(0x4000))}},
			{"window/xlib", Xlib_Window_Handle{window = 0x5a0_0001}},
			{"window/xlib_with_visual", Xlib_Window_Handle{window = max(c.ulong), visual_id = 33}},
			{"window/xlib_zero", Xlib_Window_Handle{window = 0}},
			{"window/xcb", Xcb_Window_Handle{window = 1}},
			{"window/xcb_with_visual", Xcb_Window_Handle{window = max(u32), visual_id = 0x21}},
			{"window/wayland", Wayland_Window_Handle{surface = rawptr(uintptr(0x5000))}},
			{"window/drm", Drm_Window_Handle{plane = 0}},
			{"window/drm_max", Drm_Window_Handle{plane = max(u32)}},
			{"window/gbm", Gbm_Window_Handle{gbm_surface = rawptr(uintptr(0x6000))}},
			{"window/win32", Win32_Window_Handle{hwnd = 1}},
			{"window/win32_with_hinstance", Win32_Window_Handle{hwnd = -1, hinstance = max(int)}},
			{"window/win32_min", Win32_Window_Handle{hwnd = min(int), hinstance = 0x40_0000}},
			{"window/win_rt", Win_Rt_Window_Handle{core_window = rawptr(uintptr(0x7000))}},
			{"window/web", Web_Window_Handle{id = 0}},
			{"window/web_max", Web_Window_Handle{id = max(u32)}},
			{"window/web_canvas", Web_Canvas_Window_Handle{obj = rawptr(uintptr(0x8000))}},
			{"window/web_offscreen_canvas", Web_Offscreen_Canvas_Window_Handle{obj = rawptr(uintptr(0x9000))}},
			{"window/android_ndk", Android_Ndk_Window_Handle{a_native_window = rawptr(uintptr(0xa000))}},
			{"window/haiku", Haiku_Window_Handle{b_window = rawptr(uintptr(0xb000))}},
			{
				"window/haiku_with_direct_window",
				Haiku_Window_Handle{b_window = rawptr(uintptr(0xb000)), b_direct_window = rawptr(uintptr(0xc0de))},
			},
		},
		allocator,
	)
}

// The oracle's `display_cases`.
display_cases :: proc(allocator := context.temp_allocator) -> []Display_Case {
	return slice.clone(
		[]Display_Case {
			{"display/ui_kit", Ui_Kit_Display_Handle{}},
			{"display/app_kit", App_Kit_Display_Handle{}},
			{"display/orbital", Orbital_Display_Handle{}},
			{"display/ohos", Ohos_Display_Handle{}},
			{"display/xlib", Xlib_Display_Handle{display = rawptr(uintptr(0x1000)), screen = 0}},
			{"display/xlib_default_display", Xlib_Display_Handle{display = nil, screen = -1}},
			{
				"display/xlib_screen_min",
				Xlib_Display_Handle{display = rawptr(uintptr(0xffff_0000)), screen = min(c.int)},
			},
			{"display/xcb", Xcb_Display_Handle{connection = rawptr(uintptr(0x2000)), screen = 2}},
			{"display/xcb_default_connection", Xcb_Display_Handle{connection = nil, screen = max(c.int)}},
			{"display/wayland", Wayland_Display_Handle{display = rawptr(uintptr(0x3000))}},
			{"display/drm", Drm_Display_Handle{fd = 3}},
			{"display/drm_negative", Drm_Display_Handle{fd = -1}},
			{"display/gbm", Gbm_Display_Handle{gbm_device = rawptr(uintptr(0x4000))}},
			{"display/windows", Windows_Display_Handle{}},
			{"display/web", Web_Display_Handle{}},
			{"display/android", Android_Display_Handle{}},
			{"display/haiku", Haiku_Display_Handle{}},
		},
		allocator,
	)
}

// The golden lines, `<case name>\t<text>`, in the oracle's order.
Golden_Line :: struct {
	name: string,
	text: string,
}

read_golden :: proc(t: ^testing.T) -> (lines: []Golden_Line, ok: bool) {
	path := testkit.package_file("testdata/debug.txt")
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return
	}
	list := make([dynamic]Golden_Line, context.temp_allocator)
	rest := string(data)
	for line in strings.split_lines_iterator(&rest) {
		tab := strings.index_byte(line, '\t')
		if !testing.expectf(t, tab >= 0, "a golden line without a tab: %q", line) {
			return
		}
		append(&list, Golden_Line{line[:tab], line[tab + 1:]})
	}
	return list[:], true
}

// Compares `got` with the golden line at `lines[index^]`, which must carry `name`, and advances.
expect_line :: proc(t: ^testing.T, lines: []Golden_Line, index: ^int, name, got: string) {
	if !testing.expectf(t, index^ < len(lines), "no golden line left for %s", name) {
		return
	}
	line := lines[index^]
	index^ += 1
	testing.expect_value(t, line.name, name)
	text := line.text
	when size_of(c.ulong) == 4 {
		// The oracle's largest Xlib window is one of 64 bits.
		text, _ = strings.replace_all(text, "18446744073709551615", "4294967295", context.temp_allocator)
	}
	testing.expectf(t, got == text, "%s: got %q, the oracle printed %q", name, got, text)
}

@(test)
port__golden__handles_print_as_raw_window_handle :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines, ok := read_golden(t)
	if !ok {
		return
	}
	index := 0
	b := strings.builder_make(context.temp_allocator)
	windows := window_cases()
	for &w in windows {
		strings.builder_reset(&b)
		raw_window_handle_debug_format(&b, &w.handle)
		expect_line(t, lines, &index, w.name, strings.to_string(b))
	}
	displays := display_cases()
	for &d in displays {
		strings.builder_reset(&b)
		raw_display_handle_debug_format(&b, &d.handle)
		expect_line(t, lines, &index, d.name, strings.to_string(b))
	}
	// The borrowed wrappers, over a variant with fields and an empty one.
	for w in windows {
		if w.name == "window/app_kit" || w.name == "window/xlib_with_visual" {
			borrowed := Window_Handle {
				raw = w.handle,
			}
			testing.expect(t, borrowed.raw == w.handle)
			strings.builder_reset(&b)
			window_handle_debug_format(&b, &borrowed)
			name := strings.concatenate({"window_handle/", w.name[len("window/"):]}, context.temp_allocator)
			expect_line(t, lines, &index, name, strings.to_string(b))
		}
	}
	for d in displays {
		if d.name == "display/xlib" || d.name == "display/app_kit" {
			borrowed := Display_Handle {
				raw = d.handle,
			}
			testing.expect(t, borrowed.raw == d.handle)
			strings.builder_reset(&b)
			display_handle_debug_format(&b, &borrowed)
			name := strings.concatenate({"display_handle/", d.name[len("display/"):]}, context.temp_allocator)
			expect_line(t, lines, &index, name, strings.to_string(b))
		}
	}
	// The `Display_Handle`s of the platforms whose display handle names nothing.
	Constant :: struct {
		name:   string,
		handle: Display_Handle,
	}
	constants := [?]Constant {
		{"display_handle/android()", DISPLAY_HANDLE_ANDROID},
		{"display_handle/appkit()", DISPLAY_HANDLE_APPKIT},
		{"display_handle/haiku()", DISPLAY_HANDLE_HAIKU},
		{"display_handle/ohos()", DISPLAY_HANDLE_OHOS},
		{"display_handle/orbital()", DISPLAY_HANDLE_ORBITAL},
		{"display_handle/uikit()", DISPLAY_HANDLE_UIKIT},
		{"display_handle/web()", DISPLAY_HANDLE_WEB},
		{"display_handle/windows()", DISPLAY_HANDLE_WINDOWS},
	}
	for &k in constants {
		strings.builder_reset(&b)
		display_handle_debug_format(&b, &k.handle)
		expect_line(t, lines, &index, k.name, strings.to_string(b))
	}
	// Handle_Error's text.
	Error_Case :: struct {
		name: string,
		err:  Handle_Error,
	}
	for e in ([?]Error_Case{{"not_supported", .Not_Supported}, {"unavailable", .Unavailable}}) {
		strings.builder_reset(&b)
		handle_error_format(&b, e.err)
		name := strings.concatenate({"handle_error_display/", e.name}, context.temp_allocator)
		expect_line(t, lines, &index, name, strings.to_string(b))
		name = strings.concatenate({"handle_error_debug/", e.name}, context.temp_allocator)
		expect_line(t, lines, &index, name, handle_error_debug_names[e.err])
	}
	testing.expectf(t, index == len(lines), "%d golden line(s) left unchecked", len(lines) - index)
}

// A window and display that hand out their handles, or have none, as a windowing
// system implements the interfaces.
Test_Window :: struct {
	has_window_handle:  Has_Window_Handle,
	has_display_handle: Has_Display_Handle,
	window:             Raw_Window_Handle,
	display:            Raw_Display_Handle,
	gone:               bool,
}

test_window_window_handle :: proc(h: ^Has_Window_Handle) -> (handle: Window_Handle, err: Handle_Error) {
	w := container_of(h, Test_Window, "has_window_handle")
	if w.gone {
		return {}, .Unavailable
	}
	return {raw = w.window}, .None
}

test_window_display_handle :: proc(h: ^Has_Display_Handle) -> (handle: Display_Handle, err: Handle_Error) {
	w := container_of(h, Test_Window, "has_display_handle")
	if w.gone {
		return {}, .Unavailable
	}
	return {raw = w.display}, .None
}

@(rodata)
test_window_has_window_handle_vtable := Has_Window_Handle_VTable {
	window_handle = test_window_window_handle,
}

@(rodata)
test_window_has_display_handle_vtable := Has_Display_Handle_VTable {
	display_handle = test_window_display_handle,
}

test_window_make :: proc(window: Raw_Window_Handle, display: Raw_Display_Handle, gone: bool) -> Test_Window {
	return {
		has_window_handle = {&test_window_has_window_handle_vtable},
		has_display_handle = {&test_window_has_display_handle_vtable},
		window = window,
		display = display,
		gone = gone,
	}
}

@(test)
port__borrowed__interfaces_hand_out_the_implementations_handles :: proc(t: ^testing.T) {
	testkit.begin(t)
	view := App_Kit_Window_Handle {
		ns_view = rawptr(uintptr(0x7f00_0010)),
	}
	w := test_window_make(view, App_Kit_Display_Handle{}, false)
	handle, err := has_window_handle_window_handle(&w.has_window_handle)
	testing.expect_value(t, err, Handle_Error.None)
	raw := handle.raw
	app_kit, is_app_kit := raw.(App_Kit_Window_Handle)
	testing.expect(t, is_app_kit)
	testing.expect_value(t, app_kit.ns_view, rawptr(uintptr(0x7f00_0010)))
	display, display_err := has_display_handle_display_handle(&w.has_display_handle)
	testing.expect_value(t, display_err, Handle_Error.None)
	_, is_app_kit_display := display.raw.(App_Kit_Display_Handle)
	testing.expect(t, is_app_kit_display)
}

@(test)
port__borrowed__interfaces_report_an_unavailable_handle :: proc(t: ^testing.T) {
	testkit.begin(t)
	w := test_window_make(App_Kit_Window_Handle{ns_view = rawptr(uintptr(0x10))}, App_Kit_Display_Handle{}, true)
	_, err := has_window_handle_window_handle(&w.has_window_handle)
	testing.expect_value(t, err, Handle_Error.Unavailable)
	_, display_err := has_display_handle_display_handle(&w.has_display_handle)
	testing.expect_value(t, display_err, Handle_Error.Unavailable)
	b := strings.builder_make(context.temp_allocator)
	handle_error_format(&b, err)
	testing.expect_value(t, strings.to_string(b), "the underlying handle is not available")
}

@(test)
port__borrowed__wrappers_borrow_and_convert_their_raw_handle :: proc(t: ^testing.T) {
	testkit.begin(t)
	raw_window := Raw_Window_Handle(Xlib_Window_Handle{window = 7})
	window := Window_Handle {
		raw = raw_window,
	}
	testing.expect(t, window.raw == raw_window)
	testing.expect(t, (&window.raw) == &window.raw)
	testing.expect(t, (&window.raw) == &window.raw)
	testing.expect(t, window.raw == raw_window)
	again, err := window_handle_window_handle(&window)
	testing.expect_value(t, err, Handle_Error.None)
	testing.expect(t, again == window)

	raw_display := Raw_Display_Handle(Xlib_Display_Handle{display = rawptr(uintptr(0x20)), screen = 1})
	display := Display_Handle {
		raw = raw_display,
	}
	testing.expect(t, display.raw == raw_display)
	testing.expect(t, (&display.raw) == &display.raw)
	testing.expect(t, (&display.raw) == &display.raw)
	testing.expect(t, display.raw == raw_display)
	display_again, display_err := display_handle_display_handle(&display)
	testing.expect_value(t, display_err, Handle_Error.None)
	testing.expect(t, display_again == display)
}

@(test)
port__lib__constructors_leave_optional_fields_unset :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, (Ui_Kit_Window_Handle{ui_view = rawptr(uintptr(1))}).ui_view_controller, nil)
	testing.expect_value(t, (Haiku_Window_Handle{b_window = rawptr(uintptr(1))}).b_direct_window, nil)
	testing.expect_value(t, (Xlib_Window_Handle{window = 5}).visual_id, 0)
	testing.expect_value(t, (Xcb_Window_Handle{window = 5}).visual_id, 0)
	testing.expect_value(t, (Win32_Window_Handle{hwnd = 5}).hinstance, 0)
}
