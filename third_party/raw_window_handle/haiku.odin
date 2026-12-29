package mln_third_party_raw_window_handle

import "core:strings"

// Raw display handle for Haiku.
Haiku_Display_Handle :: struct {}

haiku_display_handle_debug_format :: proc(b: ^strings.Builder, h: Haiku_Display_Handle) {
	strings.write_string(b, "HaikuDisplayHandle")
}

// A Haiku-based display handle. It borrows nothing.
DISPLAY_HANDLE_HAIKU :: Display_Handle {
	raw = Haiku_Display_Handle{},
}

// Raw window handle for Haiku.
Haiku_Window_Handle :: struct {
	// A pointer to a BWindow object
	b_window:        rawptr, // Borrowed: valid while the host keeps the window; never nil.
	// A pointer to a BDirectWindow object that might be null
	b_direct_window: rawptr, // Borrowed: valid while the host keeps the window; nil if there is none.
}

haiku_window_handle_debug_format :: proc(b: ^strings.Builder, h: Haiku_Window_Handle) {
	strings.write_string(b, "HaikuWindowHandle { b_window: ")
	write_debug_pointer(b, h.b_window)
	strings.write_string(b, ", b_direct_window: ")
	write_debug_maybe_pointer(b, h.b_direct_window)
	strings.write_string(b, " }")
}
