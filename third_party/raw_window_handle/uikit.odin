package mln_third_party_raw_window_handle

import "core:strings"

// Raw display handle for UIKit.
Ui_Kit_Display_Handle :: struct {}

ui_kit_display_handle_debug_format :: proc(b: ^strings.Builder, h: Ui_Kit_Display_Handle) {
	strings.write_string(b, "UiKitDisplayHandle")
}

// A UiKit-based display handle. It borrows nothing.
DISPLAY_HANDLE_UIKIT :: Display_Handle {
	raw = Ui_Kit_Display_Handle{},
}

// Raw window handle for UIKit.
//
// Note that `UIView` can only be accessed from the main thread of the
// application.
//
// # Example
//
// Getting the view from a `Window_Handle`:
//
//     handle: Window_Handle // Get the window handle from somewhere else
//     switch v in handle.raw {
//     case Ui_Kit_Window_Handle:
//         // The pointer came from `Window_Handle`, which ensures that the
//         // `Ui_Kit_Window_Handle` contains a valid pointer to an `UIView`.
//         ui_view := v.ui_view
//         // Do something with the UIView here.
//     case ...:
//     }
Ui_Kit_Window_Handle :: struct {
	// A pointer to an `UIView` object.
	ui_view:            rawptr, // Borrowed: valid while the host keeps the window; never nil.
	// A pointer to an `UIViewController` object, if the view has one.
	ui_view_controller: rawptr, // Borrowed: valid while the host keeps the window; nil if there is none.
}

ui_kit_window_handle_debug_format :: proc(b: ^strings.Builder, h: Ui_Kit_Window_Handle) {
	strings.write_string(b, "UiKitWindowHandle { ui_view: ")
	write_debug_pointer(b, h.ui_view)
	strings.write_string(b, ", ui_view_controller: ")
	write_debug_maybe_pointer(b, h.ui_view_controller)
	strings.write_string(b, " }")
}
