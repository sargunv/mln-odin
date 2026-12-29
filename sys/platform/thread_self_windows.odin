package mln_sys_platform

import win32 "core:sys/windows"
import "core:unicode/utf8"

// Names the calling thread, for debuggers and `thread_name`.
thread_set_name :: proc(name: string) {
	// Not from temp memory, which a worker resets only after its first turn. A longer
	// name isn't set.
	wide: [128]u16
	win32.SetThreadDescription(win32.GetCurrentThread(), win32.utf8_to_wstring(wide[:], name))
}

// The calling thread's name, as much of it as `buf` has room for; empty for one
// without a name.
@(require_results)
thread_name :: proc(buf: ^[64]u8) -> string {
	wide: win32.PWSTR
	if !win32.SUCCEEDED(win32.GetThreadDescription(win32.GetCurrentThread(), &wide)) {
		return ""
	}
	defer win32.LocalFree(rawptr(wide))
	narrow: [512]u8
	name := win32.wstring_to_utf8(narrow[:], wide)
	for len(name) > len(buf) {
		_, last := utf8.decode_last_rune(name)
		name = name[:len(name) - last]
	}
	return string(buf[:copy(buf[:], name)])
}

// How soon the system runs the calling thread when it is ready to run: ahead of
// normal threads for `display`.
thread_set_priority :: proc(display: bool) {
	win32.SetThreadPriority(
		win32.GetCurrentThread(),
		win32.THREAD_PRIORITY_ABOVE_NORMAL if display else win32.THREAD_PRIORITY_NORMAL,
	)
}
