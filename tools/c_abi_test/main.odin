// `c-abi-test <suite> [--exit-programs <dir>] [--jobs <n>]`: runs the C ABI
// suite against `ffi/c` (`mise run c-abi-test`).
//
// The suite binary is the one `CMakeLists.txt` builds. Each test file runs in a
// process of its own, in parallel. A case that fails leaves its handles to the
// suite's `tearDown`, whose callbacks can still reach the failed case's stack,
// so the file's later cases each run in a process of their own. When a process
// dies (a crash, or the suite's hang watchdog), the case it was running fails.
//
// With `--exit-programs`, it then runs each exit program that `CMakeLists.txt`
// builds into that directory, in parallel. Each returns from main while the
// library's threads are at work, so it passes when the process exit that
// follows ends it with status 0 within `EXIT_TIMEOUT`.
//
// The run fails when any case fails or any exit program doesn't pass.
//
// The program runs once and exits, so nothing here frees what it allocates from
// `context.allocator`, which the threads share and must therefore be safe to
// use from several at once. An error is its message.
package mln_tools_c_abi_test

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import "mln:support"
import _ "mln:support/test_host"
import regex "mln:third_party/regex"
import common "mln:tools/common"

@(private = "file")
USAGE :: `usage: c-abi-test <suite> [--exit-programs <dir>] [--jobs <n>]

<suite> is the suite binary, mln_native_abi_tests. --exit-programs names the
directory of the exit programs to run, and --jobs how many test files or exit
programs to run at once (0, the default, for one per CPU).`

// The suite's fixtures: in the repository that `MLN_TEST_REPO_ROOT` names, as
// `support/testkit` finds a crate's files, else in the one this was compiled from,
// two levels up.
@(private = "file")
fixtures :: proc() -> string {
	root := os.get_env("MLN_TEST_REPO_ROOT", context.allocator)
	if root == "" {
		root = #directory + "../.." // `#directory` ends in a slash.
	}
	return strings.concatenate({root, "/upstream/tools/c-abi-test/testdata/tests/native/fixtures"})
}
// The directory of the suite's test files, which its listing and results
// name them under.
@(private = "file")
PREFIX :: "tests/native/"

@(private = "file")
result_once: sync.Once
// Set once, under `result_once`. Owned by `support.process_allocator()`.
@(private = "file")
result_regex: regex.Regex

// Unity's result line: `<file>:<line>:<case>:<PASS|FAIL|IGNORE>[:<message>]`.
//
// Compiled on first use.
@(private = "file")
result_line :: proc() -> ^regex.Regex {
	sync.once_do(
		&result_once,
		proc() {
			err: regex.Error
			result_regex, err = regex.regex_make(
				`^tests/native/(?P<file>[^:]+):\d+:(?P<case>\w+):(?P<outcome>PASS|FAIL|IGNORE)(?::(?P<message>.*))?`,
				support.process_allocator(),
			)
			assert(err == nil) // The pattern is a constant.
		},
	)
	return &result_regex
}

// A process gets at least the watchdog's 30 s for each of its cases.
@(private = "file")
PROCESS_TIMEOUT :: 10 * time.Minute
@(private = "file")
EXIT_TIMEOUT :: 1 * time.Minute

@(private)
Args :: struct {
	suite:         string,
	exit_programs: Maybe(string),
	jobs:          int,
}

// A case's outcome.
@(private)
Outcome :: union #no_nil {
	Outcome_Pass,
	Outcome_Fail,
	Outcome_Ignore,
}
@(private)
Outcome_Pass :: struct {}
// The failure's message.
@(private)
Outcome_Fail :: distinct string
@(private)
Outcome_Ignore :: struct {}

// Exits with status 0 when the run passed (or printed the usage), else 1.
// Package-private, not file-private: the runtime finds the entry point in the
// package's scope.
//
// `require`: a test build for Android calls `main` from another package, for which the
// compiler doesn't keep it.
@(private, require)
main :: proc() {
	context.allocator = support.process_allocator()
	restore_signals()
	args, ok, parse_err := parse_args()
	if message, failed := parse_err.?; failed {
		fmt.eprintln(message)
		os.exit(1)
	}
	if !ok {
		fmt.println(USAGE)
		return
	}
	passed, run_err := run(&args)
	if message, failed := run_err.?; failed {
		fmt.eprintfln("c-abi-test: %s", message)
		os.exit(1)
	}
	os.exit(0 if passed else 1)
}

