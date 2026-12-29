package mln_third_party_raw_window_handle

import "core:strings"

// Raw display handle for the Redox operating system.
Orbital_Display_Handle :: struct {}

orbital_display_handle_debug_format :: proc(b: ^strings.Builder, h: Orbital_Display_Handle) {
	strings.write_string(b, "OrbitalDisplayHandle")
}

// An Orbital-based display handle. It borrows nothing.
DISPLAY_HANDLE_ORBITAL :: Display_Handle {
	raw = Orbital_Display_Handle{},
}

// Raw window handle for the Redox operating system.
Orbital_Window_Handle :: struct {
	// A pointer to an orbclient window.
	// TODO(madsmtm): I think this is a file descriptor, so perhaps it should
	// actually be an integer instead?
	window: rawptr, // Borrowed: valid while the host keeps the window; never nil.
}

orbital_window_handle_debug_format :: proc(b: ^strings.Builder, h: Orbital_Window_Handle) {
	strings.write_string(b, "OrbitalWindowHandle { window: ")
	write_debug_pointer(b, h.window)
	strings.write_string(b, " }")
}
