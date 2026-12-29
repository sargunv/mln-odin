package mln_third_party_raw_window_handle

import "core:strings"

// Raw display handle for Windows.
//
// It can be used regardless of Windows window backend.
Windows_Display_Handle :: struct {}

windows_display_handle_debug_format :: proc(b: ^strings.Builder, h: Windows_Display_Handle) {
	strings.write_string(b, "WindowsDisplayHandle")
}

// A Windows-based display handle. It borrows nothing.
DISPLAY_HANDLE_WINDOWS :: Display_Handle {
	raw = Windows_Display_Handle{},
}

// Raw window handle for Win32.
Win32_Window_Handle :: struct {
	// A Win32 `HWND` handle. Never 0.
	hwnd:      int,
	// The `GWLP_HINSTANCE` associated with this type's `HWND`, or 0.
	hinstance: int,
}

win32_window_handle_debug_format :: proc(b: ^strings.Builder, h: Win32_Window_Handle) {
	strings.write_string(b, "Win32WindowHandle { hwnd: ")
	strings.write_int(b, h.hwnd)
	strings.write_string(b, ", hinstance: ")
	write_debug_maybe_nonzero(b, i64(h.hinstance))
	strings.write_string(b, " }")
}

// Raw window handle for WinRT.
Win_Rt_Window_Handle :: struct {
	// A WinRT `CoreWindow` handle.
	core_window: rawptr, // Borrowed: valid while the host keeps the window; never nil.
}

win_rt_window_handle_debug_format :: proc(b: ^strings.Builder, h: Win_Rt_Window_Handle) {
	strings.write_string(b, "WinRtWindowHandle { core_window: ")
	write_debug_pointer(b, h.core_window)
	strings.write_string(b, " }")
}
