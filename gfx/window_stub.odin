#+build !windows
package mln_gfx

import raw_window_handle "mln:third_party/raw_window_handle"

// A Win32 window's handle says nothing on another system.
@(private)
win32_has_area :: proc(handle: raw_window_handle.Win32_Window_Handle) -> bool {
	return true
}
