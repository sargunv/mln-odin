#+build !windows
package mln_tools_c_abi_test

import "core:os"
import "core:strings"
import "core:sys/posix"

// The children start with SIGPIPE at its default action: a child of
// `os.process_start` inherits this process's.
@(private)
restore_signals :: proc() {
	posix.signal(.SIGPIPE, auto_cast posix.SIG_DFL)
}

// Whether the path is a file with an execute bit.
@(private, require_results)
is_executable :: proc(path: string) -> bool {
	stat: posix.stat_t
	if posix.stat(strings.clone_to_cstring(path, context.temp_allocator), &stat) != .OK {
		return false
	}
	return posix.S_ISREG(stat.st_mode) && stat.st_mode & {.IXUSR, .IXGRP, .IXOTH} != {}
}

// Whether a program didn't start as it is a script without a `#!` line.
@(private, require_results)
names_no_interpreter :: proc(err: os.Error) -> bool {
	return err == os.Platform_Error.ENOEXEC
}

// The exit status: the low byte of what the process passed to `exit`, all of which
// macOS's `waitid` gives core:os.
@(private, require_results)
exit_status :: proc(exit_code: int) -> int {
	return exit_code & 0xff
}

// Whether a signal ended the call, which then goes on.
@(private, require_results)
is_interruption :: proc(err: os.Error) -> bool {
	return err == os.Platform_Error.EINTR
}
