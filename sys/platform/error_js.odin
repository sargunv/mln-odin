package mln_sys_platform

import "base:runtime"
import "core:io"
import "core:strings"

// The browser has no files, so what fails here fails as `.Unsupported`, and no
// error has a code.

// An error of a file's procedures, with core:os's members that the libraries
// name.
Error :: union #shared_nil {
	General_Error,
	io.Error,
	runtime.Allocator_Error,
	Errno,
}

General_Error :: enum u32 {
	None,
	Exist,
	Not_Exist,
	Timeout,
	Broken_Pipe,
	Invalid_File,
	Is_Dir,
	Invalid_Path,
}

// A system's error code, of which there is none but success and `UNSUPPORTED`.
Errno :: enum i32 {
	NONE        = 0,
	UNSUPPORTED = 38,
}

// The code of success.
NO_ERROR :: Errno(0)

@(private)
UNSUPPORTED :: Errno.UNSUPPORTED

// A short text for `err`.
@(require_results)
error_string :: proc(err: Error) -> string {
	switch e in err {
	case General_Error:
		@(static, rodata)
		names := [General_Error]string {
			.None         = "",
			.Exist        = "file already exists",
			.Not_Exist    = "file does not exist",
			.Timeout      = "i/o timeout",
			.Broken_Pipe  = "Broken pipe",
			.Invalid_File = "invalid file",
			.Is_Dir       = "is directory",
			.Invalid_Path = "invalid path",
		}
		return names[e]
	case io.Error:
		return "unsupported operation" if e == .Unsupported else "i/o error"
	case runtime.Allocator_Error:
		return "" if e == .None else "out of memory"
	case Errno:
		return "" if e == .NONE else "unsupported operation"
	}
	return ""
}

// Whether `err` says that no file has the path.
@(require_results)
error_is_not_found :: proc(err: Error) -> bool {
	return err == General_Error.Not_Exist
}

// The system's code behind `err`: never one.
@(require_results)
error_code :: proc(err: Error) -> (code: i32, ok: bool) {
	return 0, false
}

// `NO_ERROR`: no system call failed.
@(require_results)
last_errno :: proc "contextless" () -> Errno {
	return NO_ERROR
}

// Whether `errno` says that no file has the path: never.
@(require_results)
errno_is_not_found :: proc "contextless" (errno: Errno) -> bool {
	return false
}

// Writes a text for `code` to `b`.
write_errno_text :: proc(b: ^strings.Builder, code: i32) {
	strings.write_string(b, "Unsupported" if code == i32(Errno.UNSUPPORTED) else "Unknown error")
}
