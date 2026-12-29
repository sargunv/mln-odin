package mln_ffi_c

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import mln_engine "mln:engine"
import "mln:support"

// `logging.h`: the process's log records, sent to a host's callback.
//
// The library logs through `support.log_event`. This file installs the
// process's subscriber, `Bridge`, which forwards events to the host's handler:
// on the thread that logged them, or, for the severities of the async mask, on
// a log thread of its own, in the order they were logged. Each event goes to
// the handler that was set when it was logged, even once another replaces it.
// An event that no handler takes, or whose severity that handler's platform
// severities name, goes to the platform's log.
//
// A library package names an event's kind in its target, as
// `<package>::<event>`: `mln_style::parse_style` is `MLN_LOG_EVENT_PARSE_STYLE`
// (see `log_events`). Other targets are general, but wgpu's and naga's, which
// are about the graphics API. An event's `code` field, such as an SQLite result
// code, is its code. The message the host receives is the event's message
// followed by each other field as ` name=value`.

when ODIN_OS == .Darwin {
	foreign import libsystem "system:System"

	@(default_calling_convention = "c")
	foreign libsystem {
		// Writes the name of `thread_` and a NUL to the `len` bytes at `name`: an
		// empty one for a thread without a name.
		@(private = "file")
		pthread_getname_np :: proc(thread_: posix.pthread_t, name: [^]u8, len: c.size_t) -> posix.Errno ---
	}
} else {
	// A thread has no name on other systems.
	@(private = "file")
	pthread_getname_np :: proc "c" (thread_: posix.pthread_t, name: [^]u8, len: c.size_t) -> posix.Errno {
		return .NONE
	}
}

// A log callback can't call the library: the record's thread may hold this
// file's lock.
@(private = "file")
REENTRY :: "the C API cannot be called from a log callback, wake, or release"

// The code a host receives for a record without a code.
@(private)
NO_CODE :: min(i64)

// Never nil in a `Handler`.
@(private = "file")
Callback :: mln_log_callback

// A host's handler. Whichever lets go of it last releases it, on its own
// thread: the replacement, or the last record logged for it. Crosses threads.
@(private = "file")
Handler :: struct {
	using arc:           support.Arc,
	callback:            Callback,
	// Owned. Released as a log callback runs: unable to call the library.
	registration:        Registration,
	platform_severities: mln_log_severity_flags,
}

// Releases the registration as a log callback runs: unable to call the library.
@(private = "file")
handler_destroy :: proc(self: ^Handler) {
	forbid_reentry_enter(REENTRY)
	registration_destroy(&self.registration)
}

// The host's handler, which each record takes when it is logged and keeps
// until it is delivered. The lock is held only to read or replace it, never
// during a call.
@(private = "file")
log_handler: struct {
	mutex:   sync.RW_Mutex,
	handler: ^Handler, // Strong. Nil: none. guarded by mutex
}

// The handler that records logged now go to: a new strong reference, nil when
// there is none.
@(private = "file", require_results)
current :: proc() -> ^Handler {
	state := &log_handler
	sync.rw_mutex_shared_lock(&state.mutex)
	defer sync.rw_mutex_shared_unlock(&state.mutex)
	return support.arc_clone(state.handler)
}

// The severities that go to the log thread.
@(private = "file")
async_severities: mln_log_severity_flags = MLN_LOG_SEVERITY_FLAG_DEFAULT // atomic

// Whether this thread is in a log callback, where a record that the
// host's code logs goes to the platform's log instead.
@(private = "file", thread_local)
in_callback: bool

// A target's name for an event, its value, and its name in the platform's log.
@(private)
Log_Event_Entry :: struct {
	target:        string,
	event:         mln_log_event,
	platform_name: string,
}

