package mln_ffi_c

import "base:runtime"
import win32 "core:sys/windows"
import mln_engine "mln:engine"
import mln_style "mln:style"
import raw_window_handle "mln:third_party/raw_window_handle"

// A Win32 window's target, with the module that owns the window, which Vulkan
// asks for. Returns memory from `allocator`, which any thread may free to; free
// it with `target_destroy`.
@(private, require_results)
win32_window :: proc(size: mln_style.Size, window: rawptr, allocator: runtime.Allocator) -> Target {
	handle := raw_window_handle.Win32_Window_Handle {
		hwnd      = int(uintptr(window)),
		// A plain query of the host's window.
		hinstance = int(win32.GetWindowLongPtrW(win32.HWND(window), win32.GWLP_HINSTANCE)),
	}
	host := host_window_create(handle, raw_window_handle.Windows_Display_Handle{}, allocator)
	return Target_Surface{size = size, kind = .Win32, surface = mln_engine.device_surface_window(host)}
}
