package mln_support

import "core:io"
import "core:strings"
import "mln:sys/platform"

// Writes the system's text for `code`, then ` (os error <code>)`, as Rust
// prints an `io::Error`: `No such file or directory (os error 2)`, `Unknown
// error: 200 (os error 200)`.
write_rust_os_error :: proc(b: ^strings.Builder, code: i32) {
	platform.write_errno_text(b, code)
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
// Any other error prints `platform.error_string`'s text.
write_rust_io_error :: proc(b: ^strings.Builder, err: platform.Error) {
	if err == nil {
		return
	}
	if code, ok := platform.error_code(err); ok {
		write_rust_os_error(b, code)
		return
	}
	#partial switch e in err {
	case platform.General_Error:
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
	strings.write_string(b, platform.error_string(err))
}
