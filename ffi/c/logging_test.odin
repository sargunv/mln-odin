#+test
package mln_ffi_c

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import mln_engine "mln:engine"
import "mln:support"
import "mln:support/testkit"
import "mln:sys/platform"

// The log state is the process's, so its tests take turns, and each
// restores the defaults when it ends.
@(private)
Log_State :: distinct ^sync.Mutex // Borrowed: valid for the process. Locked.

// Takes the turn until the calling block ends. Use it as a statement.
@(private, deferred_out = log_state_destroy)
log_state_take :: proc() -> Log_State {
	@(static) turn: sync.Mutex
	sync.mutex_lock(&turn)
	return Log_State(&turn)
}

// Ends the turn that `log_state_take` began, by its `deferred_out`.
@(private)
log_state_destroy :: proc(self: Log_State) {
	_export_mln_log_set_callback(nil, nil)
	_export_mln_log_set_async_severity_mask(MLN_LOG_SEVERITY_FLAG_DEFAULT, nil)
	sync.mutex_unlock((^sync.Mutex)(self))
}

@(private)
Seen :: struct {
	severity: mln_log_severity,
	event:    mln_log_event,
	code:     i64,
	message:  string, // Owned.
	thread:   int, // A `sync.current_thread_id()`.
}

// Returns memory from `allocator`; free it with `seen_destroy`.
@(private = "file", require_results)
seen_clone :: proc(self: ^Seen, allocator := context.allocator) -> Seen {
	seen := self^
	seen.message = strings.clone(self.message, allocator)
	return seen
}

// The message is from `allocator`.
@(private = "file")
seen_destroy :: proc(self: ^Seen, allocator := context.allocator) {
	delete(self.message, allocator)
	self^ = {}
}

@(private = "file", require_results)
seen_equal :: proc(a, b: ^Seen) -> bool {
	return(
		a.severity == b.severity &&
		a.event == b.event &&
		a.code == b.code &&
		a.message == b.message &&
		a.thread == b.thread \
	)
}

// What a handler saw: the records with this test's marker, and whether the
// library has released it.
//
// Its memory is `support.process_allocator()`'s, as the log thread can let go
// of it after the test has its result.
@(private)
Probe :: struct {
	using arc:          support.Arc,
	marker:             string, // Owned.
	records_mutex:      sync.Mutex,
	records:            [dynamic]Seen, // Owned. guarded by records_mutex
	released_mutex:     sync.Mutex,
	released:           bool, // guarded by released_mutex
	released_changed:   sync.Cond,
	contents_allocator: runtime.Allocator,
}

// One strong reference; let go of it with `support.arc_release`. Copies
// `marker`.
@(private, require_results)
probe_create :: proc(marker: string) -> ^Probe {
	allocator := support.process_allocator()
	probe := Probe {
		marker             = strings.clone(marker, allocator),
		records            = make([dynamic]Seen, allocator),
		contents_allocator = allocator,
	}
	return support.arc_create(probe, probe_destroy, allocator)
}

@(private = "file")
probe_destroy :: proc(self: ^Probe) {
	delete(self.marker, self.contents_allocator)
	for &seen in self.records {
		seen_destroy(&seen, self.contents_allocator)
	}
	delete(self.records)
}

// A copy of the records so far: the list and its messages are from `allocator`,
// temp memory by default.
@(private, require_results)
probe_records :: proc(self: ^Probe, allocator := context.temp_allocator) -> []Seen {
	sync.mutex_lock(&self.records_mutex)
	defer sync.mutex_unlock(&self.records_mutex)
	records := make([dynamic]Seen, 0, len(self.records), allocator)
	for &seen in self.records {
		append(&records, seen_clone(&seen, allocator))
	}
	return records[:]
}

// Waits until the library releases the handler.
@(private)
probe_wait_for_release :: proc(self: ^Probe) {
	sync.mutex_lock(&self.released_mutex)
	defer sync.mutex_unlock(&self.released_mutex)
	for !self.released {
		sync.cond_wait(&self.released_changed, &self.released_mutex)
	}
}

// Every test's user data is a `Probe` from `handler`.
@(private = "file")
record :: proc "c" (
	user_data: rawptr,
	severity_: mln_log_severity,
	event: mln_log_event,
	code: i64,
	message_: mln_buffer_view,
) {
	context = library_context()
	probe := (^Probe)(user_data)
	// The library's message lives until the callback returns.
	bytes_ := slice.from_ptr((^u8)(message_.data), int(message_.size))
	text := support.string_from_utf8_lossy(bytes_)
	if strings.contains(text, probe.marker) {
		thread_ := sync.current_thread_id()
		sync.mutex_lock(&probe.records_mutex)
		defer sync.mutex_unlock(&probe.records_mutex)
		append(
			&probe.records,
			Seen {
				severity = severity_,
				event = event,
				code = code,
				message = strings.clone(text, probe.contents_allocator),
				thread = thread_,
			},
		)
	}
}