// The arguments, or not ok for `--help`. The error is the usage text.
@(private = "file")
parse_args :: proc() -> (args: Args, ok: bool, err: Maybe(string)) {
	suite: Maybe(string)
	exit_programs: Maybe(string)
	jobs := 0
	rest := os.args[1:]
	// The value after the flag's `=`, else the next argument.
	next_value :: proc(inline_: Maybe(string), rest: ^[]string) -> (value: string, err: Maybe(string)) {
		if text, ok := inline_.?; ok {
			return text, nil
		}
		if len(rest) == 0 {
			return "", USAGE
		}
		value = rest[0]
		rest^ = rest[1:]
		return value, nil
	}
	for len(rest) > 0 {
		arg := rest[0]
		rest = rest[1:]
		flag, inline_ := arg, Maybe(string)(nil)
		if equals := strings.index_byte(arg, '='); equals >= 0 && strings.has_prefix(arg, "--") {
			flag, inline_ = arg[:equals], arg[equals + 1:]
		}
		switch {
		case flag == "--exit-programs":
			exit_programs = next_value(inline_, &rest) or_return
		case flag == "--jobs":
			value := next_value(inline_, &rest) or_return
			parsed, valid := support.parse_int(uint, value)
			if !valid {
				return {}, false, USAGE
			}
			// `parallel_map` starts no more threads than it has items.
			jobs = int(min(parsed, uint(max(int))))
		case flag == "-h", flag == "--help":
			return {}, false, nil
		case suite == nil && !strings.has_prefix(flag, "-"):
			suite = arg
		case:
			return {}, false, USAGE
		}
	}
	if jobs == 0 {
		jobs = os.get_processor_core_count()
	}
	suite_path, has_suite := suite.?
	if !has_suite {
		return {}, false, USAGE
	}
	return {suite = suite_path, exit_programs = exit_programs, jobs = jobs}, true, nil
}

// What `run_file` returned for one of `run`'s files.
@(private = "file")
Run_File_Result :: struct {
	outcomes: map[string]Outcome,
	alone:    [dynamic]string,
	err:      Maybe(string),
}

// What `run_case` returned for one of `run`'s keys.
@(private = "file")
Run_Case_Result :: struct {
	outcome: Outcome,
	err:     Maybe(string),
}

// An exit program that didn't pass, and why.
@(private = "file")
Run_Failure :: struct {
	program: string,
	why:     string,
}

// Whether every case and exit program passed.
@(private)
run :: proc(args: ^Args) -> (passed: bool, err: Maybe(string)) {
	suite, suite_err := canonicalize(args.suite)
	if suite_err != nil {
		return false, path_error(args.suite, suite_err)
	}
	files := list_cases(suite) or_return
	run_one_file :: proc(file: ^Test_File, suite: ^string) -> (result: Run_File_Result) {
		result.outcomes, result.alone, result.err = run_file(suite^, file.file, file.cases[:])
		return result
	}
	results := make(map[string]Outcome)
	// The cases after a failure, which run on their own once every file has.
	alone := make([dynamic]string)
	for ran in parallel_map(files, args.jobs, run_one_file, &suite) {
		if ran.err != nil {
			return false, ran.err
		}
		for key, outcome in ran.outcomes {
			results[key] = outcome
		}
		append(&alone, ..ran.alone[:])
	}
	run_one_case :: proc(key: ^string, suite: ^string) -> (result: Run_Case_Result) {
		result.outcome, result.err = run_case(suite^, key^)
		return result
	}
	for ran, i in parallel_map(alone[:], args.jobs, run_one_case, &suite) {
		if ran.err != nil {
			return false, ran.err
		}
		results[alone[i]] = ran.outcome
	}
	keys, _ := slice.map_keys(results)
	slice.sort(keys)
	failures := make([dynamic]string)
	ignored := 0
	for key in keys {
		switch _ in results[key] {
		case Outcome_Fail:
			append(&failures, key)
		case Outcome_Ignore:
			ignored += 1
		case Outcome_Pass:
		}
	}
	fmt.printfln(
		"%d cases in %d files: %d passed, %d failed, %d ignored",
		len(results),
		len(files),
		len(results) - len(failures) - ignored,
		len(failures),
		ignored,
	)
	for key in failures {
		message, _ := results[key].(Outcome_Fail)
		fmt.printfln("FAILED: %s: %s", key, message)
	}
	passed = len(failures) == 0

	if directory, ok := args.exit_programs.?; ok {
		programs := exit_programs(directory) or_return
		run_one_program :: proc(program: ^string, _: ^string) -> Maybe(string) {
			return run_exit_program(program^)
		}
		exit_failures := make([dynamic]Run_Failure)
		for failure, i in parallel_map(programs, args.jobs, run_one_program, &suite) {
			if why, failed := failure.?; failed {
				append(&exit_failures, Run_Failure{programs[i], why})
			}
		}
		fmt.printfln(
			"%d exit programs: %d passed, %d failed",
			len(programs),
			len(programs) - len(exit_failures),
			len(exit_failures),
		)
		for failure in exit_failures {
			_, name := os.split_path(failure.program)
			fmt.printfln("FAILED: exit/%s.c: %s", path_display(name), failure.why)
		}
		passed &&= len(exit_failures) == 0
	}
	return passed, nil
}

