package mln_tools_render_test

// `--jobs <n>`: a run's tests in n worker processes.
//
// The run's process writes the arguments and the tests to a work directory and
// starts the workers, `<program> --render-test-worker <dir>`. A worker takes the
// first test that no worker has taken by creating `claims/<index>`, which only
// one process can, runs it and writes its result to `results/<index>`, until
// every test is taken. The run relays the workers' output and reads the results
// in test order. A worker that dies errors the test it was running, and another
// worker takes its place.

import "base:runtime"
import "core:bytes"
import "core:fmt"
import "core:os"
@(require) import "core:slice" // Darwin only
import "core:strings"
import "core:sync"

import mln_engine "mln:engine"
import "mln:support"
import "mln:support/test_host"
import "mln:sys/platform"
import serde_json "mln:third_party/serde_json"
import common "mln:tools/common"

// The target of this file's events.
@(private = "file")
LOG_TARGET_JOBS :: "render_test::jobs"

// The option that makes the program a worker: `<program> --render-test-worker
// <dir>`.
@(private)
WORKER_FLAG :: "--render-test-worker"

@(private = "file")
RUN_FILE :: "run.json"
@(private = "file")
CLAIMS_DIR :: "claims"
@(private = "file")
RESULTS_DIR :: "results"

// The number of workers for `--jobs <requested>` and `tests` tests: one per CPU
// for 0, and no more than there are tests. Below 2 the tests run in the run's
// process.
@(private, require_results)
job_count :: proc(requested, tests: int) -> int {
	jobs := os.get_processor_core_count() if requested == 0 else requested
	return min(jobs, tests)
}

// What the workers of a run share. Free it with `run_destroy`.
// derive(Json)
@(private)
Run :: struct {
	arguments: Arguments, // Owned.
	tests:     [dynamic]Test_Case, // Owned.
}

@(private)
run_destroy :: proc(self: ^Run) {
	arguments_destroy(&self.arguments)
	support.destroy_list(&self.tests, test_case_destroy)
	self^ = {}
}

// Runs `tests` in `jobs` workers, and returns their results in order. Returns
// memory from `allocator`: free each result with `test_result_destroy`, then the
// array.
@(private, require_results)
run_jobs :: proc(
	arguments: ^Arguments,
	tests: []Test_Case,
	jobs: int,
	allocator := context.allocator,
) -> [dynamic]Test_Result {
	dir := support.path_join(arguments.output, ".render-test-jobs", context.temp_allocator)
	crashes: map[int]string
	defer {
		for _, text in crashes {
			delete(text, allocator)
		}
		delete(crashes)
	}
	not_run: string
	program, start_err := start(arguments, tests, dir, allocator)
	defer delete(program, allocator)
	if start_err == nil {
		crashes = supervise(program, dir, jobs, allocator)
		not_run = "No worker ran this test: the workers exited (see above)"
	} else {
		text := common.io_error_text(start_err)
		support.log_event(
			.Error,
			LOG_TARGET_JOBS,
			"Failed to prepare the render-test workers",
			{"path", dir},
			{"error", text},
		)
		not_run = strings.concatenate({"No worker ran this test: ", text}, context.temp_allocator)
	}
	results := make([dynamic]Test_Result, 0, len(tests), allocator)
	for &test, index in tests {
		read, ok, read_err := read_result(dir, index, allocator)
		if ok {
			append(&results, read)
			continue
		}
		error: string
		if message, failed := read_err.?; failed {
			error = strings.concatenate({"Failed to read the test's result: ", message}, context.temp_allocator)
		} else {
			error = crashes[index] or_else not_run
		}
		result := test_result_errored(test.id, test.ignored, error, allocator)
		print_result_line(&result)
		append(&results, result)
	}
	if e := remove_dir_all(dir); e != nil {
		support.log_event(
			.Warn,
			LOG_TARGET_JOBS,
			"Failed to remove the render-test workers directory",
			{"path", dir},
			{"error", common.io_error_text(e)},
		)
	}
	return results
}