// Lets go of the reference that `handler` leaked, once.
@(private = "file")
release :: proc "c" (user_data: rawptr) {
	context = library_context()
	probe := (^Probe)(user_data)
	sync.mutex_lock(&probe.released_mutex)
	probe.released = true
	sync.mutex_unlock(&probe.released_mutex)
	sync.cond_broadcast(&probe.released_changed)
	support.arc_release(probe)
}

// A handler that records into `probe` on the logging thread. It holds a strong
// reference of its own, which the library releases.
@(private, require_results)
handler :: proc(probe: ^Probe) -> mln_log_handler {
	return mln_log_handler {
		size = size_of(mln_log_handler),
		callback = record,
		user_data = support.arc_clone(probe),
		release_user_data = release,
		queue = 0,
		platform_severities = {},
	}
}

@(private)
set :: proc(handler_: ^mln_log_handler) -> mln_status {
	return _export_mln_log_set_callback(handler_, nil)
}

@(private)
set_async :: proc(mask: mln_log_severity_flags) -> mln_status {
	return _export_mln_log_set_async_severity_mask(mask, nil)
}

@(private = "file")
clear_ :: proc() -> mln_status {
	return _export_mln_log_set_callback(nil, nil)
}

@(test)
logging__tests__the_platform_severities_go_to_the_platform_log_too :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_state_take()
	testing.expect_value(t, set_async({}), mln_status.OK)
	probe := probe_create("platform")
	defer support.arc_release(probe)
	handler_ := handler(probe)
	handler_.platform_severities = {.ERROR, .INFO}
	testing.expect_value(t, set(&handler_), mln_status.OK)
	// The bridge prints the records that `forward` doesn't keep out.
	kept_out :: proc(severity_: mln_log_severity) -> bool {
		return forward(severity_, .GENERAL, nil, "platform")
	}
	testing.expect(t, !kept_out(.INFO))
	testing.expect(t, kept_out(.WARNING))
	testing.expect(t, !kept_out(.ERROR))
	testing.expect_value(t, len(probe_records(probe)), 3)
	testing.expect_value(t, clear_(), mln_status.OK)
	testing.expect(t, !kept_out(.WARNING))
}

// Expects the records' messages to be `expected`.
@(private = "file")
expect_messages :: proc(t: ^testing.T, probe: ^Probe, expected: []string, loc := #caller_location) {
	records := probe_records(probe)
	if !testing.expect_value(t, len(records), len(expected), loc = loc) {
		return
	}
	for seen, i in records {
		testing.expect_value(t, seen.message, expected[i], loc = loc)
	}
}

@(test)
logging__tests__a_record_goes_to_the_handler_set_when_it_was_logged :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_state_take()
	testing.expect_value(t, set_async(MLN_LOG_SEVERITY_FLAG_ALL), mln_status.OK)
	first := probe_create("replaced handler")
	defer support.arc_release(first)
	second := probe_create("replaced handler")
	defer support.arc_release(second)
	first_handler := handler(first)
	testing.expect_value(t, set(&first_handler), mln_status.OK)
	support.log_event(.Warn, "mln_engine::general", "replaced handler")
	second_handler := handler(second)
	testing.expect_value(t, set(&second_handler), mln_status.OK)
	probe_wait_for_release(first)
	expect_messages(t, first, {"replaced handler"})
	expect_messages(t, second, {})
}

@(test)
logging__tests__a_cleared_handler_receives_its_records_before_its_release :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_state_take()
	testing.expect_value(t, set_async(MLN_LOG_SEVERITY_FLAG_ALL), mln_status.OK)
	probe := probe_create("cleared handler")
	defer support.arc_release(probe)
	handler_ := handler(probe)
	testing.expect_value(t, set(&handler_), mln_status.OK)
	support.log_event(.Warn, "mln_engine::general", "cleared handler")
	testing.expect_value(t, clear_(), mln_status.OK)
	probe_wait_for_release(probe)
	expect_messages(t, probe, {"cleared handler"})
}

// What the child of the test below prints of each record that its handler saw.
@(private = "file")
CRASH_RECORD :: "crash record: "

// The user data of the child's handler.
@(private = "file")
Crash_Reporter :: struct {
	probe:  ^Probe, // Borrowed: valid until the process ends.
	thread: int, // The thread that crashes.
}

