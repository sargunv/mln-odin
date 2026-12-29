package mln_gfx

import win32 "core:sys/windows"

// Closes the NT handle that a video frame owns.
@(private)
close_shared_handle :: proc(handle: Shared_Handle) {
	win32.CloseHandle(win32.HANDLE(uintptr(handle)))
}
