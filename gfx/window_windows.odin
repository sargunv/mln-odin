package mln_gfx

import "base:runtime"
import win32 "core:sys/windows"
import "mln:support"
import raw_window_handle "mln:third_party/raw_window_handle"

// A window whose Win32 handle has a module instance.
@(private = "file")
Window_With_Hinstance :: struct {
	using arc: support.Arc,
	window:    Window,
	inner:     ^Window, // Strong.
}

@(private = "file")
window_with_hinstance_destroy :: proc(self: ^Window_With_Hinstance) {
	window_release(self.inner)
	self.inner = nil
}

@(private = "file", rodata)
window_with_hinstance_vtable := Window_VTable {
	window_handle  = window_with_hinstance_window_handle,
	display_handle = window_with_hinstance_display_handle,
}

// Takes ownership of `window`. Returns memory from `allocator`; free it with
// `window_release`.
@(private, require_results)
win32_with_hinstance :: proc(window: ^Window, allocator: runtime.Allocator) -> ^Window {
	self := support.arc_create(Window_With_Hinstance{inner = window}, window_with_hinstance_destroy, allocator)
	self.window = {
		owner  = &self.arc,
		vtable = &window_with_hinstance_vtable,
	}
	return &self.window
}

@(private = "file")
window_with_hinstance_window_handle :: proc(
	h: ^raw_window_handle.Has_Window_Handle,
) -> (
	handle: raw_window_handle.Window_Handle,
	err: raw_window_handle.Handle_Error,
) {
	// The slot takes the `^Window` as its interface pointer (see `Window`).
	inner := container_of((^Window)(h), Window_With_Hinstance, "window").inner
	handle, err = inner.vtable.window_handle((^raw_window_handle.Has_Window_Handle)(inner))
	if window, is_win32 := &handle.raw.(raw_window_handle.Win32_Window_Handle); is_win32 && window.hinstance == 0 {
		window.hinstance = hinstance_of(win32.HWND(uintptr(window.hwnd)))
	}
	return handle, err
}

@(private = "file")
window_with_hinstance_display_handle :: proc(
	h: ^raw_window_handle.Has_Display_Handle,
) -> (
	handle: raw_window_handle.Display_Handle,
	err: raw_window_handle.Handle_Error,
) {
	inner := container_of((^Window)(h), Window_With_Hinstance, "window").inner
	return inner.vtable.display_handle((^raw_window_handle.Has_Display_Handle)(inner))
}

// The module instance of `window`, or the process's module when the window reports none.
@(private = "file")
hinstance_of :: proc(window: win32.HWND) -> int {
	if instance := win32.GetWindowLongPtrW(window, win32.GWLP_HINSTANCE); instance != 0 {
		return int(instance)
	}
	return int(uintptr(win32.GetModuleHandleW(nil)))
}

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
