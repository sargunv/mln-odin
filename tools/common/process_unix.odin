#+build !windows
package mln_tools_common

import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"

// How a child process ended, as `waitpid(2)` says it: 0 is success.
// `os.Process_State` doesn't tell whether a signal left a core dump.
Exit_Status :: distinct c.int

// Waits for `process`, a child, to end.
@(require_results)
wait_for_exit :: proc(process: os.Process) -> (status: Exit_Status, err: os.Error) {
	for posix.waitpid(posix.pid_t(process.pid), (^c.int)(&status), {}) == -1 {
		if errno := posix.errno(); errno != .EINTR {
			return 0, os.Platform_Error(errno)
		}
	}
	return status, nil
}

// `exit status: 1`, or `signal: 6 (SIGABRT) (core dumped)`. In temp memory.
@(require_results)
exit_status_text :: proc(status: Exit_Status) -> string {
	raw := c.int(status)
	if posix.WIFEXITED(raw) {
		return fmt.tprintf("exit status: %d", posix.WEXITSTATUS(raw))
	}
	b := strings.builder_make(context.temp_allocator)
	signal := posix.WTERMSIG(raw)
	fmt.sbprintf(&b, "signal: %d", i32(signal))
	if name, known := fmt.enum_value_to_string(signal); known {
		fmt.sbprintf(&b, " (%s)", name)
	}
	CORE_DUMPED :: 0x80
	if raw & CORE_DUMPED != 0 {
		strings.write_string(&b, " (core dumped)")
	}
	return strings.to_string(b)
}