// As `record`, and prints what the probe has seen, as the process ends next.
@(private = "file")
record_crash :: proc "c" (
	user_data: rawptr,
	severity_: mln_log_severity,
	event: mln_log_event,
	code: i64,
	message_: mln_buffer_view,
) {
	context = library_context()
	reporter := (^Crash_Reporter)(user_data)
	record(reporter.probe, severity_, event, code, message_)
	for seen in probe_records(reporter.probe) {
		fmt.eprintfln(
			CRASH_RECORD + "%v %v %d %v %s",
			seen.severity,
			seen.event,
			seen.code,
			seen.thread == reporter.thread,
			seen.message,
		)
	}
}

// A crash ends the process, so a child crashes, whose handler prints the
// records.
@(test)
logging__tests__a_panic_reaches_the_handler_as_a_crash_on_its_thread :: proc(t: ^testing.T) {
	testkit.begin(t)
	if testkit.in_child_run() {
		log_state_take()
		install_logger()
		// Even with errors on the log thread: the process may end next.
		testing.expect_value(t, set_async(MLN_LOG_SEVERITY_FLAG_ALL), mln_status.OK)
		probe := probe_create("crash marker")
		defer support.arc_release(probe)
		reporter := Crash_Reporter {
			probe  = probe,
			thread = sync.current_thread_id(),
		}
		handler_ := mln_log_handler {
			size      = size_of(mln_log_handler),
			callback  = record_crash,
			user_data = &reporter,
		}
		testing.expect_value(t, set(&handler_), mln_status.OK)
		// The context of the library's own code.
		context = library_context()
		_ = mln_engine.catch(proc() {panic("crash marker")})
		return
	}
	run_, ok := testkit.child_run(t, {#procedure})
	if !ok {
		return
	}
	testing.expectf(t, !run_.exited || run_.exit_code != 0, "the child passed:\n%s", run_.output)
	records := make([dynamic]string, context.temp_allocator)
	for line in strings.split_lines(run_.output, context.temp_allocator) {
		if strings.has_prefix(line, CRASH_RECORD) {
			append(&records, line)
		}
	}
	if !testing.expectf(t, len(records) == 1, "the child printed:\n%s", run_.output) {
		return
	}
	expected := fmt.tprintf(
		CRASH_RECORD + "%v %v %d true The library panicked at ",
		mln_log_severity.ERROR,
		mln_log_event.CRASH,
		NO_CODE,
	)
	testing.expect(t, strings.has_prefix(records[0], expected), records[0])
	testing.expect(t, strings.has_suffix(records[0], ": crash marker"), records[0])
}

// What the child of the test below prints once its first call has returned.
@(private = "file")
FIRST_CALL_RETURNED :: "the first call returned"

// A crash runs nothing but the crash hook, so a child makes its first call
// there, on the thread that is crashing.
@(test)
logging__tests__a_first_call_while_the_thread_panics_unwinds_on :: proc(t: ^testing.T) {
	testkit.begin(t)
	if testkit.in_child_run() {
		support.set_crash_hook(proc "contextless" (prefix, message_: string, loc: runtime.Source_Code_Location) {
			context = support.thread_context(support.process_allocator())
			install_logger()
			fmt.eprintln(FIRST_CALL_RETURNED)
		})
		context = support.thread_context(context.allocator)
		panic("a host's panic")
	}
	run_, ok := testkit.child_run(t, {#procedure})
	if !ok {
		return
	}
	testing.expectf(t, !run_.exited || run_.exit_code != 0, "the child passed:\n%s", run_.output)
	testing.expectf(t, strings.contains(run_.output, "a host's panic"), "the child printed:\n%s", run_.output)
	testing.expectf(t, strings.contains(run_.output, FIRST_CALL_RETURNED), "the child printed:\n%s", run_.output)
}

@(test)
logging__tests__log_records_arrive_under_the_event_their_target_names :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_state_take()
	testing.expect_value(t, set_async({}), mln_status.OK)
	probe := probe_create("bridge")
	defer support.arc_release(probe)
	handler_ := handler(probe)
	testing.expect_value(t, set(&handler_), mln_status.OK)
	support.log_event(.Info, "mln_gl::render", "bridge: render")
	support.log_event(.Error, "mln_gl::graphics_backend", "bridge", {"kind", support.Str("backend")})
	support.log_event(.Warn, "mln_style::parse_style", "bridge: style")
	support.log_event(.Error, "mln_engine::database", "bridge: database", {"code", i64(11)})
	support.log_event(.Warn, "mln_engine::general", "bridge: negative", {"code", i64(-5)})
	support.log_event(.Info, "mln_gl::gpu", "bridge: general")
	support.log_event(.Warn, "wgpu_hal::vulkan::instance", "bridge: wgpu")
	support.log_event(.Info, "wgpu_core::device", "bridge: wgpu info")
	support.log_event(.Error, "other", "bridge: other")
	here := sync.current_thread_id()
	records := make([dynamic]Seen, context.temp_allocator)
	for seen in probe_records(probe) {
		if seen.thread == here {
			append(&records, seen)
		}
	}
	expected := [?]Seen {
		{.INFO, .RENDER, NO_CODE, "bridge: render", here},
		{.ERROR, .GRAPHICS_BACKEND, NO_CODE, "bridge kind=backend", here},
		{.WARNING, .PARSE_STYLE, NO_CODE, "bridge: style", here},
		{.ERROR, .DATABASE, 11, "bridge: database", here},
		{.WARNING, .GENERAL, -5, "bridge: negative", here},
		{.INFO, .GENERAL, NO_CODE, "bridge: general", here},
		{.WARNING, .GRAPHICS_BACKEND, NO_CODE, "bridge: wgpu", here},
		{.ERROR, .GENERAL, NO_CODE, "bridge: other", here},
	}
	if !testing.expectf(t, len(records) == len(expected), "%v", records) {
		return
	}
	for &seen, i in records {
		testing.expectf(t, seen_equal(&seen, &expected[i]), "expected %v, got %v", expected[i], seen)
	}
}

// The code and text that the bridge renders for one event.
@(private = "file")
Line :: struct {
	code: Maybe(i64),
	text: string, // Owned.
}

// The code and text that the bridge would send for each event that `support`
// logs under a subscriber of this kind.
@(private = "file")
Rendered :: struct {
	subscriber: support.Subscriber, // `data` is this `Rendered`.
	lines:      [dynamic]Line, // Owned.
}

@(private = "file")
rendered_destroy :: proc(self: ^Rendered) {
	for line in self.lines {
		delete(line.text, self.lines.allocator)
	}
	delete(self.lines)
	self^ = {}
}

@(private = "file")
rendered_enabled :: proc(_: rawptr, _: support.Level, _: string) -> bool {
	return true
}

@(private = "file")
rendered_event :: proc(data: rawptr, event: ^support.Event) {
	self := (^Rendered)(data)
	fields := event_fields_make(self.lines.allocator)
	event_fields_record(&fields, event)
	code, text := event_fields_text(fields)
	append(&self.lines, Line{code, text})
}

// What the bridge renders for the events that `emit` logs. Free it with
// `rendered_destroy`.
@(private = "file", require_results)
rendered :: proc(emit: proc()) -> Rendered {
	seen := Rendered {
		lines = make([dynamic]Line),
	}
	seen.subscriber = {
		enabled     = rendered_enabled,
		event       = rendered_event,
		data        = &seen,
		text_logger = context.logger,
	}
	{
		context.logger = support.subscriber_logger(&seen.subscriber)
		emit()
	}
	seen.subscriber = {}
	return seen
}

// A target that names no package of the library.
@(private = "file")
TARGET :: "maplibre_native_c::logging::tests"

@(test)
logging__tests__an_events_fields_follow_its_message :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines := rendered(
	proc() {
		// A value with a text of its own is logged as that text: the caller
		// formats it.
		displayed :: string("displayed")
		debugged :: string("Debugged")
		support.log_event(.Warn, TARGET, "plain")
		support.log_event(.Warn, TARGET, "display", {"shown", displayed})
		support.log_event(.Warn, TARGET, "debug", {"shown", debugged})
		support.log_event(.Warn, TARGET, "str", {"name", support.Str("roads")})
		support.log_event(
			.Warn,
			TARGET,
			"numbers",
			{"count", i64(3)},
			{"size", u64(7)},
			{"ratio", f64(0.5)},
			{"ok", true},
		)
		support.log_event(.Warn, TARGET, "order", {"a", i64(1)}, {"b", support.Str("two")}, {"c", displayed})
	},
	)
	defer rendered_destroy(&lines)
	expected := [?]string {
		"plain",
		"display shown=displayed",
		"debug shown=Debugged",
		"str name=roads",
		"numbers count=3 size=7 ratio=0.5 ok=true",
		"order a=1 b=two c=displayed",
	}
	if !testing.expect_value(t, len(lines.lines), len(expected)) {
		return
	}
	for line, i in lines.lines {
		testing.expect_value(t, line.text, expected[i])
	}
}

@(private = "file")
expect_lines :: proc(t: ^testing.T, lines: ^Rendered, expected: []Line, loc := #caller_location) {
	if !testing.expect_value(t, len(lines.lines), len(expected), loc = loc) {
		return
	}
	for line, i in lines.lines {
		testing.expect_value(t, line.code, expected[i].code, loc = loc)
		testing.expect_value(t, line.text, expected[i].text, loc = loc)
	}
}

@(test)
logging__tests__the_code_field_is_the_code_and_not_in_the_text :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines := rendered(proc() {
		support.log_event(.Error, TARGET, "open failed", {"code", i64(11)}, {"path", support.Str("a.db")})
		support.log_event(.Error, TARGET, "busy", {"code", u64(5)})
		support.log_event(.Error, TARGET, "negative", {"code", i64(-5)})
		support.log_event(.Error, TARGET, "reserved", {"code", min(i64)})
		support.log_event(.Error, TARGET, "no code")
	})
	defer rendered_destroy(&lines)
	expect_lines(
		t,
		&lines,
		{
			{i64(11), "open failed path=a.db"},
			{i64(5), "busy"},
			{i64(-5), "negative"},
			{NO_CODE + 1, "reserved"},
			{nil, "no code"},
		},
	)
}

// An event made of another logger's record: the message, and the metadata in
// fields named `log.`.
@(test)
logging__tests__a_log_records_metadata_stays_out_of_its_message :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines := rendered(proc() {
		support.log_event(
			.Warn,
			"log",
			"adapter lost",
			{"log.target", support.Str("wgpu_hal::vulkan")},
			{"log.module_path", support.Str("wgpu_hal::vulkan")},
			{"log.file", support.Str("vulkan.rs")},
			{"log.line", u64(3)},
		)
	})
	defer rendered_destroy(&lines)
	expect_lines(t, &lines, {{nil, "adapter lost"}})
}

