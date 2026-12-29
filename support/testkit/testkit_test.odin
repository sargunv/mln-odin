#+test
#+private file
package mln_support_testkit

import "core:log"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"

// A hung test fails and the others run: a fixture that blocks forever past its
// timeout fails with the runner's timeout message, its cleanup still runs, the
// fixture beside it passes, and the child exits with the runner's failure
// status instead of hanging or crashing.
@(test)
port__testkit__a_hung_test_fails_and_the_run_goes_on :: proc(t: ^testing.T) {
	begin(t)
	if !require_service(t, HAS_THREAD_END, "the end of another thread") {
		return
	}
	run, ok := child_run(t, {"port__testkit__fixture__hangs", "port__testkit__fixture__passes"})
	if !ok {
		return
	}
	testing.expectf(t, run.exited, "the child ended on a signal:\n%s", run.output)
	testing.expectf(t, run.exit_code == 1, "the child exited with %d:\n%s", run.exit_code, run.output)
	expect_output(t, run, "Test timed out after")
	expect_output(t, run, "the hung fixture's cleanup ran")
	expect_output(t, run, "Finished 2 tests")
	expect_output(t, run, "1 test failed.")
	expect_output(t, run, "port__testkit__fixture__hangs")
}

@(test)
port__testkit__fixture__hangs :: proc(t: ^testing.T) {
	begin(t, 200 * time.Millisecond)
	if !in_child_run() {
		return
	}
	testing.cleanup(t, proc(_: rawptr) {log.info("the hung fixture's cleanup ran")}, nil)
	mutex: sync.Mutex
	never: sync.Cond
	sync.mutex_lock(&mutex)
	for {
		sync.cond_wait(&never, &mutex)
	}
}

@(test)
port__testkit__fixture__passes :: proc(t: ^testing.T) {
	begin(t)
}

when ODIN_OS == .Darwin {
	// A device lets the test go on.
	@(test)
	port__testkit__require_metal_goes_on_with_a_device :: proc(t: ^testing.T) {
		begin(t)
		testing.expect(t, require_metal(t, true))
	}

	// Without a device the test ends early, passing, and says it skipped.
	@(test)
	port__testkit__require_metal_skips_without_a_device :: proc(t: ^testing.T) {
		begin(t)
		run, ok := child_run(t, {"port__testkit__fixture__needs_metal"}, {REQUIRE_METAL_ENV + "="})
		if !ok {
			return
		}
		testing.expectf(
			t,
			run.exited && run.exit_code == 0,
			"the child exited with %d:\n%s",
			run.exit_code,
			run.output,
		)
		expect_output(t, run, "skipped: no Metal device")
		expect_output(t, run, "The test was successful.")
	}

	// With `MLN_REQUIRE_METAL` set, a missing device fails the test.
	@(test)
	port__testkit__require_metal_fails_without_a_device_when_required :: proc(t: ^testing.T) {
		begin(t)
		run, ok := child_run(t, {"port__testkit__fixture__needs_metal"}, {REQUIRE_METAL_ENV + "=1"})
		if !ok {
			return
		}
		testing.expectf(
			t,
			run.exited && run.exit_code == 1,
			"the child exited with %d:\n%s",
			run.exit_code,
			run.output,
		)
		expect_output(t, run, "no Metal device, and MLN_REQUIRE_METAL is set")
		expect_output(t, run, "The test failed.")
	}

	@(test)
	port__testkit__fixture__needs_metal :: proc(t: ^testing.T) {
		begin(t)
		if !in_child_run() {
			return
		}
		if !require_metal(t, false) {
			return
		}
		testing.fail(t)
	}
}

// A test of what the library has not on this system ends early, passing, and
// says what that is.
@(test)
port__testkit__require_service_goes_on_only_where_the_library_has_it :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, require_service(t, true, "a clock"))
	run, ok := child_run(t, {"port__testkit__fixture__needs_a_service"})
	if !ok {
		return
	}
	testing.expectf(t, run.exited && run.exit_code == 0, "the child exited with %d:\n%s", run.exit_code, run.output)
	expect_output(t, run, "port__testkit__fixture__needs_a_service()] not on this system: a crystal ball")
	expect_output(t, run, "The test was successful.")
}

@(test)
port__testkit__only_a_machine_without_a_device_misses_one :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, device_missing("No Metal device"))
	testing.expect(t, device_missing("render-test: No Vulkan compatible GPU found\n"))
	testing.expect(t, !device_missing("this build has no Vulkan backend"))
	testing.expect(t, !device_missing(""))
}

@(test)
port__testkit__fixture__needs_a_service :: proc(t: ^testing.T) {
	begin(t)
	if !in_child_run() || !require_service(t, false, "a crystal ball") {
		return
	}
	testing.fail(t)
}

// Without `MLN_RUN_IGNORED` an ignored test ends early, passing, and says why;
// with it, the test goes on.
@(test)
port__testkit__require_ignored_runs_only_when_asked :: proc(t: ^testing.T) {
	begin(t)
	run, ok := child_run(t, {"port__testkit__fixture__ignored"})
	if !ok {
		return
	}
	testing.expectf(t, run.exited && run.exit_code == 0, "the child exited with %d:\n%s", run.exit_code, run.output)
	expect_output(t, run, "The test was successful.")
	if RUN_IGNORED {
		expect_output(t, run, "the ignored body ran")
		testing.expectf(
			t,
			!strings.contains(run.output, "ignored: needs network access"),
			"the child skipped:\n%s",
			run.output,
		)
	} else {
		expect_output(t, run, "ignored: needs network access")
		testing.expectf(
			t,
			!strings.contains(run.output, "the ignored body ran"),
			"the ignored body ran:\n%s",
			run.output,
		)
	}
}

@(test)
port__testkit__fixture__ignored :: proc(t: ^testing.T) {
	begin(t)
	if !in_child_run() {
		return
	}
	if !require_ignored(t, "needs network access") do return
	log.info("the ignored body ran")
}

// A binary's path comes from `MLN_BIN_EXE_<NAME>`, its name in upper case
// with `-` as `_`; an unset or empty variable is no path.
@(test)
port__testkit__bin_exe_reads_the_binarys_variable :: proc(t: ^testing.T) {
	begin(t)
	run, ok := child_run(
		t,
		{"port__testkit__fixture__print_bin_exes"},
		{BIN_EXE_ENV_PREFIX + "RENDER_TEST=/build/render-test", BIN_EXE_ENV_PREFIX + "EMPTY="},
	)
	if !ok {
		return
	}
	testing.expectf(t, run.exited && run.exit_code == 0, "the child exited with %d:\n%s", run.exit_code, run.output)
	expect_output(t, run, "\nrender-test: /build/render-test true\n")
	expect_output(t, run, "\nempty:  false\n")
	expect_output(t, run, "\nmissing-binary:  false\n")
}

@(test)
port__testkit__fixture__print_bin_exes :: proc(t: ^testing.T) {
	begin(t)
	if !in_child_run() {
		return
	}
	for name in ([]string{"render-test", "empty", "missing-binary"}) {
		path, ok := bin_exe(name)
		log.infof("\n%s: %s %v\n", name, path, ok)
	}
}
