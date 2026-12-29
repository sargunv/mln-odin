#+test
#+private file
package mln_tools_expression_test_main

import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"

import "mln:support/testkit"

USAGE :: "Usage: expression-test [--filter <substring of test ids>] [--verbose]\n"

// What a run of the program printed and exited with.
Run :: struct {
	stdout, stderr: string, // temp memory
	status:         int, // -1 when a signal ended it
}

// A repository root with a package directory of the program's: three tests in its two suites, of
// which `sum/right` passes, and `sum/listed` and `sum/unlisted` fail; `expected_failures.txt`
// lists the first of these. It lives until the test ends.
repository :: proc(t: ^testing.T) -> string {
	test_json :: proc(sum: string) -> string {
		return strings.concatenate(
			{
				`{"expression": ["+", 1, 2], "inputs": [[{}, {}]], "expected": {"compiled": {"result": "success", `,
				`"isFeatureConstant": true, "isZoomConstant": true, "type": "number"}, "outputs": [`,
				sum,
				`]}}`,
			},
			context.temp_allocator,
		)
	}
	root := testkit.temp_dir(t)
	package_ := strings.concatenate({root, "/upstream/tools/expression-test/"}, context.temp_allocator)
	write :: proc(t: ^testing.T, package_, path, text: string) {
		full := strings.concatenate({package_, path}, context.temp_allocator)
		dir_err := os.make_directory_all(os.dir(full))
		testing.expect(t, dir_err == nil || dir_err == .Exist, os.error_string(dir_err))
		testing.expect_value(t, os.write_entire_file(full, text), nil)
	}
	write(t, package_, "testdata/style-spec/tests/sum/right/test.json", test_json("3"))
	write(t, package_, "testdata/mln-rs/tests/sum/listed/test.json", test_json("4"))
	write(t, package_, "testdata/mln-rs/tests/sum/unlisted/test.json", test_json("5"))
	write(t, package_, "expected_failures.txt", "# A comment.\nsum/listed\n")
	return root
}

// Runs the program over the package of `root` with `arguments`, through a shell that `posix_spawn`
// starts, as `testkit.child_run` does.
run_program :: proc(
	t: ^testing.T,
	root: string,
	arguments: ..string,
	loc := #caller_location,
) -> (
	run: Run,
	ok: bool,
) {
	program, found := testkit.bin_exe("expression-test")
	if !testing.expect(t, found, "MLN_BIN_EXE_EXPRESSION_TEST names no expression-test program", loc = loc) {
		return
	}
	out := testkit.temp_dir(t)
	stdout := strings.concatenate({out, "/stdout"}, context.temp_allocator)
	stderr := strings.concatenate({out, "/stderr"}, context.temp_allocator)
	argv := make([dynamic]cstring, context.temp_allocator)
	SCRIPT :: `root=$0 program=$1 out=$2 err=$3; shift 3; MLN_TEST_REPO_ROOT=$root exec "$program" "$@" >"$out" 2>"$err"`
	append(&argv, "/bin/sh", "-c", SCRIPT)
	for argument in ([]string{root, program, stdout, stderr}) {
		append(&argv, strings.clone_to_cstring(argument, context.temp_allocator))
	}
	for argument in arguments {
		append(&argv, strings.clone_to_cstring(argument, context.temp_allocator))
	}
	append(&argv, nil)
	pid: posix.pid_t
	spawn_err := posix.posix_spawn(&pid, "/bin/sh", nil, nil, raw_data(argv), posix.environ)
	if !testing.expectf(t, spawn_err == .NONE, "running %s: %v", program, posix.strerror(spawn_err), loc = loc) {
		return
	}
	status: c.int
	for posix.waitpid(pid, &status, {}) == -1 {
		if !testing.expect_value(t, posix.errno(), posix.Errno.EINTR, loc = loc) {
			return
		}
	}
	stdout_bytes, stdout_err := os.read_entire_file(stdout, context.temp_allocator)
	stderr_bytes, stderr_err := os.read_entire_file(stderr, context.temp_allocator)
	testing.expect_value(t, stdout_err, nil, loc = loc)
	testing.expect_value(t, stderr_err, nil, loc = loc)
	run = {
		stdout = string(stdout_bytes),
		stderr = string(stderr_bytes),
		status = posix.WIFEXITED(status) ? int(posix.WEXITSTATUS(status)) : -1,
	}
	return run, true
}

@(test)
port__main__an_unknown_argument_is_a_usage_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	root := repository(t)
	for argument in ([]string{"--help", "sum", ""}) {
		run := run_program(t, root, "-v", argument) or_continue
		testing.expect_value(t, run, Run{stderr = USAGE, status = 2})
	}
}

// The status is 1 only for a failure that `expected_failures.txt` doesn't list.
@(test)
port__main__exits_1_on_an_unexpected_failure :: proc(t: ^testing.T) {
	testkit.begin(t)
	root := repository(t)
	if run, ok := run_program(t, root); ok {
		testing.expect_value(t, run, Run{stdout = "1 passed (33.3%)\n2 failed (66.7%)\n", status = 1})
	}
	if run, ok := run_program(t, root, "--filter", "/listed"); ok {
		testing.expect_value(t, run, Run{stdout = "1 failed (100.0%)\n", status = 0})
	}
	if run, ok := run_program(t, root, "--verbose", "-f", "unlisted"); ok {
		testing.expect_value(t, run.status, 1)
		testing.expectf(t, strings.has_prefix(run.stdout, "* failed sum/unlisted\n"), "%s", run.stdout)
	}
}

// The last filter counts, and one with no value filters nothing.
@(test)
port__main__the_last_filter_counts :: proc(t: ^testing.T) {
	testkit.begin(t)
	root := repository(t)
	if run, ok := run_program(t, root, "-f", "unlisted", "--filter", "right"); ok {
		testing.expect_value(t, run, Run{stdout = "1 passed (100.0%)\n", status = 0})
	}
	if run, ok := run_program(t, root, "-f", "right", "-f"); ok {
		testing.expect_value(t, run, Run{stdout = "1 passed (33.3%)\n2 failed (66.7%)\n", status = 1})
	}
}

// A file that isn't as it should be is reported, and the status is 1.
@(test)
port__main__a_missing_file_is_reported :: proc(t: ^testing.T) {
	testkit.begin(t)
	root := repository(t)
	list := strings.concatenate(
		{root, "/upstream/tools/expression-test/expected_failures.txt"},
		context.temp_allocator,
	)
	testing.expect_value(t, os.remove(list), nil)
	if run, ok := run_program(t, root, "-f", "right"); ok {
		testing.expect_value(t, run.stdout, "1 passed (100.0%)\n")
		testing.expect_value(t, run.status, 1)
		testing.expectf(
			t,
			strings.has_prefix(run.stderr, "expression-test: expected_failures.txt: "),
			"%s",
			run.stderr,
		)
	}
	tests := fmt.tprintf("%s/upstream/tools/expression-test/testdata/mln-rs", root)
	testing.expect_value(t, os.remove_all(tests), nil)
	if run, ok := run_program(t, root); ok {
		testing.expect_value(t, run.stdout, "")
		testing.expect_value(t, run.status, 1)
		testing.expectf(t, strings.has_prefix(run.stderr, "expression-test: no tests in "), "%s", run.stderr)
	}
}
