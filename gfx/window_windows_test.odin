#+build windows
#+test
#+private file
package mln_gfx

import win32 "core:sys/windows"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import raw_window_handle "mln:third_party/raw_window_handle"

// A window of `hwnd`, which gives no module instance.
Bare_Window :: struct {
	using arc: support.Arc,
	window:    Window,
	hwnd:      int,
}

bare_window_vtable := Window_VTable {
	window_handle = proc(
		h: ^raw_window_handle.Has_Window_Handle,
	) -> (
		handle: raw_window_handle.Window_Handle,
		err: raw_window_handle.Handle_Error,
	) {
		self := container_of((^Window)(h), Bare_Window, "window")
		if self.hwnd == 0 {
			return {}, .Unavailable
		}
		return {raw = raw_window_handle.Win32_Window_Handle{hwnd = self.hwnd}}, .None
	},
	display_handle = proc(
		h: ^raw_window_handle.Has_Display_Handle,
	) -> (
		handle: raw_window_handle.Display_Handle,
		err: raw_window_handle.Handle_Error,
	) {
		return raw_window_handle.DISPLAY_HANDLE_WINDOWS, .None
	},
}

bare_window :: proc(hwnd: int) -> ^Window {
	self := support.arc_create(Bare_Window{hwnd = hwnd}, context.allocator)
	self.window = {
		owner  = &self.arc,
		vtable = &bare_window_vtable,
	}
	return with_win32_hinstance(&self.window)
}

// A window that gives no module instance gets the one of its handle, or the process's.
@(test)
port__a_window_without_a_module_instance_gets_one :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A handle that names no window has no instance of its own.
	for hwnd in ([2]int{int(uintptr(win32.GetDesktopWindow())), max(int)}) {
		window := bare_window(hwnd)
		defer window_release(window)
		borrowed, err := window.vtable.window_handle((^raw_window_handle.Has_Window_Handle)(window))
		testing.expect_value(t, err, raw_window_handle.Handle_Error.None)
		handle, is_win32 := borrowed.raw.(raw_window_handle.Win32_Window_Handle)
		testing.expect(t, is_win32)
		testing.expect_value(t, handle.hwnd, hwnd)
		testing.expect(t, handle.hinstance != 0)
		display, display_err := window.vtable.display_handle((^raw_window_handle.Has_Display_Handle)(window))
		testing.expect_value(t, display_err, raw_window_handle.Handle_Error.None)
		_, is_windows := display.raw.(raw_window_handle.Windows_Display_Handle)
		testing.expect(t, is_windows)
	}
	unavailable := bare_window(0)
	defer window_release(unavailable)
	_, err := unavailable.vtable.window_handle((^raw_window_handle.Has_Window_Handle)(unavailable))
	testing.expect_value(t, err, raw_window_handle.Handle_Error.Unavailable)
}
