#+build darwin, linux, freebsd, openbsd, netbsd
package mln_sys_platform

import "core:strings"
import "core:sys/posix"

@(private)
CODE_EXIST :: i32(posix.Errno.EEXIST)
@(private)
CODE_NOT_EXIST :: i32(posix.Errno.ENOENT)
@(private)
CODE_TIMEOUT :: i32(posix.Errno.ETIMEDOUT)
@(private)
CODE_BROKEN_PIPE :: i32(posix.Errno.EPIPE)
@(private)
CODE_INVALID_FILE :: i32(posix.Errno.EBADF)
@(private)
CODE_IS_DIR :: i32(posix.Errno.EISDIR)
@(private)
CODE_OUT_OF_MEMORY :: i32(posix.Errno.ENOMEM)
@(private)
CODE_PERMISSION_DENIED :: i32(posix.Errno.EACCES)
@(private)
CODE_UNSUPPORTED :: i32(posix.Errno.ENOSYS)

// What the last system call that failed on this thread gave; undefined after one
// that succeeded.
@(require_results)
last_errno :: proc "contextless" () -> Errno {
	return Errno(posix.errno())
}

// Whether `errno` says that no file has the path.
@(require_results)
errno_is_not_found :: proc "contextless" (errno: Errno) -> bool {
	return i32(errno) == CODE_NOT_EXIST
}

when ODIN_OS == .Linux && ODIN_PLATFORM_SUBTARGET != .Android {
	foreign import libc "system:c"

	@(private = "file", default_calling_convention = "c")
	foreign libc {
		// POSIX's function: `strerror_r` itself is GNU's, which returns the text and
		// may leave the buffer as it was.
		@(link_name = "__xpg_strerror_r")
		strerror_r :: proc(code: posix.Errno, buffer: [^]u8, length: uint) -> posix.Errno ---
	}
} else {
	@(private = "file")
	strerror_r :: proc "contextless" (code: posix.Errno, buffer: [^]u8, length: uint) -> posix.Errno {
		return posix.strerror_r(code, buffer, length)
	}
}

// Writes the C library's text for `code` to `b`: `No such file or directory` for
// 2, `Unknown error: 200` for 200 on macOS.
write_errno_text :: proc(b: ^strings.Builder, code: i32) {
	buf: [128]u8
	// An unknown code gives a positive result, and still leaves its text.
	if i32(strerror_r(posix.Errno(code), raw_data(buf[:]), len(buf))) >= 0 {
		strings.write_string(b, string(cstring(raw_data(buf[:]))))
	}
}