// The events that the library's targets name: each target's name for it,
// its value, and its name in the platform's log.
@(private, rodata)
log_events := [14]Log_Event_Entry {
	{"general", .GENERAL, "General"},
	{"setup", .SETUP, "Setup"},
	{"parse_style", .PARSE_STYLE, "ParseStyle"},
	{"parse_tile", .PARSE_TILE, "ParseTile"},
	{"render", .RENDER, "Render"},
	{"style", .STYLE, "Style"},
	{"database", .DATABASE, "Database"},
	{"http_request", .HTTP_REQUEST, "HttpRequest"},
	{"sprite", .SPRITE, "Sprite"},
	{"image", .IMAGE, "Image"},
	{"graphics_backend", .GRAPHICS_BACKEND, "GraphicsBackend"},
	{"crash", .CRASH, "Crash"},
	{"glyph", .GLYPH, "Glyph"},
	{"timing", .TIMING, "Timing"},
}

// One record, and the handler it goes to. Crosses threads.
@(private = "file")
Record :: struct {
	handler:   ^Handler, // Strong.
	severity:  mln_log_severity,
	event:     mln_log_event,
	code:      Maybe(i64),
	message:   string, // Owned.
	allocator: runtime.Allocator, // `message`'s, and of what `deliver` makes
}

@(private = "file")
record_destroy :: proc(self: ^Record) {
	support.arc_release(self.handler)
	delete(self.message, self.allocator)
	self^ = {}
}

// The severity of an event of `level`; debug events have none, and go to
// the platform's log only.
@(private = "file", require_results)
severity :: proc(level: support.Level) -> (value: mln_log_severity, ok: bool) {
	switch level {
	case .Error:
		return .ERROR, true
	case .Warn:
		return .WARNING, true
	case .Info:
		return .INFO, true
	case .Debug, .Trace:
	}
	return
}

// Sends `record` to its handler.
@(private = "file")
deliver :: proc(record: ^Record) {
	Captures :: struct {
		callback: Callback,
		severity: mln_log_severity,
		event:    mln_log_event,
		code:     i64,
		message:  Lent_Text, // Owned.
	}
	forbid_reentry_enter(REENTRY)
	previous := in_callback
	in_callback = true
	captures := Captures {
		callback = record.handler.callback,
		message  = lent_text_make(record.message, record.allocator),
		severity = record.severity,
		event    = record.event,
		code     = record.code.? or_else NO_CODE,
	}
	// A record that the handler's released queue refuses is dropped.
	registration_deliver(
		&record.handler.registration,
		support.task_make(
			captures,
			proc(captured: ^Captures, user_data: User_Data) {
				// The host's callback, with its user data and a message that lives
				// until it returns.
				captured.callback(
					rawptr(user_data),
					captured.severity,
					captured.event,
					captured.code,
					lent_text_view(&captured.message),
				)
			},
			proc(captured: ^Captures) {
				lent_text_destroy(&captured.message)
			},
			record.allocator,
		),
	)
	in_callback = previous
}

// The log thread's queue, once it has started. The thread and its queue live
// as long as the process, and take memory from `support.process_allocator()`,
// which records sent to it do too.
@(private = "file")
log_thread: struct {
	mutex:  sync.Mutex,
	sender: Maybe(support.Sender(Record)), // Owned. guarded by mutex
}

// Sends `record` to the log thread, or returns it (`refused`) when the
// thread can't start. Takes ownership of `record`.
@(private = "file", require_results)
deliver_later :: proc(record: Record) -> (rejected: Record, refused: bool) {
	state := &log_thread
	sync.guard(&state.mutex)
	sender, ok := state.sender.?
	if !ok {
		allocator := support.process_allocator()
		receiver: support.Receiver(Record)
		sender, receiver = support.channel_make(Record, record_destroy, allocator)
		work := support.job_make(receiver, proc(receiver: ^support.Receiver(Record)) {
				for {
					received := support.receiver_recv(receiver^) or_break
					deliver(&received)
					record_destroy(&received)
					free_all(context.temp_allocator)
				}
			}, proc(receiver: ^support.Receiver(Record)) {
				support.receiver_destroy(receiver)
			}, allocator)
		started, err := mln_engine.spawn("mln-log", work, allocator)
		if err != .NONE {
			support.sender_destroy(&sender)
			return record, true
		}
		mln_engine.join_handle_destroy(&started)
		state.sender = sender
	}
	// The send can't fail: the receiver lives as long as the process.
	support.sender_send(sender, record)
	return {}, false
}

