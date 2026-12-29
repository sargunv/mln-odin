package mln_third_party_raw_window_handle

import "core:strings"

// Something with a display handle, such as a windowing system's connection to
// its display server. Graphics libraries take one to reach the platform's
// display.
//
// An implementation embeds it and finds itself with `container_of`. The vtable
// of an interface that extends it embeds `Has_Display_Handle_VTable` with
// `using`, passes its own interface pointer as the `^Has_Display_Handle`, and
// its implementations cast it back to that interface.
Has_Display_Handle :: struct {
	vtable: ^Has_Display_Handle_VTable,
}

Has_Display_Handle_VTable :: struct {
	// The handle is valid while the implementation lives. An inactive
	// application returns an error.
	display_handle: proc(h: ^Has_Display_Handle) -> (handle: Display_Handle, err: Handle_Error),
}

has_display_handle_display_handle :: proc(h: ^Has_Display_Handle) -> (handle: Display_Handle, err: Handle_Error) {
	return h.vtable.display_handle(h)
}

// A handle to the display controller of a windowing system. It borrows the
// platform's handle: valid while the display it came from is.
Display_Handle :: struct {
	raw: Raw_Display_Handle,
}

// Writes `DisplayHandle(<raw handle>)`.
display_handle_debug_format :: proc(b: ^strings.Builder, h: ^Display_Handle) {
	strings.write_string(b, "DisplayHandle(")
	raw_display_handle_debug_format(b, &h.raw)
	strings.write_byte(b, ')')
}

// The handle itself.
display_handle_display_handle :: proc(h: ^Display_Handle) -> (handle: Display_Handle, err: Handle_Error) {
	return h^, .None
}

// Something with a window handle, such as a windowing system's window. Graphics
// libraries take one to draw into the window, and must keep it while they use
// the window, so that the window isn't deleted under them.
//
// An implementation embeds it and finds itself with `container_of`. The vtable
// of an interface that extends it embeds `Has_Window_Handle_VTable` with
// `using`, passes its own interface pointer as the `^Has_Window_Handle`, and
// its implementations cast it back to that interface.
Has_Window_Handle :: struct {
	vtable: ^Has_Window_Handle_VTable,
}

Has_Window_Handle_VTable :: struct {
	// The handle is valid while the implementation lives. An inactive
	// application returns an error.
	window_handle: proc(h: ^Has_Window_Handle) -> (handle: Window_Handle, err: Handle_Error),
}

has_window_handle_window_handle :: proc(h: ^Has_Window_Handle) -> (handle: Window_Handle, err: Handle_Error) {
	return h.vtable.window_handle(h)
}

// A handle to a window. It borrows the platform's handle: its pointers are valid
// while the window it came from is. A window id (an XID, or the id of a web
// canvas) may outlive its window.
Window_Handle :: struct {
	raw: Raw_Window_Handle,
}

// Writes `WindowHandle(<raw handle>)`.
window_handle_debug_format :: proc(b: ^strings.Builder, h: ^Window_Handle) {
	strings.write_string(b, "WindowHandle(")
	raw_window_handle_debug_format(b, &h.raw)
	strings.write_byte(b, ')')
}

// The handle itself.
window_handle_window_handle :: proc(h: ^Window_Handle) -> (handle: Window_Handle, err: Handle_Error) {
	return h^, .None
}
