package mln_support_testkit

import "core:os"

// Runs `exe argument` with the environment `env` in the directory `work_path`,
// its output written to the two files, and waits for it to end. `exited` is false
// when an exception ended it. `problem` says why it couldn't run.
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
	run :: proc(
		exe, argument: string,
		env: []string,
		stdout_path, stderr_path, work_path: string,
	) -> (
		exit_code: int,
		err: os.Error,
	) {
		OUTPUT :: os.File_Flags{.Write, .Create, .Trunc, .Inheritable}
		stdout := os.open(stdout_path, OUTPUT) or_return
		defer os.close(stdout)
		stderr := os.open(stderr_path, OUTPUT) or_return
		defer os.close(stderr)
		process := os.process_start(
			{working_dir = work_path, command = {exe, argument}, env = env, stdout = stdout, stderr = stderr},
		) or_return
		state := os.process_wait(process) or_return
		return state.exit_code, nil
	}
	code, err := run(exe, argument, env, stdout_path, stderr_path, work_path)
	if err != nil {
		return 0, false, os.error_string(err)
	}
	// An exception's code is the exit code: `STATUS_ACCESS_VIOLATION` is 0xC0000005.
	return code, u32(code) < 0xC000_0000, ""
}
