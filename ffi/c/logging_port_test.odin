#+test
#+private file
package mln_ffi_c

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:testing"
import "mln:support"
import "mln:support/testkit"

NESTED_CALL :: "the handler's call: "

// Logs a record of its own for each that it gets.
log_nested :: proc "c" (
	user_data: rawptr,
	severity_: mln_log_severity,
	event: mln_log_event,
	code: i64,
	message_: mln_buffer_view,
) {
	context = library_context()
	fmt.eprintfln(NESTED_CALL + "%s", string(([^]u8)(message_.data)[:message_.size]))
	support.log_event(.Error, "mln_engine::database", "nested record", {"code", i64(7)})
}

// A record that the host's code logs in its log callback doesn't call the
// callback again: it goes to the platform's log. In a child, whose stderr the
// test reads.
@(test)
port__logging__a_record_logged_in_the_handler_goes_to_the_platform_log :: proc(t: ^testing.T) {
	testkit.begin(t)
	if testkit.in_child_run() {
		log_state_take()
		testing.expect_value(t, set_async({}), mln_status.OK)
		handler_ := mln_log_handler {
			size     = size_of(mln_log_handler),
			callback = log_nested,
		}
		testing.expect_value(t, set(&handler_), mln_status.OK)
		support.log_event(.Warn, "mln_engine::general", "outer record")
		support.log_event(.Warn, "mln_engine::general", "second record")
		return
	}
	run_, ok := testkit.child_run(t, {#procedure})
	if !ok {
		return
	}
	testing.expectf(t, run_.exited && run_.exit_code == 0, "the child failed:\n%s", run_.output)
	calls := make([dynamic]string, context.temp_allocator)
	nested := 0
	for line in strings.split_lines(run_.output, context.temp_allocator) {
		if strings.has_prefix(line, NESTED_CALL) {
			append(&calls, line)
		}
		if strings.has_prefix(line, "[ERROR] {") && strings.has_suffix(line, "}[Database](7): nested record") {
			nested += 1
		}
	}
	testing.expect_value(t, nested, 2)
	if testing.expectf(t, len(calls) == 2, "the child printed:\n%s", run_.output) {
		testing.expect_value(t, calls[0], NESTED_CALL + "outer record")
		testing.expect_value(t, calls[1], NESTED_CALL + "second record")
	}
}

CRASH_CALL :: "crash record: "

print_crash :: proc "c" (
	user_data: rawptr,
	severity_: mln_log_severity,
	event: mln_log_event,
	code: i64,
	message_: mln_buffer_view,
) {
	context = library_context()
	fmt.eprintfln(CRASH_CALL + "%v %v %s", severity_, event, string(([^]u8)(message_.data)[:message_.size]))
}

HOST_HOOK :: "the host's hook: "

host_hook :: proc "contextless" (prefix, message_: string, loc: runtime.Source_Code_Location) {
	context = support.thread_context(support.process_allocator())
	fmt.eprintfln(HOST_HOOK + "%s", message_)
}

// Runs the calling test in a child that `crash_in_child` ends, and returns the
// lines that it printed with one of the two prefixes, in temp memory.
crash_lines :: proc(t: ^testing.T, test: string) -> []string {
	run_, ok := testkit.child_run(t, {test})
	if !ok {
		return nil
	}
	testing.expectf(t, !run_.exited || run_.exit_code != 0, "the child passed:\n%s", run_.output)
	lines := make([dynamic]string, context.temp_allocator)
	for line in strings.split_lines(run_.output, context.temp_allocator) {
		if strings.has_prefix(line, CRASH_CALL) || strings.has_prefix(line, HOST_HOOK) {
			append(&lines, line)
		}
	}
	return lines[:]
}

crash_in_child :: proc(t: ^testing.T, crash: proc()) {
	support.set_crash_hook(host_hook)
	log_state_take()
	handler_ := mln_log_handler {
		size     = size_of(mln_log_handler),
		callback = print_crash,
	}
	testing.expect_value(t, set(&handler_), mln_status.OK)
	context = library_context()
	crash()
}

expect_crash_lines :: proc(t: ^testing.T, lines: []string, message_: string, loc := #caller_location) {
	if !testing.expectf(t, len(lines) == 2, "%v", lines, loc = loc) {
		return
	}
	testing.expect(
		t,
		strings.has_prefix(lines[0], CRASH_CALL + "ERROR CRASH The library panicked at "),
		lines[0],
		loc = loc,
	)
	testing.expect(t, strings.has_suffix(lines[0], fmt.tprintf(": %s", message_)), lines[0], loc = loc)
	testing.expect_value(t, lines[1], fmt.tprintf(HOST_HOOK + "%s", message_), loc = loc)
}

// The library's hook calls the one it replaced, after its own report.
@(test)
port__logging__a_crash_still_reaches_the_hook_that_was_set_before :: proc(t: ^testing.T) {
	testkit.begin(t)
	if testkit.in_child_run() {
		crash_in_child(t, proc() {panic("both hooks")})
		return
	}
	expect_crash_lines(t, crash_lines(t, #procedure), "both hooks")
}

@(test)
port__logging__an_allocation_failure_reaches_the_handler_as_a_crash :: proc(t: ^testing.T) {
	testkit.begin(t)
	if testkit.in_child_run() {
		crash_in_child(t, proc() {
			_, _ = runtime.mem_alloc(1 << 62, 16, support.process_allocator())
		})
		return
	}
	expect_crash_lines(t, crash_lines(t, #procedure), "memory allocation of 4611686018427387904 bytes failed")
}

// The check that `mln_log_set_callback` and `mln_log_set_async_severity_mask`
// make of their arguments leaves the handler that was set.
@(test)
port__logging__a_refused_handler_or_mask_changes_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_state_take()
	testing.expect_value(t, set_async({}), mln_status.OK)
	probe := probe_create("refused: ")
	defer support.arc_release(probe)
	handler_ := handler(probe)
	testing.expect_value(t, set(&handler_), mln_status.OK)

	diagnostic_ := sized(mln_diagnostic)
	unknown := transmute(mln_log_severity_flags)u32(1)
	testing.expect_value(
		t,
		_export_mln_log_set_async_severity_mask(unknown | {.ERROR}, &diagnostic_),
		mln_status.INVALID_ARGUMENT,
	)
	message_ := string(cstring(&diagnostic_.message[0]))
	testing.expect(t, strings.contains(message_, "log async severity mask"), message_)
	refused := mln_log_handler {
		size                = size_of(mln_log_handler),
		callback            = print_crash,
		platform_severities = unknown,
	}
	testing.expect_value(t, _export_mln_log_set_callback(&refused, &diagnostic_), mln_status.INVALID_ARGUMENT)
	message_ = string(cstring(&diagnostic_.message[0]))
	testing.expect(t, strings.contains(message_, "log handler platform_severities"), message_)
	refused.platform_severities = {}
	refused.callback = nil
	testing.expect_value(t, _export_mln_log_set_callback(&refused, &diagnostic_), mln_status.INVALID_ARGUMENT)
	testing.expect_value(t, string(cstring(&diagnostic_.message[0])), "log handler requires a callback")

	support.log_event(.Error, "mln_engine::database", "refused: one", {"code", max(u64)}, {"big", max(u64)})
	records := probe_records(probe)
	if testing.expect_value(t, len(records), 1) {
		testing.expect_value(t, records[0].message, "refused: one big=18446744073709551615")
		testing.expect_value(t, records[0].event, mln_log_event.DATABASE)
		// A code past an `i64` is its largest.
		testing.expect_value(t, records[0].code, max(i64))
	}
}

// A handler on a queue gets each record, whose text it keeps, in dispatch, and
// its release after them.
@(test)
port__logging__a_queued_handler_gets_its_records_in_dispatch :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_state_take()
	testing.expect_value(t, set_async({}), mln_status.OK)
	probe := probe_create("queued: ")
	defer support.arc_release(probe)
	queue_handle := queue_()
	handler_ := handler(probe)
	handler_.queue = queue_handle
	testing.expect_value(t, set(&handler_), mln_status.OK)
	support.log_event(.Warn, "mln_engine::general", "queued: one")
	support.log_event(.Error, "mln_engine::general", "queued: two")
	testing.expect_value(t, len(probe_records(probe)), 0)
	testing.expect_value(t, set(nil), mln_status.OK)
	testing.expect(t, !probe.released)
	testing.expect_value(t, _export_mln_delivery_queue_dispatch(queue_handle, nil), mln_status.OK)
	records := probe_records(probe)
	if testing.expect_value(t, len(records), 2) {
		testing.expect_value(t, records[0].message, "queued: one")
		testing.expect_value(t, records[0].severity, mln_log_severity.WARNING)
		testing.expect_value(t, records[1].message, "queued: two")
	}
	testing.expect(t, probe.released)
	tests_dispose(queue_handle)
}

QUEUED_CALL :: "queued record: "

print_queued :: proc "c" (
	user_data: rawptr,
	severity_: mln_log_severity,
	event: mln_log_event,
	code: i64,
	message_: mln_buffer_view,
) {
	context = library_context()
	fmt.eprintfln(QUEUED_CALL + "%v %v %s", severity_, event, string(([^]u8)(message_.data)[:message_.size]))
}

crash_queue: mln_delivery_queue // the child's, for `dispatch_after_the_crash`

// Dispatches the queue once the crash's report returned, as a host's wake or
// another thread of its does before the process ends.
dispatch_after_the_crash :: proc "contextless" (prefix, message_: string, loc: runtime.Source_Code_Location) {
	context = library_context()
	fmt.eprintfln("dispatching")
	status_ := _export_mln_delivery_queue_dispatch(crash_queue, nil)
	fmt.eprintfln("dispatched: %d", i32(status_))
}

// A crash's record for a queued handler waits in its queue, and keeps its text
// after the report that made it returned.
@(test)
port__logging__a_queued_handler_gets_a_crash_in_dispatch :: proc(t: ^testing.T) {
	testkit.begin(t)
	if testkit.in_child_run() {
		support.set_crash_hook(dispatch_after_the_crash)
		log_state_take()
		crash_queue = queue_()
		handler_ := mln_log_handler {
			size     = size_of(mln_log_handler),
			callback = print_queued,
			queue    = crash_queue,
		}
		testing.expect_value(t, set(&handler_), mln_status.OK)
		context = library_context()
		crash := proc() {panic("while queued")}
		crash()
		return
	}
	run_, ok := testkit.child_run(t, {#procedure})
	if !ok {
		return
	}
	testing.expectf(t, !run_.exited || run_.exit_code != 0, "the child passed:\n%s", run_.output)
	// The child's runner logs from its main thread: a line of its can stand between
	// two of the test's.
	printed := strings.builder_make(context.temp_allocator)
	lines := run_.output
	for line in strings.split_lines_iterator(&lines) {
		if !strings.has_prefix(line, "[INFO ] ---") {
			fmt.sbprintln(&printed, line)
		}
	}
	_, _, rest := strings.partition(strings.to_string(printed), "dispatching\n")
	record, _, end := strings.partition(rest, "\n")
	testing.expectf(
		t,
		strings.has_prefix(record, QUEUED_CALL + "ERROR CRASH The library panicked at ") &&
		strings.has_suffix(record, ": while queued"),
		"the child printed:\n%s",
		run_.output,
	)
	testing.expectf(t, strings.has_prefix(end, "dispatched: 0\n"), "the child printed:\n%s", run_.output)
	testing.expect_value(t, strings.count(run_.output, QUEUED_CALL), 1)
}

// A severity of the async mask reaches the handler on the thread that logged it
// while no thread can start, and on the log thread from when one can. In a child,
// which takes every thread that the system lets a process have.
@(test)
port__logging__a_record_is_delivered_at_once_while_the_log_thread_cannot_start :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.in_child_run() {
		run_, ok := testkit.child_run(t, {#procedure})
		if !ok {
			return
		}
		testing.expectf(t, run_.exited && run_.exit_code == 0, "the child failed:\n%s", run_.output)
		return
	}
	log_state_take()
	testing.expect_value(t, set_async(MLN_LOG_SEVERITY_FLAG_ALL), mln_status.OK)
	probe := probe_create("no thread: ")
	defer support.arc_release(probe)
	handler_ := handler(probe)
	testing.expect_value(t, set(&handler_), mln_status.OK)

	gate: sync.Mutex
	sync.mutex_lock(&gate)
	threads := make([dynamic]posix.pthread_t)
	defer delete(threads)
	attr: posix.pthread_attr_t
	posix.pthread_attr_init(&attr)
	defer posix.pthread_attr_destroy(&attr)
	SMALLEST_STACK :: 16 * 1024
	posix.pthread_attr_setstacksize(&attr, SMALLEST_STACK)
	refused: posix.Errno
	for refused == .NONE {
		thread_: posix.pthread_t
		refused = posix.pthread_create(&thread_, &attr, proc "c" (gate: rawptr) -> rawptr {
				sync.mutex_lock((^sync.Mutex)(gate))
				sync.mutex_unlock((^sync.Mutex)(gate))
				return nil
			}, &gate)
		if refused == .NONE {
			append(&threads, thread_)
		}
	}
	testing.expect_value(t, refused, posix.Errno.EAGAIN)
	support.log_event(.Warn, "mln_engine::general", "no thread: one")
	records := probe_records(probe)
	sync.mutex_unlock(&gate)
	for thread_ in threads {
		posix.pthread_join(thread_, nil)
	}
	if testing.expect_value(t, len(records), 1) {
		testing.expect_value(t, records[0].message, "no thread: one")
		testing.expect_value(t, records[0].thread, sync.current_thread_id())
	}

	support.log_event(.Warn, "mln_engine::general", "no thread: two")
	testing.expect_value(t, set(nil), mln_status.OK)
	probe_wait_for_release(probe)
	records = probe_records(probe)
	if testing.expect_value(t, len(records), 2) {
		testing.expect_value(t, records[1].message, "no thread: two")
		testing.expect(t, records[1].thread != sync.current_thread_id())
	}
}
