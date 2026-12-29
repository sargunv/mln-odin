#+test
#+private file
package mln_tools_render_test_main

import "core:os"
import "core:strings"
import "core:testing"

import "mln:support/testkit"
import "mln:sys/platform"

// The variable that gives a child run the program's argument vector, its name
// included, one argument per line; empty for a vector without arguments.
ARGV_ENV :: "MLN_RENDER_TEST_ARGV"

// The backend that `build.sh render-test` draws with on this system by default, and the
// manifest of its run.
BACKEND :: "metal" when ODIN_OS == .Darwin else "vulkan"
MANIFEST :: "manifests/macos-metal.json" when ODIN_OS == .Darwin else "manifests/linux-vulkan.json"

// The child's side of `run_main`, nothing in any other run.
@(test)
port__main__fixture__runs_main :: proc(t: ^testing.T) {
	testkit.begin(t)
	argv, set := platform.environment_lookup(ARGV_ENV, context.temp_allocator)
	if !testkit.in_child_run() || !set {
		return
	}
	os.args = nil if argv == "" else strings.split(argv, "\n", context.temp_allocator)
	main()
}

// Runs the program with the argument vector `argv` in a child. What it returns
// lives in temp memory, and its output holds the child's test runner's too.
start_main :: proc(t: ^testing.T, argv: []string, loc := #caller_location) -> testkit.Child_Run {
	joined := strings.join(argv, "\n", context.temp_allocator)
	env := []string {
		strings.concatenate({ARGV_ENV, "=", joined}, context.temp_allocator),
		// As `build.sh render-test` runs the program.
		"MLN_RENDER_BACKEND=" + BACKEND,
	}
	return testkit.child_run(t, {"port__main__fixture__runs_main"}, env, loc = loc) or_else {}
}

expect_exit :: proc(t: ^testing.T, child: testkit.Child_Run, exit_code: int, loc := #caller_location) {
	testing.expectf(
		t,
		child.exited && child.exit_code == exit_code,
		"exited: %v, with status %d, not %d:\n%s",
		child.exited,
		child.exit_code,
		exit_code,
		child.output,
		loc = loc,
	)
}

// `start_main`, whose program must exit with `exit_code`: its output.
run_main :: proc(t: ^testing.T, argv: []string, exit_code: int, loc := #caller_location) -> string {
	child := start_main(t, argv, loc = loc)
	expect_exit(t, child, exit_code, loc = loc)
	return child.output
}

@(test)
port__main__takes_the_arguments_after_the_program_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	help := run_main(t, {"render-test", "--help"}, 0)
	testing.expect(t, strings.contains(help, "Usage: render-test --manifest"), help)
	unknown := run_main(t, {"--help", "--first"}, 2)
	testing.expect(t, strings.contains(unknown, "unknown option \"--first\"\n\nUsage: render-test"), unknown)
	// No program name, no arguments.
	for argv in ([?][]string{{}, {"render-test"}}) {
		none := run_main(t, argv, 2)
		testing.expect(t, strings.contains(none, "--manifest is required"), none)
	}
}

// Windows' arguments are UTF-16.
when ODIN_OS != .Windows {
	@(test)
	port__main__refuses_an_argument_that_is_not_utf8 :: proc(t: ^testing.T) {
		testkit.begin(t)
		output := run_main(t, {"render-test", "--help", "a\xff"}, 1)
		testing.expect(t, strings.contains(output, "render-test: an argument is not valid UTF-8: a\ufffd\n"), output)
		testing.expect(t, !strings.contains(output, "Usage"), output)
	}
}

@(test)
port__main__runs_a_worker_and_logs_its_error_to_stderr :: proc(t: ^testing.T) {
	testkit.begin(t)
	directory := testkit.temp_dir(t)
	output := run_main(t, {"render-test", "--render-test-worker", directory}, 1)
	testing.expect(
		t,
		strings.contains(output, "ERROR render_test::jobs: Failed to read the worker run file path="),
		output,
	)
}

// Renders with the library's factory of its own registry, which has the
// projection that the test draws in.
@(test)
port__main__renders_a_test_on_the_runners_registry :: proc(t: ^testing.T) {
	testkit.begin(t)
	directory := testkit.temp_dir(t)
	argv := []string {
		"render-test",
		"--manifest",
		testkit.crate_file("tools/render-test", MANIFEST),
		"--output",
		directory,
		"--filter",
		"^static/projection/national-grid/crosshairs$",
	}
	child := start_main(t, argv)
	if !testkit.require_device(t, !testkit.device_missing(child.output)) do return
	expect_exit(t, child, 0)
	testing.expect(t, strings.contains(child.output, "\n1 passed (100.0%)\n"), child.output)
}