// Prepares the work directory `dir`, and returns the program the workers run, in
// memory from `allocator`; free it with `delete`.
@(private = "file", require_results)
start :: proc(
	arguments: ^Arguments,
	tests: []Test_Case,
	dir: string,
	allocator := context.allocator,
) -> (
	program: string,
	err: os.Error,
) {
	if e := remove_dir_all(dir); e != nil && e != .Not_Exist {
		return "", e
	}
	common.make_directories(support.path_join(dir, CLAIMS_DIR, context.temp_allocator)) or_return
	common.make_directories(support.path_join(dir, RESULTS_DIR, context.temp_allocator)) or_return
	run_ := Run {
		arguments = arguments_clone(arguments, allocator),
		tests     = make([dynamic]Test_Case, 0, len(tests), allocator),
	}
	defer run_destroy(&run_)
	for &test in tests {
		append(&run_.tests, test_case_clone(&test, allocator))
	}
	json_ := serde_json.write_document(&run_, run_to_json, allocator = allocator)
	defer delete(json_, allocator)
	os.write_entire_file(support.path_join(dir, RUN_FILE, context.temp_allocator), json_) or_return
	if worker_program, ok := arguments.worker_program.?; ok {
		return strings.clone(worker_program, allocator), nil
	}
	return test_host.program_path(allocator)
}

// The stack size of the run's threads.
@(private = "file")
STACK_SIZE :: 2 * 1024 * 1024

// What the threads of `supervise` share. Crosses threads.
@(private = "file")
Supervisor :: struct {
	program:   string, // Borrowed: valid until `supervise` returns.
	dir:       string, // Borrowed: valid until `supervise` returns.
	allocator: runtime.Allocator, // Of `crashes` and its texts.
	mutex:     sync.Mutex,
	crashes:   map[int]string, // guarded by mutex
}

// A thread of `supervise`: runs workers until one ends well or before it took a
// test.
@(private = "file")
supervisor_run :: proc(captured: ^^Supervisor) {
	self := captured^
	for {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		status, pid, err := run_worker_process(self.program, self.dir, self.allocator)
		if err != nil {
			support.log_event(
				.Error,
				LOG_TARGET_JOBS,
				"Failed to run the render-test worker",
				{"path", self.program},
				{"error", common.io_error_text(err)},
			)
			return
		}
		if status == 0 {
			return
		}
		status_ := common.exit_status_text(status)
		running := unfinished_claims(self.dir, pid, context.temp_allocator)
		if len(running) == 0 {
			// A worker that fails before it takes a test would fail again.
			support.log_event(.Error, LOG_TARGET_JOBS, "A render-test worker exited", {"status", status_})
			return
		}
		sync.mutex_guard(&self.mutex)
		for index in running {
			text := strings.builder_make(self.allocator)
			strings.write_string(&text, "The worker running this test exited (")
			strings.write_string(&text, status_)
			strings.write_byte(&text, ')')
			// A later worker with the process id of one that died.
			delete(self.crashes[index] or_else "", self.allocator)
			self.crashes[index] = strings.to_string(text)
		}
	}
}

// Starts `jobs` workers and waits for them, replacing each that exits
// unsuccessfully while it runs a test. Returns those tests, by their index,
// with how their workers exited. Returns memory from `allocator`: free each
// text, then the map, with `delete`.
@(private = "file", require_results)
supervise :: proc(program, dir: string, jobs: int, allocator := context.allocator) -> map[int]string {
	supervisor := Supervisor {
		program   = program,
		dir       = dir,
		allocator = allocator,
		crashes   = make(map[int]string, allocator),
	}
	// They end before this proc returns: they borrow `supervisor`.
	threads := make([dynamic]mln_engine.Join_Handle(struct {}), 0, jobs, context.temp_allocator)
	for _ in 0 ..< jobs {
		thread_, spawn_err := mln_engine.builder_spawn(
			{name = "render-test-supervisor", stack_size = STACK_SIZE},
			support.job_make(&supervisor, supervisor_run, allocator = allocator),
			allocator,
		)
		if spawn_err != platform.NO_ERROR {
			// The workers that started take this one's tests.
			support.log_event(
				.Error,
				LOG_TARGET_JOBS,
				"Failed to start a render-test supervisor",
				{"error", common.io_error_text(os.Platform_Error(spawn_err))},
			)
			continue
		}
		append(&threads, thread_)
	}
	for thread_ in threads {
		_ = mln_engine.join_handle_join(thread_)
	}
	return supervisor.crashes
}

// The thread that relays a worker's stderr, borrowed until the thread ends.
@(private = "file")
relay_errors_run :: proc(captured: ^^^os.File) {
	relay(captured^^, print_stderr)
}