// The absolute path, with every symbolic link resolved.
@(private = "file")
canonicalize :: proc(path_: string) -> (canonical: string, err: os.Error) {
	if path_ == "" {
		// core:os reads it as the current directory.
		return "", .Not_Exist
	}
	return os.get_absolute_path(path_, context.allocator)
}

// `path_` with invalid UTF-8 replaced; `path_` itself when it has none.
@(private = "file")
path_display :: proc(path_: string) -> string {
	return support.string_from_utf8_lossy(transmute([]u8)path_, context.allocator)
}

// `<path>: <error>`.
@(private = "file")
path_error :: proc(path_: string, err: os.Error) -> string {
	return strings.concatenate({path_display(path_), ": ", common.io_error_text(err)})
}

// A test file: its name under `PREFIX`, and its cases in the suite's order.
@(private)
Test_File :: struct {
	file:  string,
	cases: [dynamic]string,
}

// The suite's test files, sorted, and each one's cases in the suite's order.
@(private)
list_cases :: proc(suite: string) -> (files: []Test_File, err: Maybe(string)) {
	list: [dynamic]Test_File
	listing := command(suite)
	command_args(&listing, {"-l"})
	stdout, _, state, run_err := command_output(listing, os.TIMEOUT_INFINITE)
	if run_err != nil {
		return nil, path_error(suite, run_err)
	}
	status, _ := state.? // Never nil: it waits without a timeout.
	if !status.success {
		return nil, fmt.aprintf("%s -l %s", path_display(suite), ending(status))
	}
	// Each file's index in `list`.
	indexes := make(map[string]int)
	rest := support.string_from_utf8_lossy(stdout[:], context.allocator)
	for line in support.lines_next(&rest) {
		colon := strings.index_byte(line, ':')
		if colon < 0 {
			continue
		}
		file, case_ := line[:colon], line[colon + 1:]
		if !strings.has_prefix(file, PREFIX) || case_ == "" {
			continue
		}
		file = file[len(PREFIX):]
		index, exists := indexes[file]
		if !exists {
			index = len(list)
			append(&list, Test_File{file = file})
			indexes[file] = index
		}
		append(&list[index].cases, case_)
	}
	if len(list) == 0 {
		return nil, fmt.aprintf("%s -l listed no cases", path_display(suite))
	}
	slice.sort_by_key(list[:], proc(file: Test_File) -> string {return file.file})
	return list[:], nil
}

