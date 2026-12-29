#+build darwin, linux, freebsd, openbsd, netbsd
package mln_support_testkit

import "core:c"
import "core:strings"
import "core:sys/posix"

// Runs `exe` with the arguments, the environment `env` and the directory
// `work_path`, its output written to the two files, and waits for it to end. `exited` is false
// when a signal ended it. `problem` says why it couldn't run, in temp memory.
//
// The child starts through `posix_spawn` of `/bin/sh`, which redirects its
// output to files and execs the binary: no code of this process runs in a
// forked copy of it, where ThreadSanitizer's runtime can deadlock on a lock
// another test thread held at the fork. In an iOS simulator that shell is macOS's,
// which gets no DYLD_ variable, and a program of the simulator needs one.
@(require_results)
child_wait :: proc(
	exe: string,
	arguments: []string,
	env: []string,
	stdout_path, stderr_path, work_path: string,
) -> (
	exit_code: int,
	exited: bool,
	problem: string,
) {
	argv := make([dynamic]cstring, context.temp_allocator)
	append(
		&argv,
		"/bin/sh",
		"-c",
		`[ -z "$SIMULATOR_ROOT" ] || export DYLD_ROOT_PATH="$SIMULATOR_ROOT"
		cd "$1" && out=$2 err=$3 && shift 3 && exec "$0" "$@" >"$out" 2>"$err"`,
	)
	for path in ([]string{exe, work_path, stdout_path, stderr_path}) {
		append(&argv, strings.clone_to_cstring(path, context.temp_allocator))
	}
	for argument in arguments {
		append(&argv, strings.clone_to_cstring(argument, context.temp_allocator))
	}
	append(&argv, nil)
	envp := make([]cstring, len(env) + 1, context.temp_allocator)
	for entry, i in env {
		envp[i] = strings.clone_to_cstring(entry, context.temp_allocator)
	}
	pid: posix.pid_t
	if errno := posix.posix_spawn(&pid, "/bin/sh", nil, nil, raw_data(argv[:]), raw_data(envp)); errno != .NONE {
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
