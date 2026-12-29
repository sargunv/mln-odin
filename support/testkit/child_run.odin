package mln_support_testkit

// Reruns of a test in a fresh process with its own environment.

import "core:c"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"

// The environment variable `child_run` sets in every child, which
// `in_child_run` reads.
CHILD_RUN_ENV :: "MLN_TESTKIT_CHILD_RUN"

// Whether this process is a child that `child_run` started. A test that
// reruns itself does its work only here and, in the parent, checks what the
// child printed:
//
//	if !testkit.in_child_run() {
//		run, ok := testkit.child_run(t, {"mln_metal.gpu__tests__x"}, {"MTL_DEBUG_LAYER=1"})
//		if !ok do return
//		testing.expectf(t, run.exited && run.exit_code == 0, "%s", run.output)
//		return
//	}
in_child_run :: proc() -> bool {
	return os.get_env(CHILD_RUN_ENV, context.temp_allocator) != ""
}

// What a child run printed and how it ended.
Child_Run :: struct {
	output:    string, // stdout then stderr; temp memory
	exit_code: int, // the exit status, when `exited`
	exited:    bool, // false when a signal ended it
}

// Runs `tests` of this test binary in a child copy of it, for a test that
// depends on its process's environment at start (a variable read before a
// framework loads). Each name is a `-tests:` selector: the test's proc name, or
// `<package>.<name>` when another package of the binary has a test of that
// name. The child gets this process's environment with `CHILD_RUN_ENV` and
// `env` (`KEY=VALUE`, each replacing the inherited variable of its key) set. It
// returns when the child ends; a child that can't be started, waited for or
// read fails the test and returns `ok = false`.
//
// The child's working directory is an empty one, deleted when it ends: its
// runner writes the JSON report there and not over this process's, which the
// build names by the same relative path (`ODIN_TEST_JSON_REPORT`).
//
// The child starts through `posix_spawn` of `/bin/sh`, which redirects its
// output to files and execs the binary: no code of this process runs in a
// forked copy of it, where ThreadSanitizer's runtime can deadlock on a lock
// another test thread held at the fork.
child_run :: proc(
	t: ^testing.T,
	tests: []string,
	env: []string = nil,
	loc := #caller_location,
) -> (
	run: Child_Run,
	ok: bool,
) {
	exe, exe_err := os.get_executable_path(context.temp_allocator)
	if !testing.expectf(t, exe_err == nil, "the test binary's path: %v", os.error_string(exe_err), loc = loc) {
		return
	}
	names := strings.builder_make(context.temp_allocator)
	strings.write_string(&names, "-tests:")
	for name, i in tests {
		if i > 0 {
			strings.write_byte(&names, ',')
		}
		strings.write_string(&names, name)
	}
	environment, env_err := os.environ(context.temp_allocator)
	if !testing.expectf(t, env_err == nil, "the environment: %v", os.error_string(env_err), loc = loc) {
		return
	}
	full_env := make([dynamic]string, 0, len(environment) + len(env) + 3, context.temp_allocator)
	append(&full_env, CHILD_RUN_ENV + "=1", "NO_COLOR=1")
	when .Thread in ODIN_SANITIZER_FLAGS {
		// A child test that ends with `fail_now` leaves core:testing's pool
		// thread unjoined on purpose; ThreadSanitizer would report that leak
		// and change the child's exit code. Later options win, so this one
		// goes after the inherited ones.
		tsan_options := os.get_env("TSAN_OPTIONS", context.temp_allocator)
		separator := ":" if tsan_options != "" else ""
		append(
			&full_env,
			strings.concatenate(
				{"TSAN_OPTIONS=", tsan_options, separator, "report_thread_leaks=0"},
				context.temp_allocator,
			),
		)
	}
	append(&full_env, ..env)
	inherit: for entry in environment {
		// A variable set above replaces the inherited one.
		key, _, _ := strings.partition(entry, "=")
		for set in full_env {
			set_key, _, _ := strings.partition(set, "=")
			if key == set_key {
				continue inherit
			}
		}
		append(&full_env, entry)
	}

	out_dir, dir_err := temp_dir_make(context.temp_allocator)
	if !testing.expectf(t, dir_err == nil, "the output directory: %v", os.error_string(dir_err), loc = loc) {
		return
	}
	defer temp_dir_destroy(&out_dir)
	stdout_path := strings.concatenate({out_dir.path, "/stdout"}, context.temp_allocator)
	stderr_path := strings.concatenate({out_dir.path, "/stderr"}, context.temp_allocator)
	work_path := strings.concatenate({out_dir.path, "/work"}, context.temp_allocator)
	work_err := os.make_directory(work_path)
	if !testing.expectf(t, work_err == nil, "the child's directory: %v", os.error_string(work_err), loc = loc) {
		return
	}

	argv := []cstring {
		"/bin/sh",
		"-c",
		`cd "$4" && exec "$0" "$1" >"$2" 2>"$3"`,
		strings.clone_to_cstring(exe, context.temp_allocator),
		strings.clone_to_cstring(strings.to_string(names), context.temp_allocator),
		strings.clone_to_cstring(stdout_path, context.temp_allocator),
		strings.clone_to_cstring(stderr_path, context.temp_allocator),
		strings.clone_to_cstring(work_path, context.temp_allocator),
		nil,
	}
	envp := make([]cstring, len(full_env) + 1, context.temp_allocator)
	for entry, i in full_env {
		envp[i] = strings.clone_to_cstring(entry, context.temp_allocator)
	}

	pid: posix.pid_t
	spawn_err := posix.posix_spawn(&pid, "/bin/sh", nil, nil, raw_data(argv), raw_data(envp))
	if !testing.expectf(t, spawn_err == .NONE, "running %s: %v", exe, posix.strerror(spawn_err), loc = loc) {
		return
	}
	status: c.int
	for posix.waitpid(pid, &status, {}) == -1 {
		errno := posix.errno()
		if !testing.expectf(t, errno == .EINTR, "waiting for %s: %v", exe, posix.strerror(errno), loc = loc) {
			return
		}
	}

	stdout, stdout_err := os.read_entire_file(stdout_path, context.temp_allocator)
	stderr, stderr_err := os.read_entire_file(stderr_path, context.temp_allocator)
	if !testing.expectf(
		t,
		stdout_err == nil && stderr_err == nil,
		"reading the child's output: %v, %v",
		os.error_string(stdout_err),
		os.error_string(stderr_err),
		loc = loc,
	) {
		return
	}
	run.output = strings.concatenate({string(stdout), string(stderr)}, context.temp_allocator)
	run.exited = posix.WIFEXITED(status)
	if run.exited {
		run.exit_code = int(posix.WEXITSTATUS(status))
	}
	return run, true
}
