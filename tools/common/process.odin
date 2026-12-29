#+build darwin, freebsd, linux, netbsd, openbsd
package mln_tools_common

import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"

// How a child process ended, as `waitpid(2)` says it: 0 is success.
// `os.Process_State` doesn't tell whether a signal left a core dump.
Exit_Status :: distinct c.int

// Runs `desc`'s command and waits for it to end.
@(require_results)
command_status :: proc(desc: os.Process_Desc) -> (status: Exit_Status, err: os.Error) {
	process := os.process_start(desc) or_return
	return wait_for_exit(process)
}

// Runs `desc`'s command and waits for it to end. `output` is what it wrote to
// standard output, from `allocator`; `desc.stdout` is ignored.
// `os.process_exec` captures standard error too.
@(require_results)
command_output :: proc(
	desc: os.Process_Desc,
	allocator := context.allocator,
) -> (
	status: Exit_Status,
	output: []u8,
	err: os.Error,
) {
	stdout_r, stdout_w := os.pipe() or_return
	defer os.close(stdout_r)
	desc := desc
	desc.stdout = stdout_w
	process, start_err := os.process_start(desc)
	// The read ends once the child, then the only writer, closes its end.
	os.close(stdout_w)
	if start_err != nil {
		return 0, nil, start_err
	}
	read_err, wait_err: os.Error
	output, read_err = os.read_entire_file(stdout_r, allocator)
	status, wait_err = wait_for_exit(process)
	if read_err == nil {
		read_err = wait_err
	}
	if read_err != nil {
		delete(output, allocator)
		return 0, nil, read_err
	}
	return status, output, nil
}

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

// `text` inside the double quotes of a curl configuration file. From
// `allocator`.
@(require_results)
curl_quote :: proc(text: string, allocator := context.allocator) -> string {
	b := strings.builder_make(0, len(text), allocator)
	for i in 0 ..< len(text) {
		if text[i] == '\\' || text[i] == '"' {
			strings.write_byte(&b, '\\')
		}
		strings.write_byte(&b, text[i])
	}
	return strings.to_string(b)
}
