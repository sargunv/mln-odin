#+test
#+private file
package mln_support

// A crash ends its process, so these tests rerun this test binary as a child
// on one fixture test (`port__context__fixture__*`), which crashes there and
// is read from outside. A fixture does its work only in such a child, where
// CHILD_ENV names the case; in an ordinary run it returns at once and passes.

import "base:runtime"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "mln:support/testkit"

CHILD_ENV :: "MLN_SUPPORT_CRASH_CASE"
// The child's exit status when `abort()` raised SIGABRT, from the fixture's
// handler: exiting there keeps the system's crash reporter out of the test.
ABORTED_STATUS :: 86

child_case :: proc() -> string {
	return os.get_env(CHILD_ENV, context.temp_allocator)
}

// Runs fixture `test` of this binary in a child with CHILD_ENV set to `name`.
child_run :: proc(
	t: ^testing.T,
	test: string,
	name: string,
	loc := #caller_location,
) -> (
	run: testkit.Child_Run,
	ok: bool,
) {
	selector := strings.concatenate({"mln_support.", test}, context.temp_allocator)
	env := strings.concatenate({CHILD_ENV, "=", name}, context.temp_allocator)
	return testkit.child_run(t, {selector}, {env}, loc)
}

expect_output :: proc(t: ^testing.T, run: testkit.Child_Run, want: string, loc := #caller_location) -> bool {
	return testing.expectf(
		t,
		strings.contains(run.output, want),
		"the child's output lacks %q:\n%s",
		want,
		run.output,
		loc = loc,
	)
}

expect_aborted :: proc(t: ^testing.T, run: testkit.Child_Run, loc := #caller_location) -> bool {
	return testing.expectf(
		t,
		run.exited && run.exit_code == ABORTED_STATUS,
		"the child ended with %d (exited %v), not by abort():\n%s",
		run.exit_code,
		run.exited,
		run.output,
		loc = loc,
	)
}

// Writes straight to stdout: a crashing process can't allocate.
write_stdout :: proc "contextless" (s: string) {
	posix.write(posix.STDOUT_FILENO, raw_data(s), uint(len(s)))
}

fixture_hook :: proc "contextless" (prefix, message: string, loc: runtime.Source_Code_Location) {
	write_stdout("hook[")
	write_stdout(prefix)
	write_stdout("|")
	write_stdout(message)
	write_stdout("]\n")
	if message == "crash in the hook" {
		context = thread_context(heap_allocator())
		crash("Panic", "second crash", #location())
	}
}

on_abort :: proc "c" (_: posix.Signal) {
	write_stdout("aborted\n")
	posix._exit(ABORTED_STATUS)
}

@(test)
port__context__fixture__crashes :: proc(t: ^testing.T) {
	testkit.begin(t)
	name := child_case()
	if name == "" {
		return
	}
	set_crash_hook(fixture_hook)
	posix.signal(.SIGABRT, on_abort)
	context = thread_context(heap_allocator())
	switch name {
	case "assert":
		ok := len(name) == 0
		assert(ok, "the invariant broke")
	case "bounds":
		xs := []int{1, 2, 3}
		i := len(name) // 6
		write_stdout("unreachable" if xs[i] == 0 else "unreachable")
	case "oom":
		backing: [64]u8
		arena: mem.Arena
		mem.arena_init(&arena, backing[:])
		root := Abort_On_Oom{mem.arena_allocator(&arena)}
		_, _ = make([]u8, 1024, abort_on_oom(&root))
	case "hook":
		crash("Panic", "crash in the hook", #location())
	case "set_process_allocator":
		backing: [64]u8
		arena: mem.Arena
		mem.arena_init(&arena, backing[:])
		mine := mem.arena_allocator(&arena)
		write_stdout("installed\n" if set_process_allocator(mine) else "refused\n")
		write_stdout("fixed\n" if process_allocator().data == &arena else "not fixed\n")
		write_stdout("refused\n" if !set_process_allocator(heap_allocator()) else "installed twice\n")
		return
	}
	write_stdout("did not crash\n")
}

@(test)
port__context__assert_logs_the_crash_then_aborts :: proc(t: ^testing.T) {
	testkit.begin(t)
	run, ok := child_run(t, "port__context__fixture__crashes", "assert")
	if !ok {
		return
	}
	expect_output(t, run, "|the invariant broke]")
	expect_output(t, run, "context_test.odin(") // the stderr line starts with the location
	expect_output(t, run, ": the invariant broke\n")
	expect_output(t, run, "aborted")
	expect_aborted(t, run)
}

@(test)
port__context__bounds_check_failure_reaches_the_crash_proc :: proc(t: ^testing.T) {
	testkit.begin(t)
	run, ok := child_run(t, "port__context__fixture__crashes", "bounds")
	if !ok {
		return
	}
	expect_output(t, run, "hook[Bounds check failed|6 is out of range 0..<3]")
	expect_output(t, run, "aborted")
	expect_aborted(t, run)
}

@(test)
port__context__allocation_failure_logs_rusts_text_then_aborts :: proc(t: ^testing.T) {
	testkit.begin(t)
	run, ok := child_run(t, "port__context__fixture__crashes", "oom")
	if !ok {
		return
	}
	expect_output(t, run, "hook[" + CRASH_PREFIX_OUT_OF_MEMORY + "|memory allocation of 1024 bytes failed]")
	expect_output(t, run, CRASH_PREFIX_OUT_OF_MEMORY + ": memory allocation of 1024 bytes failed\n")
	expect_output(t, run, "aborted")
	expect_aborted(t, run)
}

@(test)
port__context__a_crash_inside_the_hook_still_aborts :: proc(t: ^testing.T) {
	testkit.begin(t)
	run, ok := child_run(t, "port__context__fixture__crashes", "hook")
	if !ok {
		return
	}
	expect_output(t, run, "hook[Panic|crash in the hook]")
	testing.expectf(
		t,
		!strings.contains(run.output, "hook[Panic|second crash]"),
		"the hook ran twice:\n%s",
		run.output,
	)
	expect_output(t, run, "Panic: crash in the hook\n")
	expect_output(t, run, "Panic: second crash\n")
	expect_aborted(t, run)
}

@(test)
port__context__set_process_allocator_works_only_before_first_use :: proc(t: ^testing.T) {
	testkit.begin(t)
	run, ok := child_run(t, "port__context__fixture__crashes", "set_process_allocator")
	if !ok {
		return
	}
	expect_output(t, run, "installed\nfixed\nrefused\n")
	// Here the allocator has been read already.
	before := process_allocator()
	testing.expect(t, !set_process_allocator(runtime.nil_allocator()))
	after := process_allocator()
	testing.expect(t, before.procedure == after.procedure && before.data == after.data)
}

@(test)
port__context__thread_context_uses_the_owners_allocator_and_crash :: proc(t: ^testing.T) {
	testkit.begin(t)
	c := thread_context(context.allocator)
	testing.expect(t, c.allocator.procedure == context.allocator.procedure)
	testing.expect(t, c.allocator.data == context.allocator.data)
	testing.expect(t, c.assertion_failure_proc == crash)
	testing.expect(t, c.temp_allocator.procedure != nil)
	previous := set_crash_hook(nil)
	testing.expect(t, set_crash_hook(previous) == nil)
}
