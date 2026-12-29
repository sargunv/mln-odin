#+build !windows
package mln_gfx

import "base:runtime"
import raw_window_handle "mln:third_party/raw_window_handle"

// No window of another system asks for a module instance.
@(private, require_results)
win32_with_hinstance :: proc(window: ^Window, allocator: runtime.Allocator) -> ^Window {
	return window
}

// A Win32 window's handle says nothing on another system.
@(private)
win32_has_area :: proc(handle: raw_window_handle.Win32_Window_Handle) -> bool {
	return true
}
