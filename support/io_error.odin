package mln_support

import "base:runtime"
import "core:io"
import "core:os"
import "core:strings"
import "core:sys/posix"

// Writes the C library's text for `code`, then ` (os error <code>)`, as Rust
// prints an `io::Error`: `No such file or directory (os error 2)`, `Unknown
// error: 200 (os error 200)`.
write_rust_os_error :: proc(b: ^strings.Builder, code: i32) {
	buf: [128]u8
	// An unknown code gives a positive result, and still leaves its text.
	if i32(posix.strerror_r(posix.Errno(code), raw_data(buf[:]), len(buf))) >= 0 {
		strings.write_string(b, string(cstring(raw_data(buf[:]))))
	}
	strings.write_string(b, " (os error ")
	strings.write_int(b, int(code))
	strings.write_byte(b, ')')
}

// Writes `err` in the words that Rust's `io::Error` has for the same failure;
// nothing for nil. An error that carries an `errno` prints as
// `write_rust_os_error` prints it. `core:os` folds codes into portable errors,
// which print as the most likely code (`.Permission_Denied` as `EACCES`, though
// `EPERM` folds into it too; `.Not_Exist` as `ENOENT`). `.EOF` and
// `.Unexpected_EOF` read `failed to fill whole buffer`, `.Short_Write` `failed
// to write whole buffer`, a bad seek `invalid seek to a negative or overflowing
// position` and `.Invalid_Path` `file name contained an unexpected NUL byte`.
// Any other error prints `os.error_string`'s text.
write_rust_io_error :: proc(b: ^strings.Builder, err: os.Error) {
	if err == nil {
		return
	}
	if code, ok := os_error_errno(err); ok {
		write_rust_os_error(b, code)
		return
	}
	#partial switch e in err {
	case os.General_Error:
		if e == .Invalid_Path {
			strings.write_string(b, "file name contained an unexpected NUL byte")
			return
		}
	case io.Error:
		#partial switch e {
		case .EOF, .Unexpected_EOF:
			strings.write_string(b, "failed to fill whole buffer")
			return
		case .Short_Write:
			strings.write_string(b, "failed to write whole buffer")
			return
		case .Invalid_Whence, .Invalid_Offset:
			strings.write_string(b, "invalid seek to a negative or overflowing position")
			return
		}
	}
	strings.write_string(b, os.error_string(err))
}

// The `errno` behind an error of `core:os`, which folds the common codes
// into portable errors (core:os's `_get_platform_error`, inverted).
@(private = "file")
os_error_errno :: proc(err: os.Error) -> (code: i32, ok: bool) {
	switch e in err {
	case os.General_Error:
		#partial switch e {
		case .Exist:
			return i32(posix.Errno.EEXIST), true
		case .Not_Exist:
			return i32(posix.Errno.ENOENT), true
		case .Timeout:
			return i32(posix.Errno.ETIMEDOUT), true
		case .Broken_Pipe:
			return i32(posix.Errno.EPIPE), true
		case .Invalid_File:
			return i32(posix.Errno.EBADF), true
		case .Is_Dir:
			return i32(posix.Errno.EISDIR), true
		}
	case runtime.Allocator_Error:
		if e == .Out_Of_Memory {
			return i32(posix.Errno.ENOMEM), true
		}
	case io.Error:
		#partial switch e {
		case .Permission_Denied:
			return i32(posix.Errno.EACCES), true
		case .Unsupported:
			return i32(posix.Errno.ENOSYS), true
		}
	case os.Platform_Error:
		return i32(e), true
	}
	return 0, false
}
