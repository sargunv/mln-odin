package mln_tools_render_test

// A per-test wall-clock limit for the runner, so that one test that never
// finishes (a tile waiting forever for a reply, a request loop) errors with
// "timed out" instead of blocking the whole run.
//
// The map's background work runs on worker pools, and the runner waits for its
// results. Arming the watchdog sets a deadline for the runner's thread; each
// wait of the runner checks `remaining` and `check_deadline`, and waits no
// longer than it. Once the deadline passes, `check_deadline` returns the
// `Test_Timed_Out`, and every caller returns early with it, as an error with
// `test_timed_out_message`'s text. The runner knows such an error by
// `remaining`, 0 since, turns it into an errored test and destroys the map.

import "base:intrinsics"
import "core:strings"
import "core:time"

import mln_style "mln:style"
import "mln:support"

// A test that ran out of time.
@(private)
Test_Timed_Out :: struct {
	limit:  time.Duration,
	// What the test was doing, if it said (`doing`). Borrowed: a constant.
	during: Maybe(string),
}

// Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
test_timed_out_message :: proc(self: ^Test_Timed_Out, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, "Test timed out after ")
	support.write_rust_display_f64(&b, time.duration_seconds(self.limit))
	strings.write_string(&b, " s (--timeout)")
	if during, ok := self.during.?; ok {
		strings.write_byte(&b, ' ')
		strings.write_string(&b, during)
	}
	return strings.to_string(b)
}

// When a test's time is up, and its limit.
@(private = "file")
Deadline :: struct {
	at:    time.Tick,
	limit: time.Duration,
}

// The deadline of the test that this thread runs; nil without a limit.
@(private = "file", thread_local)
test_deadline: Maybe(Deadline)

// What the test on this thread is doing, which a timeout reports. The text is a
// constant.
@(private = "file", thread_local)
current_step: Maybe(string)

// Says what the test on this thread does until the next call, such as `"while
// creating the map"`, for the message of a timeout meanwhile. nil says nothing.
// `what` must be a constant: this thread keeps it.
@(private)
doing :: proc(what: Maybe(string)) {
	current_step = what
}

// The per-test limit; `max(time.Duration)` is none.
@(private)
Watchdog :: struct {
	limit: time.Duration,
}

// Starts the limit for the test about to run on this thread, until the end of the
// caller's scope: the guard it returns stops it there.
@(private, deferred_out_by_ptr = watchdog_guard_destroy)
watchdog_arm :: proc(self: ^Watchdog) -> Watchdog_Guard {
	// A limit too far away to be a time is no limit.
	at, overflow := intrinsics.overflow_add(mln_style.clock_now(nil)._nsec, i64(self.limit))
	test_deadline = nil if overflow else Deadline{time.Tick{at}, self.limit}
	current_step = nil
	return {}
}

// Stops the limit at the end of the scope that armed it.
@(private)
Watchdog_Guard :: struct {}

// Stops the limit of this thread's test.
@(private)
watchdog_guard_destroy :: proc(self: ^Watchdog_Guard) {
	test_deadline = nil
}

// How long the test has left; not ok without a limit.
@(private, require_results)
remaining :: proc() -> (left: time.Duration, ok: bool) {
	deadline := test_deadline.? or_return
	return max(time.tick_diff(mln_style.clock_now(nil), deadline.at), 0), true
}

// The timeout that ends the test if its deadline passed, else nil. The caller
// returns early with it.
@(private, require_results)
check_deadline :: proc() -> Maybe(Test_Timed_Out) {
	if entry, armed := test_deadline.?; armed && mln_style.clock_now(nil)._nsec >= entry.at._nsec {
		return Test_Timed_Out{limit = entry.limit, during = current_step}
	}
	return nil
}
