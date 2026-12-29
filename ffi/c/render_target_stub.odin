#+build !windows
package mln_ffi_c

import "base:runtime"
import mln_style "mln:style"

// Why there is no target of a Win32 window: the platform has none.
@(private, require_results)
win32_window :: proc(size: mln_style.Size, window: rawptr, allocator: runtime.Allocator) -> Target {
	return "this platform has no Win32 windows"
}
