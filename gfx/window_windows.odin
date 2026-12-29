package mln_gfx

import win32 "core:sys/windows"
import raw_window_handle "mln:third_party/raw_window_handle"

// Whether the Win32 window `handle` is neither minimized nor of an empty client area. A
// window that the queries fail for, such as a destroyed one, has none.
@(private)
win32_has_area :: proc(handle: raw_window_handle.Win32_Window_Handle) -> bool {
	hwnd := win32.HWND(uintptr(handle.hwnd))
	rect: win32.RECT
	if win32.IsIconic(hwnd) || !win32.GetClientRect(hwnd, &rect) {
		return false
	}
	return rect.right > rect.left && rect.bottom > rect.top
}
