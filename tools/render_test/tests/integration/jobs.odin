#+test
#+private file
package mln_tools_render_test_tests_integration

// `--jobs` (jobs.odin of tools/render_test) over a part of the suites, as a
// self-check: the same results and report as a run in one process, and errored
// tests when no worker runs.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"
import render_test "mln:tools/render_test"

// Tests that run, ignored ones and skipped ones.
FILTER :: "^(static/background-color|runtime/custom-layer-js|placement/debug)/"

// The result of a self-check of the tests of `FILTER`, and the text of its
// report. Free the result with `render_test.run_result_destroy`, and the report
// with `delete`.
self_check :: proc(
	t: ^testing.T,
	name: string,
	jobs: int,
	worker_program: string,
	loc := #caller_location,
) -> (
	render_test.Run_Result,
	string,
) {
	args := arguments(t, name, loc = loc)
	defer render_test.arguments_destroy(&args)
	args.self_check = true
	args.filter = strings.clone(FILTER, args.allocator)
	args.jobs = jobs
	delete(args.worker_program.? or_else "", args.allocator)
	args.worker_program = strings.clone(worker_program, args.allocator)
	result := run(t, &args, nil, loc = loc)
	stem, _ := support.path_file_stem(args.manifest)
	file := strings.concatenate({stem, ".html"}, context.temp_allocator)
	path := support.path_join(args.output, file, context.temp_allocator)
	report, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.fail_now(t, fmt.tprintf("could not read %s: %s", path, os.error_string(err)), loc)
	}
	if invalid, valid := support.utf8_validate(report); !valid {
		text := strings.builder_make(context.temp_allocator)
		support.utf8_error_format(&text, invalid)
		testing.fail_now(t, fmt.tprintf("%s: %s", path, strings.to_string(text)), loc)
	}
	work := support.path_join(args.output, ".render-test-jobs", context.temp_allocator)
	testing.expectf(t, !os.exists(work), "%s exists", work, loc = loc)
	return result, string(report)
}

@(test)
jobs__jobs_match_a_run_in_one_process :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Where there is none, `arguments` ends the test.
	worker, _ := testkit.bin_exe("render-test", context.allocator)
	defer delete(worker)
	sequential, sequential_report := self_check(t, "jobs_sequential", 1, worker)
	defer render_test.run_result_destroy(&sequential)
	defer delete(sequential_report)
	parallel, parallel_report := self_check(t, "jobs_parallel", 3, worker)
	defer render_test.run_result_destroy(&parallel)
	defer delete(parallel_report)

	testing.expect(t, render_test.run_result_passed(&sequential))
	testing.expect(t, sequential.statistics.passed > 0 && sequential.statistics.ignored_passed > 0)
	for result in sequential.results {
		testing.expectf(t, !strings.has_prefix(result.id, "runtime/custom-layer-js/"), "%s", result.id)
	}
	testing.expect_value(t, len(parallel.results), len(sequential.results))
	for i in 0 ..< min(len(parallel.results), len(sequential.results)) {
		left, right := &parallel.results[i], &sequential.results[i]
		testing.expectf(t, render_test.test_result_equal(left, right), "%v != %v", left^, right^)
	}
	testing.expect(t, parallel_report == sequential_report, "the reports differ")
}

@(test)
jobs__every_test_errors_without_workers :: proc(t: ^testing.T) {
	testkit.begin(t)
	result, report := self_check(t, "jobs_no_worker", 2, "/nonexistent/render-test")
	defer render_test.run_result_destroy(&result)
	defer delete(report)

	testing.expect(t, !render_test.run_result_passed(&result))
	testing.expect(t, result.statistics.errored > 0)
	for test in result.results {
		testing.expectf(t, test.status == .Errored, "%s: %v", test.id, test.status)
		error, errored := test.error.?
		testing.expectf(t, errored && strings.has_prefix(error, "No worker ran this test"), "%q", error)
	}
	testing.expect(t, strings.contains(report, "No worker ran this test"))
}
