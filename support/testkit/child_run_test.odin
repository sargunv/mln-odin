#+test
package mln_support_testkit

// What a test runner reports cannot be checked from inside the test it
// reports on, so testkit's tests rerun this test binary with `child_run` on a
// few fixture tests (`port__testkit__fixture__*`) and read what the runner
// printed. A fixture does its work only in such a child (`in_child_run`); in
// an ordinary run it returns at once and passes.

import "core:log"
import "core:os"
import "core:strings"
import "core:testing"

// Fails the test unless the child's output contains `want`, showing the
// output.
@(private)
expect_output :: proc(t: ^testing.T, run: Child_Run, want: string, loc := #caller_location) -> bool {
	return testing.expectf(
		t,
		strings.contains(run.output, want),
		"the child's output lacks %q:\n%s",
		want,
		run.output,
		loc = loc,
	)
}

@(private = "file")
PROBE_ENV :: "MLN_TESTKIT_PROBE"

// The child sees `CHILD_RUN_ENV`, the variables the parent passes, and those
// replace inherited ones of the same key.
@(test)
port__testkit__child_run_sets_the_childs_environment :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, !in_child_run())
	run, ok := child_run(t, {"port__testkit__fixture__print_environment"}, {PROBE_ENV + "=a value", "HOME=/replaced"})
	if !ok {
		return
	}
	testing.expectf(t, run.exited && run.exit_code == 0, "the child exited with %d:\n%s", run.exit_code, run.output)
	expect_output(t, run, "\nin child run: true\n")
	expect_output(t, run, "\nprobe: a value\n")
	expect_output(t, run, "\nhome: /replaced\n")
	expect_output(t, run, "The test was successful.")
}

// A selector may name the test's package, as `-tests:` takes it.
@(test)
port__testkit__child_run_takes_package_qualified_names :: proc(t: ^testing.T) {
	begin(t)
	run, ok := child_run(t, {"mln_support_testkit.port__testkit__fixture__print_environment"})
	if !ok {
		return
	}
	testing.expectf(t, run.exited && run.exit_code == 0, "the child exited with %d:\n%s", run.exit_code, run.output)
	expect_output(t, run, "\nin child run: true\n")
	expect_output(t, run, "\nprobe: \n")
}

// The child's own report must not take the place of its parent's: when the
// parent then dies before it writes one, a harness would read the child's.
@(test)
port__testkit__child_run_gives_the_child_a_directory_of_its_own :: proc(t: ^testing.T) {
	begin(t)
	here, err := os.get_working_directory(context.temp_allocator)
	testing.expect_value(t, err, nil)
	run, ok := child_run(t, {"port__testkit__fixture__print_environment"})
	if !ok {
		return
	}
	expect_output(t, run, "\ndirectory: ")
	expect_output(t, run, "/work, 0 files\n")
	testing.expectf(t, !strings.contains(run.output, here), "the child ran in %s:\n%s", here, run.output)
}

@(test)
port__testkit__fixture__print_environment :: proc(t: ^testing.T) {
	begin(t)
	if !in_child_run() {
		return
	}
	log.infof("\nin child run: %v\n", in_child_run())
	log.infof("\nprobe: %s\n", os.get_env(PROBE_ENV, context.temp_allocator))
	log.infof("\nhome: %s\n", os.get_env("HOME", context.temp_allocator))
	directory, _ := os.get_working_directory(context.temp_allocator)
	files, _ := os.read_all_directory_by_path(directory, context.temp_allocator)
	directory, _ = strings.replace_all(directory, "\\", "/", context.temp_allocator)
	log.infof("\ndirectory: %s, %d files\n", directory, len(files))
}