// Runs the whole file: the outcomes of its cases up to the first that fails,
// keyed `<file>:<case>`, and the keys of the cases after it, which must each
// run on their own.
@(private)
run_file :: proc(
	suite: string,
	file: string,
	cases: []string,
) -> (
	outcomes: map[string]Outcome,
	alone: [dynamic]string,
	err: Maybe(string),
) {
	together := run_suite(suite, {"-f", strings.concatenate({PREFIX, file})}) or_return
	ran := 0
	for case_ in cases {
		ran += 1
		key := strings.concatenate({file, ":", case_})
		outcome := report_outcome(&together, key)
		outcomes[key] = outcome
		if _, failed := outcome.(Outcome_Fail); failed {
			break
		}
	}
	for case_ in cases[ran:] {
		append(&alone, strings.concatenate({file, ":", case_}))
	}
	return outcomes, alone, nil
}

// The outcome of the case `<file>:<case>`, run on its own.
@(private)
run_case :: proc(suite: string, key: string) -> (outcome: Outcome, err: Maybe(string)) {
	report := run_suite(suite, {"-n", strings.concatenate({PREFIX, key})}) or_return
	return report_outcome(&report, key), nil
}

// The outcomes that a run of the suite reported.
@(private = "file")
Report :: struct {
	// Keyed `<file>:<case>`.
	outcomes: map[string]Outcome,
	// Why the run stopped, if it died.
	died:     string,
}

// The case's outcome, or a failure if the run died before reporting it. The
// outcome is taken out of the report.
@(private = "file")
report_outcome :: proc(report: ^Report, key: string) -> Outcome {
	if key in report.outcomes {
		_, outcome := delete_key(&report.outcomes, key)
		return outcome
	}
	return Outcome_Fail(report.died)
}

@(private = "file")
run_suite :: proc(suite: string, filter: []string) -> (report: Report, err: Maybe(string)) {
	run := command(suite)
	command_args(&run, filter)
	output, status := run_with_timeout(run, PROCESS_TIMEOUT) or_return
	hung := false
	rest := output
	for line in support.lines_next(&rest) {
		hung ||= strings.has_prefix(line, "MLN_TEST_HANG")
		result := regex.regex_captures(result_line(), line) or_continue
		outcome: Outcome
		// Groups that take part in every match.
		reported, _ := regex.captures_index_name(&result, "outcome")
		file, _ := regex.captures_index_name(&result, "file")
		case_, _ := regex.captures_index_name(&result, "case")
		switch reported {
		case "PASS":
			outcome = Outcome_Pass{}
		case "IGNORE":
			outcome = Outcome_Ignore{}
		case:
			message, _ := regex.captures_index_name(&result, "message")
			outcome = Outcome_Fail(support.trim(message))
		}
		report.outcomes[strings.concatenate({file, ":", case_})] = outcome
	}
	ended, exited := status.?
	failed := !exited || !ended.success
	for _, outcome in report.outcomes {
		_, fails := outcome.(Outcome_Fail)
		failed ||= fails
	}
	if failed {
		// The library's log and the suite's notes say more than Unity's message.
		fmt.eprintfln("%s %s:\n%s", path_display(suite), strings.join(filter, " "), strings.trim_right_space(output))
	}
	if hung {
		report.died = "hung (the suite's watchdog)"
	} else if exited {
		report.died = fmt.aprintf("%s before reporting", ending(ended))
	} else {
		report.died = fmt.aprintf("timed out after %d s", i64(PROCESS_TIMEOUT / time.Second))
	}
	return report, nil
}

// The executables in the directory, sorted.
@(private)
exit_programs :: proc(directory: string) -> (programs: []string, err: Maybe(string)) {
	if directory == "" {
		// core:os reads it as an invalid path, not a missing one.
		return nil, path_error(directory, .Not_Exist)
	}
	entries, read_err := os.read_all_directory_by_path(directory, context.allocator)
	if read_err != nil {
		return nil, path_error(directory, read_err)
	}
	list: [dynamic]string
	for entry in entries {
		path_ := support.path_join(directory, entry.name)
		if is_executable(path_) {
			append(&list, path_)
		}
	}
	slice.sort(list[:])
	if len(list) == 0 {
		return nil, fmt.aprintf("%s has no exit programs", path_display(directory))
	}
	return list[:], nil
}