// Hands a record to the host's handler, if there is one, now or on the log
// thread. Returns whether the record stays out of the platform's log.
@(private, require_results)
forward :: proc(severity_: mln_log_severity, event: mln_log_event, code: Maybe(i64), message: string) -> bool {
	if in_callback {
		return false
	}
	handler := current()
	if handler == nil {
		return false
	}
	flag := mln_log_severity_flag(severity_)
	platform := flag in handler.platform_severities
	allocator := support.process_allocator()
	record := Record {
		handler   = handler,
		severity  = severity_,
		event     = event,
		code      = code,
		message   = strings.clone(message, allocator),
		allocator = allocator,
	}
	if flag in sync.atomic_load_explicit(&async_severities, .Acquire) {
		if rejected, refused := deliver_later(record); refused {
			deliver(&rejected)
			record_destroy(&rejected)
		}
	} else {
		deliver(&record)
		record_destroy(&record)
	}
	return !platform
}

// Writes a record to the platform's log, stderr.
@(private = "file")
platform_record :: proc(level: support.Level, event: string, code: Maybe(i64), message: string) {
	line := platform_line(level, event, code, message, context.temp_allocator)
	// One write, so that a line another thread logs doesn't end up inside it.
	text := strings.concatenate({line, "\n"}, context.temp_allocator)
	os.write_string(os.stderr, text) // lint: stderr (platform log)
}

// A record's line in the platform's log. Returns memory from `allocator`.
@(private, require_results)
platform_line :: proc(
	level: support.Level,
	event: string,
	code: Maybe(i64),
	message: string,
	allocator := context.allocator,
) -> string {
	severity_: string
	switch level {
	case .Error:
		severity_ = "ERROR"
	case .Warn:
		severity_ = "WARNING"
	case .Info:
		severity_ = "INFO"
	case .Debug, .Trace:
		severity_ = "DEBUG"
	}
	// The name the system knows, at most 63 bytes on macOS.
	name: [64]u8
	_ = pthread_getname_np(posix.pthread_self(), &name[0], len(name))
	thread_ := string(cstring(&name[0]))
	line := strings.builder_make(allocator)
	fmt.sbprintf(&line, "[%s] {{%s}}[%s]", severity_, thread_, event)
	if code_, ok := code.?; ok {
		fmt.sbprintf(&line, "(%d)", code_)
	}
	strings.write_string(&line, "" if message == "" else ": ")
	strings.write_string(&line, message)
	return strings.to_string(line)
}

// The process's subscriber: it hands events to the host's handler, or to the
// platform's log.
//
// It takes the library's own events at every severity but debug, which it
// prints in debug builds only, and other packages' warnings and errors: what
// wgpu and naga log below that is detail about the graphics API that C hosts
// haven't asked for.
@(private = "file")
Bridge :: struct {
	subscriber: support.Subscriber,
}

// It lives as long as the process, as the process's subscriber must.
@(private = "file")
bridge := Bridge {
	subscriber = {enabled = bridge_enabled, event = bridge_event},
}

// The most detailed level of the library's own events.
@(private = "file")
LIBRARY_LEVEL :: support.Level.Debug when !ODIN_DISABLE_ASSERT else support.Level.Info

// `support.Subscriber.enabled` of the `Bridge`, whose `data` is nil.
@(private = "file", require_results)
bridge_enabled :: proc(_: rawptr, level: support.Level, target: string) -> bool {
	_, library := library_crate(target)
	floor := LIBRARY_LEVEL if library else support.Level.Warn
	return level >= floor
}

// `support.Subscriber.event` of the `Bridge`, whose `data` is nil.
@(private = "file")
bridge_event :: proc(_: rawptr, event: ^support.Event) {
	kind, name := logging_event(event.target)
	fields := event_fields_make(context.temp_allocator)
	event_fields_record(&fields, event)
	code, message := event_fields_text(fields)
	if severity_, ok := severity(event.level); ok && forward(severity_, kind, code, message) {
		return
	}
	platform_record(event.level, name, code, message)
}