@(test)
logging__tests__the_platform_log_names_the_severity_thread_event_and_code :: proc(t: ^testing.T) {
	testkit.begin(t)
	thread_, err := mln_engine.builder_spawn(
		mln_engine.builder("logger"),
		support.task_from_proc(proc(lines: ^[3]string) {
				lines^ = {
					platform_line(.Error, "Database", i64(11), "Can't open"),
					platform_line(.Warn, "General", i64(-5), "Failed"),
					platform_line(.Warn, "General", nil, ""),
				}
			}),
	)
	if !testing.expect_value(t, err, platform.NO_ERROR) {
		return
	}
	lines := mln_engine.join_handle_join(thread_)
	defer for line in lines {
		delete(line)
	}
	testing.expect_value(t, lines[0], "[ERROR] {logger}[Database](11): Can't open")
	testing.expect_value(t, lines[1], "[WARNING] {logger}[General](-5): Failed")
	testing.expect_value(t, lines[2], "[WARNING] {logger}[General]")
}

@(test)
logging__tests__every_event_has_its_own_target :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_event :: proc(
		t: ^testing.T,
		target: string,
		value: mln_log_event,
		platform_: string,
		loc := #caller_location,
	) {
		event, name := logging_event(target)
		testing.expect_value(t, event, value, loc = loc)
		testing.expect_value(t, name, platform_, loc = loc)
	}
	for entry_ in log_events {
		expect_event(t, fmt.tprintf("mln_engine::%s", entry_.target), entry_.event, entry_.platform_name)
	}
	expect_event(t, "mln_engine::transform", .GENERAL, "General")
	expect_event(t, "naga::front", .GRAPHICS_BACKEND, "GraphicsBackend")
}

@(test)
logging__tests__a_library_device_logs_the_gpu_it_is_on :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	log_state_take()
	testing.expect_value(t, set_async({}), mln_status.OK)
	probe := probe_create("graphics device uses ")
	defer support.arc_release(probe)
	handler_ := handler(probe)
	testing.expect_value(t, set(&handler_), mln_status.OK)
	device := mln_gpu_device(0)
	if !testing.expect_value(t, _export_mln_gpu_device_create(nil, &device, nil), mln_status.OK) {
		return
	}
	tests_dispose(device)
	// Other tests' devices log on their own threads.
	here := sync.current_thread_id()
	records := make([dynamic]Seen, context.temp_allocator)
	for seen in probe_records(probe) {
		if seen.thread == here {
			append(&records, seen)
		}
	}
	if !testing.expectf(t, len(records) == 1, "%v", records) {
		return
	}
	testing.expect_value(t, records[0].severity, mln_log_severity.INFO)
	testing.expect_value(t, records[0].event, mln_log_event.RENDER)
	testing.expect_value(t, records[0].code, NO_CODE)
}