// Runs a worker to its end, relaying its output. Returns how it exited and its
// process id.
@(private = "file", require_results)
run_worker_process :: proc(
	program, dir: string,
	allocator := context.allocator,
) -> (
	status: common.Exit_Status,
	pid: int,
	err: os.Error,
) {
	desc := os.Process_Desc {
		command = {program, WORKER_FLAG, dir},
	}
	when ODIN_OS == .Darwin {
		// Multiple worker processes starting on a cold macOS Metal shader cache
		// contend on `libCoreFSCache`'s file lock and can stall device or shader
		// initialization past the per-test timeout.
		if _, set := os.lookup_env("MTL_SHADER_CACHE_DISABLE", context.temp_allocator); !set {
			env := os.environ(context.temp_allocator) or_return
			desc.env = slice.concatenate([][]string{env, {"MTL_SHADER_CACHE_DISABLE=1"}}, context.temp_allocator)
		}
	}
	stdout, stdout_end := os.pipe() or_return
	defer os.close(stdout)
	stderr, stderr_end, pipe_err := os.pipe()
	if pipe_err != nil {
		os.close(stdout_end)
		return 0, 0, pipe_err
	}
	defer os.close(stderr)
	desc.stdout, desc.stderr = stdout_end, stderr_end
	child, child_err := os.process_start(desc)
	os.close(stdout_end)
	os.close(stderr_end)
	if child_err != nil {
		return 0, 0, child_err
	}
	pid = child.pid
	errors := stderr // Addressable, for the thread.
	thread_, spawn_err := mln_engine.builder_spawn(
		{name = "render-test-relay", stack_size = STACK_SIZE},
		support.job_make(&errors, relay_errors_run, allocator = allocator),
		allocator,
	)
	if spawn_err != platform.NO_ERROR {
		// Without the thread, nothing reads the worker's stderr: a worker that
		// fills the pipe would hang, so it is ended first.
		_ = os.process_kill(child)
	}
	relay(stdout, print_stdout)
	if spawn_err == platform.NO_ERROR {
		_ = mln_engine.join_handle_join(thread_)
	}
	if status, err = common.wait_for_exit(child); err != nil {
		return 0, pid, err
	}
	if spawn_err != platform.NO_ERROR {
		return 0, pid, os.Platform_Error(spawn_err)
	}
	return status, pid, nil
}

// Gives each line of `stream`, borrowed, to `print`, until its end.
@(private = "file")
relay :: proc(stream: ^os.File, print: proc(texts: ..string)) {
	buf: [4096]u8
	line := make([dynamic]u8)
	defer delete(line)
	for {
		n, err := os.read(stream, buf[:])
		if err != nil && err != .EOF {
			// What was read of a line before the error is lost.
			return
		}
		if err != nil || n == 0 {
			break
		}
		rest := buf[:n]
		for end := bytes.index_byte(rest, '\n'); end >= 0; end = bytes.index_byte(rest, '\n') {
			append(&line, ..rest[:end + 1])
			relay_line(line[:], print)
			clear(&line)
			rest = rest[end + 1:]
		}
		append(&line, ..rest)
	}
	if len(line) > 0 {
		relay_line(line[:], print)
	}
}

// Prints one line, with its line end.
@(private = "file")
relay_line :: proc(line: []u8, print: proc(texts: ..string)) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	print(support.string_from_utf8_lossy(line))
}

// The tests that the worker `pid` took and didn't finish. Returns memory from
// `allocator`; free it with `delete`.
@(private = "file", require_results)
unfinished_claims :: proc(dir: string, pid: int, allocator := context.allocator) -> []int {
	indices := make([dynamic]int, allocator)
	entries, err := os.read_all_directory_by_path(
		support.path_join(dir, CLAIMS_DIR, context.temp_allocator),
		context.temp_allocator,
	)
	if err != nil {
		return indices[:]
	}
	pid_ := fmt.tprintf("%d", pid)
	results := support.path_join(dir, RESULTS_DIR, context.temp_allocator)
	for entry in entries {
		parsed := support.parse_int(uint, entry.name) or_continue
		index := support.try_int_cast(int, parsed) or_continue
		if os.exists(support.path_join(results, fmt.tprintf("%d", index), context.temp_allocator)) {
			continue
		}
		text, read_err := os.read_entire_file(entry.fullpath, context.temp_allocator)
		if read_err == nil && string(text) == pid_ {
			append(&indices, index)
		}
	}
	return indices[:]
}