// Runs the exit program, and fails with why it didn't pass.
@(private)
run_exit_program :: proc(program: string) -> (err: Maybe(string)) {
	output, status := run_with_timeout(command(program), EXIT_TIMEOUT) or_return
	state, exited := status.?
	if !exited {
		return fmt.aprintf("didn't exit within %d s", i64(EXIT_TIMEOUT / time.Second))
	}
	if state.success {
		return nil
	}
	end := ending(state)
	trimmed := support.trim(output)
	if trimmed == "" {
		return end
	}
	joined, _ := strings.replace_all(trimmed, "\n", "; ")
	return fmt.aprintf("%s: %s", end, joined)
}

// The program, with the suite's fixtures: the current environment with
// `MLN_FFI_TEST_FIXTURE_DIR` set.
@(private)
command :: proc(program: string) -> os.Process_Desc {
	FIXTURE_DIR :: "MLN_FFI_TEST_FIXTURE_DIR="
	inherited, _ := os.environ(context.allocator) // It fails only without memory.
	environment := make([dynamic]string, 0, len(inherited) + 1)
	for entry in inherited {
		if !strings.has_prefix(entry, FIXTURE_DIR) {
			append(&environment, entry)
		}
	}
	append(&environment, strings.concatenate({FIXTURE_DIR, fixtures()}))
	return {command = slice.clone([]string{program}), env = environment[:]}
}

// Adds the arguments after the command's own.
@(private)
command_args :: proc(command: ^os.Process_Desc, arguments: []string) {
	command.command = slice.concatenate([][]string{command.command, arguments})
}

// A running process and the ends of its pipes that this one reads.
@(private = "file")
Child :: struct {
	process: os.Process,
	stdout:  ^os.File, // Owned.
	stderr:  ^os.File, // Owned.
}

// Serializes `spawn`, as `os.process_start` asks: a pipe is made and only then
// marked close-on-exec, so a process that another thread started in between
// would inherit it and keep the reader waiting until it exits too.
@(private = "file")
spawn_mutex: sync.Mutex

// Starts the command with its stdout and stderr piped. Its stdin stays as the
// description has it.
@(private = "file")
spawn :: proc(command: os.Process_Desc) -> (child: Child, err: os.Error) {
	command := command
	sync.guard(&spawn_mutex)
	stdout_r, stdout_w := os.pipe() or_return
	defer os.close(stdout_w)
	stderr_r, stderr_w, pipe_err := os.pipe()
	if pipe_err != nil {
		os.close(stdout_r)
		return {}, pipe_err
	}
	defer os.close(stderr_w)
	command.stdout = stdout_w
	command.stderr = stderr_w
	process, start_err := os.process_start(command)
	if names_no_interpreter(start_err) {
		// A script without a `#!` line goes to sh.
		command.command = slice.concatenate([][]string{{"/bin/sh"}, command.command})
		process, start_err = os.process_start(command)
	}
	if start_err != nil {
		os.close(stdout_r)
		os.close(stderr_r)
		if start_err == .Not_Exist && os.exists(command.command[0]) {
			// core:os's error for a file that can't be executed, too.
			start_err = .Permission_Denied
		}
		return {}, start_err
	}
	return {process, stdout_r, stderr_r}, nil
}

// One of `command_output`'s threads, which reads a pipe to its end.
@(private = "file")
Output_Reader :: struct {
	pipe:   ^os.File, // Borrowed: valid until the thread is joined.
	bytes:  [dynamic]u8, // The thread's until it is joined.
	thread: ^thread.Thread, // Owned.
}

@(private = "file")
output_reader_start :: proc(reader: ^Output_Reader) {
	reader.thread = thread.create_and_start_with_poly_data(reader, proc(reader: ^Output_Reader) {
			defer runtime.default_temp_allocator_destroy(&runtime.global_default_temp_allocator_data)
			reader.bytes = read_all(reader.pipe)
		}, support.thread_context(context.allocator))
	assert(reader.thread != nil, "failed to spawn thread")
}