// An event's message, which is the event's message and then each other field as
// ` name=value`, and its `code` field. A code of `min(i64)`, which is
// `NO_CODE`, becomes `min(i64) + 1`.
//
// Fields named `log.` are a record's metadata, and are left out.
@(private)
Event_Fields :: struct {
	message: strings.Builder, // Owned.
	code:    Maybe(i64),
	// The ` name=value` text of the fields other than the message and the
	// code, in the order the event lists them.
	fields:  strings.Builder, // Owned.
}

// Its text is memory from `allocator`; use it up with `event_fields_text`.
@(private, require_results)
event_fields_make :: proc(allocator := context.allocator) -> Event_Fields {
	return {message = strings.builder_make(allocator), fields = strings.builder_make(allocator)}
}

// Records the message of `event`, then each of its fields that has a value, in
// order.
@(private)
event_fields_record :: proc(self: ^Event_Fields, event: ^support.Event) {
	event_fields_record_str(self, "message", event.message)
	for field in event.fields {
		switch value in field.value {
		case i64:
			event_fields_record_i64(self, field.name, value)
		case u64:
			event_fields_record_u64(self, field.name, value)
		case f64:
			event_fields_record_f64(self, field.name, value)
		case bool:
			event_fields_record_bool(self, field.name, value)
		case string:
			event_fields_record_str(self, field.name, value)
		case support.Str:
			event_fields_record_str(self, field.name, string(value))
		}
	}
}

// The text that goes to the host's callback and the platform's log. Takes
// ownership of `self`; the text is memory from its allocator.
@(private, require_results)
event_fields_text :: proc(self: Event_Fields) -> (code: Maybe(i64), message: string) {
	self := self
	strings.write_string(&self.message, strings.to_string(self.fields))
	strings.builder_destroy(&self.fields)
	return self.code, strings.to_string(self.message)
}

// Adds the field `name` with `value`, its Display or Debug text.
@(private = "file")
event_fields_push :: proc(self: ^Event_Fields, name: string, value: string) {
	if name != "code" && !strings.has_prefix(name, "log.") {
		fmt.sbprintf(&self.fields, " %s=%s", name, value)
	}
}

@(private = "file")
event_fields_record_i64 :: proc(self: ^Event_Fields, name: string, value: i64) {
	if name == "code" {
		self.code = max(value, NO_CODE + 1)
	} else {
		event_fields_push(self, name, fmt.tprint(value))
	}
}

@(private = "file")
event_fields_record_u64 :: proc(self: ^Event_Fields, name: string, value: u64) {
	if name == "code" {
		self.code = support.try_int_cast(i64, value) or_else max(i64)
	} else {
		event_fields_push(self, name, fmt.tprint(value))
	}
}

@(private = "file")
event_fields_record_f64 :: proc(self: ^Event_Fields, name: string, value: f64) {
	text := strings.builder_make(context.temp_allocator)
	support.write_rust_display_f64(&text, value)
	event_fields_push(self, name, strings.to_string(text))
}

@(private = "file")
event_fields_record_bool :: proc(self: ^Event_Fields, name: string, value: bool) {
	event_fields_push(self, name, "true" if value else "false")
}

@(private = "file")
event_fields_record_str :: proc(self: ^Event_Fields, name: string, value: string) {
	if name == "message" {
		strings.builder_reset(&self.message)
		strings.write_string(&self.message, value)
	} else {
		event_fields_push(self, name, value)
	}
}

// The rest of `target` after its package's name, if the package is one of the
// library's. Borrows `target`.
@(private = "file", require_results)
library_crate :: proc(target: string) -> (rest: string, ok: bool) {
	package_name: string
	package_name, rest, _ = support.split_once(target, "::")
	if !strings.has_prefix(package_name, "mln_") {
		return "", false
	}
	return rest, true
}

// The event kind that `target` names, and its name in the platform's log.
@(private, require_results)
logging_event :: proc(target: string) -> (event: mln_log_event, name: string) {
	wanted := "general"
	if rest, ok := library_crate(target); ok {
		wanted = rest
	} else if strings.has_prefix(target, "wgpu") || strings.has_prefix(target, "naga") {
		wanted = "graphics_backend"
	}
	for entry in log_events {
		if entry.target == wanted {
			return entry.event, entry.platform_name
		}
	}
	return .GENERAL, "General"
}

