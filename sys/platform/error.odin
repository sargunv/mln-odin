#+build !js
package mln_sys_platform

import "base:runtime"
import "core:io"
import "core:os"

// An error of a file's procedures.
Error :: os.Error
General_Error :: os.General_Error

// The system's error code: `errno` on Unix, that of `GetLastError` on Windows.
Errno :: os.Platform_Error

// The code of success.
NO_ERROR :: Errno(0)

// A short text for `err`; `errno_text` has the system's own.
error_string :: os.error_string

// Whether `err` says that no file has the path.
@(require_results)
error_is_not_found :: proc(err: Error) -> bool {
	#partial switch e in err {
	case General_Error:
		return e == .Not_Exist
	case Errno:
		return errno_is_not_found(e)
	}
	return false
}

// The system's code behind `err`. core:os folds the common codes into portable
// errors, of which each gives the most likely one: `.Permission_Denied` is what
// `EPERM` and `EACCES` become, and gives the latter.
@(require_results)
error_code :: proc(err: Error) -> (code: i32, ok: bool) {
	switch e in err {
	case General_Error:
		#partial switch e {
		case .Exist:
			return CODE_EXIST, true
		case .Not_Exist:
			return CODE_NOT_EXIST, true
		case .Timeout:
			return CODE_TIMEOUT, true
		case .Broken_Pipe:
			return CODE_BROKEN_PIPE, true
		case .Invalid_File:
			return CODE_INVALID_FILE, true
		case .Is_Dir:
			return CODE_IS_DIR, true
		}
	case runtime.Allocator_Error:
		if e == .Out_Of_Memory {
			return CODE_OUT_OF_MEMORY, true
		}
	case io.Error:
		#partial switch e {
		case .Permission_Denied:
			return CODE_PERMISSION_DENIED, true
		case .Unsupported:
			return CODE_UNSUPPORTED, true
		}
	case Errno:
		return i32(e), true
	}
	return 0, false
}
