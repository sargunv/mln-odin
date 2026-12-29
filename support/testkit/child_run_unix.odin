#+build darwin, linux, freebsd, openbsd, netbsd
package mln_support_testkit

import "core:c"
import "core:strings"
import "core:sys/posix"

// Runs `exe argument` with the environment `env` in the directory `work_path`,
// its output written to the two files, and waits for it to end. `exited` is false
// when a signal ended it. `problem` says why it couldn't run, in temp memory.
//
// The child starts through `posix_spawn` of `/bin/sh`, which redirects its
// output to files and execs the binary: no code of this process runs in a
// forked copy of it, where ThreadSanitizer's runtime can deadlock on a lock
// another test thread held at the fork.
@(private, require_results)
child_wait :: proc(
	exe, argument: string,
	env: []string,
	stdout_path, stderr_path, work_path: string,
) -> (
	exit_code: int,
	exited: bool,
	problem: string,
) {
	argv := []cstring {
		"/bin/sh",
		"-c",
		`cd "$4" && exec "$0" "$1" >"$2" 2>"$3"`,
		strings.clone_to_cstring(exe, context.temp_allocator),
		strings.clone_to_cstring(argument, context.temp_allocator),
		strings.clone_to_cstring(stdout_path, context.temp_allocator),
		strings.clone_to_cstring(stderr_path, context.temp_allocator),
		strings.clone_to_cstring(work_path, context.temp_allocator),
		nil,
	}
	envp := make([]cstring, len(env) + 1, context.temp_allocator)
	for entry, i in env {
		envp[i] = strings.clone_to_cstring(entry, context.temp_allocator)
	}
	pid: posix.pid_t
	if errno := posix.posix_spawn(&pid, "/bin/sh", nil, nil, raw_data(argv), raw_data(envp)); errno != .NONE {
		return 0, false, strings.clone_from_cstring(posix.strerror(errno), context.temp_allocator)
	}
	status: c.int
	for posix.waitpid(pid, &status, {}) == -1 {
		if errno := posix.errno(); errno != .EINTR {
			return 0, false, strings.clone_from_cstring(posix.strerror(errno), context.temp_allocator)
		}
	}
	exited = posix.WIFEXITED(status)
	if exited {
		exit_code = int(posix.WEXITSTATUS(status))
	}
	return exit_code, exited, ""
}
