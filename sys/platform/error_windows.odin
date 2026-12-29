package mln_sys_platform

import "core:strings"
import win32 "core:sys/windows"

@(private)
CODE_EXIST :: i32(win32.ERROR_ALREADY_EXISTS)
@(private)
CODE_NOT_EXIST :: i32(win32.ERROR_FILE_NOT_FOUND)
@(private)
CODE_TIMEOUT :: i32(win32.ERROR_TIMEOUT)
@(private)
CODE_BROKEN_PIPE :: i32(win32.ERROR_BROKEN_PIPE)
@(private)
CODE_INVALID_FILE :: i32(win32.ERROR_INVALID_HANDLE)
@(private)
CODE_IS_DIR :: i32(win32.ERROR_ACCESS_DENIED) // what opening a directory gives
@(private)
CODE_OUT_OF_MEMORY :: i32(win32.ERROR_NOT_ENOUGH_MEMORY)
@(private)
CODE_PERMISSION_DENIED :: i32(win32.ERROR_ACCESS_DENIED)
@(private)
CODE_UNSUPPORTED :: i32(win32.ERROR_NOT_SUPPORTED)

@(private)
UNSUPPORTED :: Errno(CODE_UNSUPPORTED)

// What the last system call that failed on this thread gave; undefined after one
// that succeeded.
@(require_results)
last_errno :: proc "contextless" () -> Errno {
	return Errno(win32.GetLastError())
}

// Whether `errno` says that no file has the path.
@(require_results)
errno_is_not_found :: proc "contextless" (errno: Errno) -> bool {
	return errno == .FILE_NOT_FOUND || errno == .PATH_NOT_FOUND
}

// Writes the system's text for `code` to `b`: `The system cannot find the file
// specified.` for 2.
write_errno_text :: proc(b: ^strings.Builder, code: i32) {
	wide: [512]u16
	n := win32.FormatMessageW(
		win32.FORMAT_MESSAGE_FROM_SYSTEM | win32.FORMAT_MESSAGE_IGNORE_INSERTS,
		nil,
		win32.DWORD(code),
		0,
		&wide[0],
		len(wide),
		nil,
	)
	text, _ := win32.utf16_to_utf8(wide[:n], context.temp_allocator)
	strings.write_string(b, strings.trim_space(text))
}
