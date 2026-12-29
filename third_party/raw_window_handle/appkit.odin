package mln_third_party_raw_window_handle

import "core:strings"

// Raw display handle for AppKit.
App_Kit_Display_Handle :: struct {}

app_kit_display_handle_debug_format :: proc(b: ^strings.Builder, h: App_Kit_Display_Handle) {
	strings.write_string(b, "AppKitDisplayHandle")
}

// An AppKit-based display handle. It borrows nothing.
DISPLAY_HANDLE_APPKIT :: Display_Handle {
	raw = App_Kit_Display_Handle{},
}

// Raw window handle for AppKit.
//
// Note that `NSView` can only be accessed from the main thread of the
// application.
//
// # Example
//
// Getting the view from a `Window_Handle`:
//
//     handle: Window_Handle // Get the window handle from somewhere else
//     switch v in handle.raw {
//     case App_Kit_Window_Handle:
//         // The pointer came from `Window_Handle`, which ensures that the
//         // `App_Kit_Window_Handle` contains a valid pointer to an `NSView`.
//         ns_view := (^NS.View)(v.ns_view)
//         // Do something with the NSView here, like getting the `NSWindow`
//     case ...:
//     }
App_Kit_Window_Handle :: struct {
	// A pointer to an `NSView` object.
	ns_view: rawptr, // Borrowed: valid while the host keeps the window; never nil.
}

app_kit_window_handle_debug_format :: proc(b: ^strings.Builder, h: App_Kit_Window_Handle) {
	strings.write_string(b, "AppKitWindowHandle { ns_view: ")
	write_debug_pointer(b, h.ns_view)
	strings.write_string(b, " }")
}