// What the command wrote to stdout and to stderr, and how it exited, or `nil`
// if it ran past the timeout and was killed.
@(private)
command_output :: proc(
	command: os.Process_Desc,
	timeout: time.Duration,
) -> (
	stdout, stderr: [dynamic]u8,
	status: Maybe(os.Process_State),
	err: os.Error,
) {
	child := spawn(command) or_return
	defer os.close(child.stdout)
	defer os.close(child.stderr)
	stdout_reader := Output_Reader {
		pipe = child.stdout,
	}
	stderr_reader := Output_Reader {
		pipe = child.stderr,
	}
	output_reader_start(&stdout_reader)
	output_reader_start(&stderr_reader)
	state, wait_err := process_wait(child.process, timeout)
	if wait_err == nil {
		if state.signal == 0 {
			state.exit_code = exit_status(state.exit_code)
			state.success = state.exit_code == 0
		}
		status = state
	} else if wait_err == .Timeout {
		// Gone already if it exited since the wait timed out.
		_ = os.process_kill(child.process)
		_, wait_err = os.process_wait(child.process)
	}
	thread.join(stdout_reader.thread)
	thread.join(stderr_reader.thread)
	thread.destroy(stdout_reader.thread)
	thread.destroy(stderr_reader.thread)
	return stdout_reader.bytes, stderr_reader.bytes, status, wait_err
}

// What the command wrote to stdout and then stderr, with invalid UTF-8
// replaced, and how it exited, or `nil` if it ran past the timeout and was
// killed.
//
// Sets the description's pipes and its stdin, which the child inherits (a nil
// `Process_Desc.stdin` is /dev/null).
@(private)
run_with_timeout :: proc(
	command: os.Process_Desc,
	timeout: time.Duration,
) -> (
	output: string,
	status: Maybe(os.Process_State),
	err: Maybe(string),
) {
	command := command
	command.stdin = os.stdin
	stdout, stderr, state, run_err := command_output(command, timeout)
	if run_err != nil {
		return "", nil, path_error(command.command[0], run_err)
	}
	append(&stdout, ..stderr[:])
	return support.string_from_utf8_lossy(stdout[:], context.allocator), state, nil
}

// Everything the pipe yields until its end or an error.
@(private = "file")
read_all :: proc(pipe: ^os.File) -> (bytes_: [dynamic]u8) {
	chunk: [4096]u8
	for {
		count, err := os.read(pipe, chunk[:])
		append(&bytes_, ..chunk[:max(count, 0)])
		// What it read before an error is all there is to report.
		if err != nil && !is_interruption(err) {
			return bytes_
		}
	}
}

// How a process ended: "exited with status 1" or "died of signal 11".
//
// A signal's death is `status.signal != 0`, tested first: `core:os` also sets
// `exited`, and `exit_code` to the signal's number, for it.
@(private = "file")
ending :: proc(status: os.Process_State) -> string {
	if status.signal != 0 {
		return fmt.aprintf("died of signal %d", status.signal)
	}
	// core:os reports no other end of a process that it waited for.
	return fmt.aprintf("exited with status %d", status.exit_code)
}

// `f` of each item, in the items' order, on up to `jobs` threads. `f` is called
// from those threads at once, with `data` and this thread's
// `context.allocator`; their temp memory ends with them.
@(private = "file")
parallel_map :: proc(items: []$T, jobs: int, f: proc(item: ^T, data: ^$D) -> $R, data: ^D) -> []R {
	// What the threads share. Borrowed: valid until they are joined.
	Work :: struct {
		items:   []T,
		results: []R, // By the items' index; each is written by one thread.
		f:       proc(item: ^T, data: ^D) -> R,
		data:    ^D,
		next:    int, // atomic
	}
	work :: proc(work: ^Work) {
		defer runtime.default_temp_allocator_destroy(&runtime.global_default_temp_allocator_data)
		defer support.run_thread_destructors()
		for {
			index := sync.atomic_add_explicit(&work.next, 1, .Relaxed)
			if index >= len(work.items) {
				break
			}
			work.results[index] = work.f(&work.items[index], work.data)
			runtime.free_all(context.temp_allocator)
		}
	}
	shared := Work {
		items   = items,
		results = make([]R, len(items)),
		f       = f,
		data    = data,
	}
	threads := make([]^thread.Thread, min(jobs, len(items)))
	for &worker in threads {
		worker = thread.create_and_start_with_poly_data(&shared, work, support.thread_context(context.allocator))
		assert(worker != nil, "failed to spawn thread")
	}
	for worker in threads {
		thread.join(worker)
		thread.destroy(worker)
	}
	return shared.results
}
