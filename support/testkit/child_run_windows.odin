package mln_support_testkit

import "core:os"
import "core:sync"
import "core:unicode/utf8"

// Held while a child's files are open here: a child gets every handle that it can
// inherit, and another test's files couldn't be deleted before it ends.
@(private = "file")
starting: sync.Mutex

// Runs `exe` with the arguments, the environment `env` and the directory
// `work_path`, its output written to the two files, and waits for it to end. `exited` is false
// when an exception ended it. `problem` says why it couldn't run.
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
	run :: proc(
		exe: string,
		arguments: []string,
		env: []string,
		stdout_path, stderr_path, work_path: string,
	) -> (
		exit_code: int,
		err: os.Error,
	) {
		OUTPUT :: os.File_Flags{.Write, .Create, .Trunc, .Inheritable}
		command := make([dynamic]string, context.temp_allocator)
		append(&command, exe)
		append(&command, ..arguments)
		process: os.Process
		{
			sync.guard(&starting)
			stdout := os.open(stdout_path, OUTPUT) or_return
			defer os.close(stdout)
			stderr := os.open(stderr_path, OUTPUT) or_return
			defer os.close(stderr)
			process = os.process_start(
				{working_dir = work_path, command = command[:], env = env, stdout = stdout, stderr = stderr},
			) or_return
		}
		state := os.process_wait(process) or_return
		return state.exit_code, nil
	}
	// Windows' arguments and variables are UTF-16. core:os starts a child whose variables
	// it can't convert with this process's instead, and a test's child that doesn't learn
	// that it is one starts another.
	for texts in ([2][]string{arguments, env}) {
		for text in texts {
			if !utf8.valid_string(text) {
				return 0, false, "an argument or a variable isn't UTF-8"
			}
		}
	}
	code, err := run(exe, arguments, env, stdout_path, stderr_path, work_path)
	if err != nil {
		return 0, false, os.error_string(err)
	}
	// An exception's code is the exit code: `STATUS_ACCESS_VIOLATION` is 0xC0000005.
	return code, u32(code) < 0xC000_0000, ""
}