// The crash hook that `install_logger` found, which runs after `report_panic`;
// nil: none. Written once, before the hook that reads it is installed.
@(private = "file")
previous_hook: support.Crash_Hook

// Makes `Bridge` the process's subscriber, and `report_panic` the crash hook,
// once, before the library first logs: when an entry point first runs. An Odin
// program that links the library and installed a subscriber of its own keeps
// it, and reads the library's events there.
@(private)
install_logger :: proc() {
	@(static) logger: sync.Once
	sync.once_do(&logger, proc() {
		if support.log_set_global(&bridge.subscriber) {
			previous_hook = support.set_crash_hook(nil)
			support.set_crash_hook(proc "contextless" (prefix, message: string, loc: runtime.Source_Code_Location) {
				report_panic(prefix, message, loc)
				if previous_hook != nil {
					previous_hook(prefix, message, loc)
				}
			})
		}
	})
}

// Sends a crash, a bug in the library, to the host's handler, on this thread
// whatever the async mask: `support.crash` aborts the process next. It has
// printed the crash to stderr, the platform's log, so a handler doesn't send it
// there again, and a crash in a log callback goes there only.
//
// A `support.Crash_Hook`: it must not allocate from the allocator that failed.
@(private = "file")
report_panic :: proc "contextless" (prefix, message: string, loc: runtime.Source_Code_Location) {
	if in_callback {
		return
	}
	context = library_context()
	handler := current()
	if handler == nil {
		return
	}
	defer support.arc_release(handler)
	payload := message if message != "" else "a panic without a message"
	// The crash may be the process allocator's, so the text and what `deliver`
	// makes are on this stack. Text past the buffer's end is cut at a character.
	buf: [2048]u8
	head := fmt.bprintf(buf[:], "The library panicked at %s:%d:%d: ", loc.file_path, loc.line, loc.column)
	length := min(len(payload), len(buf) - len(head))
	for !support.is_char_boundary(payload, length) {
		length -= 1
	}
	copy(buf[len(head):], payload[:length])
	memory: [2 * len(buf)]u8
	arena: mem.Arena
	mem.arena_init(&arena, memory[:])
	allocator := mem.arena_allocator(&arena)
	if _, queued := handler.registration.(Registration_Queued); queued {
		// A queued call outlives this stack. An allocation that fails here ends the
		// process at once, as `support.crash` runs its hook once.
		allocator = support.process_allocator()
	}
	deliver(
		&Record {
			handler = handler,
			severity = .ERROR,
			event = .CRASH,
			message = string(buf[:len(head) + length]),
			allocator = allocator,
		},
	)
}

// Replaces the handler. The one it replaces is released once no record
// holds it. Takes ownership of `handler`; nil is none.
@(private = "file")
replace :: proc(handler: Maybe(Handler)) {
	next: ^Handler
	if replacement, ok := handler.?; ok {
		next = support.arc_create(replacement, handler_destroy, support.process_allocator())
	}
	state := &log_handler
	sync.rw_mutex_lock(&state.mutex)
	previous := state.handler
	state.handler = next
	sync.rw_mutex_unlock(&state.mutex)
	// Outside the lock: its release may log.
	support.arc_release(previous)
}

@(private)
mln_log_set_callback :: proc(handler: ^mln_log_handler) -> Error {
	if handler == nil {
		replace(nil)
		return nil
	}
	checked := read_sized(handler) or_return
	_ = check_fields(
		checked.platform_severities,
		KNOWN_LOG_SEVERITY_FLAGS,
		"log handler platform_severities",
	) or_return
	callback, registration := registration_make(
		"log handler",
		checked.callback,
		checked.user_data,
		checked.release_user_data,
		checked.queue,
		support.process_allocator(),
	) or_return
	registration_accept(&registration)
	// Before the log thread can call the host.
	watch()
	replace(
		Handler{callback = callback, registration = registration, platform_severities = checked.platform_severities},
	)
	return nil
}

@(private)
mln_log_set_async_severity_mask :: proc(mask: mln_log_severity_flags) -> Error {
	_ = check_fields(mask, KNOWN_LOG_SEVERITY_FLAGS, "log async severity mask") or_return
	sync.atomic_store_explicit(&async_severities, mask, .Release)
	return nil
}