// A worker: runs the tests of the run in `dir` that no other worker has taken,
// until every test is taken. Returns the process's exit code. Takes ownership of
// `factory` on every path.
@(private, require_results)
run_worker :: proc(dir: string, factory: Maybe(Map_Factory)) -> i32 {
	factory := factory
	defer if owned, ok := &factory.?; ok {
		support.closure_destroy(owned)
	}
	run_: Run
	defer run_destroy(&run_)
	run_file := support.path_join(dir, RUN_FILE, context.temp_allocator)
	{
		bytes_, read_err := os.read_entire_file(run_file, context.allocator)
		defer delete(bytes_)
		text := common.io_error_text(read_err)
		if read_err == nil {
			json_err: serde_json.Error
			run_, json_err = serde_json.read_document(string(bytes_), run_from_json)
			text = serde_json.error_text(json_err)
		}
		if text != "" {
			support.log_event(
				.Error,
				LOG_TARGET_JOBS,
				"Failed to read the worker run file",
				{"path", run_file},
				{"error", text},
			)
			return 1
		}
	}
	runner := runner_make(&run_.arguments, factory)
	factory = nil
	defer runner_destroy(&runner)
	for &test, index in run_.tests {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		claimed, claim_err := claim(dir, index)
		if claim_err != nil {
			support.log_event(
				.Error,
				LOG_TARGET_JOBS,
				"Failed to take a test",
				{"index", u64(index)},
				{"error", common.io_error_text(claim_err)},
			)
			return 1
		}
		if !claimed {
			continue
		}
		result := runner_run(&runner, &test)
		defer test_result_destroy(&result)
		print_result_line(&result)
		if e := write_result(dir, index, &result); e != nil {
			support.log_event(
				.Error,
				LOG_TARGET_JOBS,
				"Failed to write the result of a test",
				{"index", u64(index)},
				{"error", common.io_error_text(e)},
			)
			return 1
		}
	}
	return 0
}

// Takes test `index` unless another worker has: whether this one did.
@(private = "file", require_results)
claim :: proc(dir: string, index: int) -> (claimed: bool, err: os.Error) {
	claims := support.path_join(dir, CLAIMS_DIR, context.temp_allocator)
	path := support.path_join(claims, fmt.tprintf("%d", index), context.temp_allocator)
	file, open_err := os.open(path, {.Write, .Create, .Excl}, os.Permissions_Default_File)
	if open_err == .Exist {
		return false, nil
	}
	if open_err != nil {
		return false, open_err
	}
	defer os.close(file)
	os.write_string(file, fmt.tprintf("%d", os.get_pid())) or_return
	return true, nil
}

@(private = "file", require_results)
write_result :: proc(dir: string, index: int, result: ^Test_Result) -> os.Error {
	// Renamed into place, so that a worker that dies while it writes leaves no
	// result.
	results := support.path_join(dir, RESULTS_DIR, context.temp_allocator)
	path := support.path_join(results, fmt.tprintf("%d", index), context.temp_allocator)
	partial := support.path_with_extension(path, "partial", context.temp_allocator)
	json_ := serde_json.write_document(result, test_result_to_json)
	defer delete(json_)
	os.write_entire_file(partial, json_) or_return
	return os.rename(partial, path)
}

// The result of test `index`; not ok if no worker finished it. The error text
// is in temp memory. Returns memory from `allocator`; free it with
// `test_result_destroy`.
@(private = "file", require_results)
read_result :: proc(
	dir: string,
	index: int,
	allocator := context.allocator,
) -> (
	result: Test_Result,
	ok: bool,
	err: Maybe(string),
) {
	results := support.path_join(dir, RESULTS_DIR, context.temp_allocator)
	path := support.path_join(results, fmt.tprintf("%d", index), context.temp_allocator)
	bytes_, read_err := os.read_entire_file(path, allocator)
	defer delete(bytes_, allocator)
	if read_err == .Not_Exist {
		return {}, false, nil
	}
	if read_err != nil {
		return {}, false, common.io_error_text(read_err)
	}
	json_err: serde_json.Error
	result, json_err = serde_json.read_document(string(bytes_), test_result_from_json, allocator)
	if json_err != nil {
		return {}, false, serde_json.error_text(json_err)
	}
	return result, true, nil
}

// Writes `texts` to stdout in one piece, so that the lines of several threads
// don't mix. Text that can't be written is lost.
@(private)
print_stdout :: proc(texts: ..string) {
	line := strings.concatenate(texts)
	defer delete(line)
	_, _ = os.write_string(os.stdout, line) // lint: stderr (tool output)
}

// `print_stdout` to stderr.
@(private)
print_stderr :: proc(texts: ..string) {
	line := strings.concatenate(texts)
	defer delete(line)
	_, _ = os.write_string(os.stderr, line) // lint: stderr (tool output)
}

// Prints the test's line of the run's output.
@(private)
print_result_line :: proc(result: ^Test_Result) {
	line := test_result_line(result)
	defer delete(line)
	print_stdout(line, "\n")
}

// Removes the directory and all in it. Fails where there is nothing to remove.
@(private = "file", require_results)
remove_dir_all :: proc(path: string) -> os.Error {
	if !os.exists(path) {
		return .Not_Exist
	}
	return os.remove_all(path)
}
