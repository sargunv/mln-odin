#+test
package mln_engine

// The records that the library logs through `support.log_event` under a logger,
// for a test that checks what it logged.

import "base:runtime"
import "core:strings"
import "core:sync"
import "core:testing"
import "mln:support"
import "mln:support/testkit"

// The caught records, always behind an Arc, whose last `support.arc_release`
// frees them.
@(private = "file")
Records :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	records:   [dynamic]Records_Record, // guarded by mutex. Owned.
}

// A caught record.
@(private = "file")
Records_Record :: struct {
	level:   support.Level,
	target:  string, // Owned.
	line:    string, // Owned: the event as `message_line` renders it.
	matched: bool, // Whether a `log_capture_count` matched it.
}

// For the last `support.arc_release`.
@(private = "file")
records_destroy :: proc(self: ^Records) {
	for &record in self.records {
		delete(record.target, self.records.allocator)
		delete(record.line, self.records.allocator)
	}
	delete(self.records)
}

// Renders an event as its message followed by each other field as
// ` name=value`.
//
// The zero value with an `allocator` is an empty one; free it with
// `message_destroy`.
@(private = "file")
Message :: struct {
	message:   string, // Owned.
	fields:    strings.Builder, // Owned.
	allocator: runtime.Allocator,
}

@(private = "file")
message_destroy :: proc(self: ^Message) {
	delete(self.message, self.allocator)
	strings.builder_destroy(&self.fields)
	self^ = {}
}

// Takes ownership of `self`. Returns memory from `allocator`.
@(private = "file")
message_line :: proc(self: Message, allocator := context.allocator) -> string {
	self := self
	defer message_destroy(&self)
	return strings.concatenate({self.message, strings.to_string(self.fields)}, allocator)
}

// Records the field `name`, whose value isn't text; text that comes this way is
// quoted. The event's message is the field `message`.
@(private = "file")
message_record_debug :: proc(self: ^Message, name: string, value: support.Field_Value) {
	text := strings.builder_make(context.temp_allocator)
	switch v in value {
	case i64:
		strings.write_i64(&text, v)
	case u64:
		strings.write_u64(&text, v)
	case f64:
		support.write_rust_debug_f64(&text, v)
	case bool:
		strings.write_string(&text, "true" if v else "false")
	case string:
		support.write_rust_debug_str(&text, v)
	case support.Str:
		support.write_rust_debug_str(&text, string(v))
	}
	message_record_str(self, name, strings.to_string(text))
}

// Records the field `name`, whose value is text, as it is.
@(private = "file")
message_record_str :: proc(self: ^Message, name: string, value: string) {
	if name == "message" {
		delete(self.message, self.allocator)
		self.message = strings.clone(value, self.allocator)
	} else {
		strings.write_string(&self.fields, " ")
		strings.write_string(&self.fields, name)
		strings.write_string(&self.fields, "=")
		strings.write_string(&self.fields, value)
	}
}

// Keeps the library's records of Info and above.
@(private = "file")
Catcher :: struct {
	records:    ^Records, // Strong.
	// The subscriber that calls `catcher_on_event`, whose `data` is the catcher:
	// it must not move while a logger of it is in use.
	subscriber: support.Subscriber,
}

@(private = "file")
catcher_destroy :: proc(self: ^Catcher) {
	support.arc_release(self.records)
	self^ = {}
}

// `support.Subscriber.event` of a `Catcher`, its `data`.
@(private = "file")
catcher_on_event :: proc(data: rawptr, event: ^support.Event) {
	self := (^Catcher)(data)
	if !strings.has_prefix(event.target, "mln_") || event.level < .Info {
		return
	}
	records := self.records
	allocator := records.records.allocator
	message := Message {
		fields    = strings.builder_make(allocator),
		allocator = allocator,
	}
	message_record_str(&message, "message", event.message)
	for field in event.fields {
		switch v in field.value {
		case string:
			message_record_str(&message, field.name, v)
		case support.Str:
			message_record_str(&message, field.name, string(v))
		case i64, u64, f64, bool:
			message_record_debug(&message, field.name, field.value)
		}
	}
	sync.mutex_guard(&records.mutex)
	append(
		&records.records,
		Records_Record {
			level = event.level,
			target = strings.clone(event.target, allocator),
			line = message_line(message, allocator),
		},
	)
}

// Captures what is logged under `logger`, which a test makes its
// `context.logger`. Made by `log_capture_make`; free it with
// `log_capture_destroy`.
@(private)
Log_Capture :: struct {
	logger:    runtime.Logger, // Borrowed: of `catcher`.
	records:   ^Records, // Strong.
	catcher:   ^Catcher, // Owned.
	allocator: runtime.Allocator,
}

// Returns memory from `allocator`; free it with `log_capture_destroy`.
@(private, require_results)
log_capture_make :: proc(allocator := context.allocator) -> Log_Capture {
	records := support.arc_create(
		Records{records = make([dynamic]Records_Record, allocator)},
		records_destroy,
		allocator,
	)
	catcher := new_clone(Catcher{records = support.arc_clone(records)}, allocator)
	catcher.subscriber = {
		event       = catcher_on_event,
		data        = catcher,
		text_logger = context.logger,
	}
	return {
		logger = support.subscriber_logger(&catcher.subscriber),
		records = records,
		catcher = catcher,
		allocator = allocator,
	}
}

// Releases the records and frees the subscriber, whose logger must not be in use
// any more.
@(private)
log_capture_destroy :: proc(self: ^Log_Capture) {
	if self.catcher == nil {
		return
	}
	support.arc_release(self.records)
	catcher_destroy(self.catcher)
	free(self.catcher, self.allocator)
	self^ = {}
}

// Counts the matching records, and marks them checked.
@(private)
log_capture_count :: proc(self: ^Log_Capture, level: support.Level, target, msg: string) -> int {
	count := 0
	sync.mutex_guard(&self.records.mutex)
	for &record in self.records.records {
		if record.level == level && record.target == target && record.line == msg {
			record.matched = true
			count += 1
		}
	}
	return count
}

// The number of records no `log_capture_count` matched.
@(private, require_results)
log_capture_unchecked_count :: proc(self: ^Log_Capture) -> int {
	count := 0
	sync.mutex_guard(&self.records.mutex)
	for record in self.records.records {
		if !record.matched {
			count += 1
		}
	}
	return count
}

// A caught line is the message and each field; records below Info or of another
// library's targets aren't caught, and a capture ends with the last of its
// owner.
@(test)
port__tests__log_capture__catches_the_librarys_records :: proc(t: ^testing.T) {
	testkit.begin(t)
	outer := log_capture_make()
	defer log_capture_destroy(&outer)
	context.logger = outer.logger
	{
		logs := log_capture_make()
		defer log_capture_destroy(&logs)
		context.logger = logs.logger
		support.log_event(
			.Warn,
			LOG_TARGET_RENDER,
			"a line",
			{"int", i64(-1)},
			{"uint", u64(2)},
			{"float", 3.0},
			{"flag", true},
			{"text", support.Str("it's")},
		)
		support.log_event(.Info, LOG_TARGET_RENDER, "plain")
		support.log_event(.Info, LOG_TARGET_RENDER, "plain")
		support.log_event(.Debug, LOG_TARGET_RENDER, "too fine")
		support.log_event(.Error, "hyper::client", "another library's")
		testing.expect_value(t, log_capture_unchecked_count(&logs), 3)
		LINE :: "a line int=-1 uint=2 float=3.0 flag=true text=it's"
		testing.expect_value(t, log_capture_count(&logs, .Error, LOG_TARGET_RENDER, LINE), 0)
		testing.expect_value(t, log_capture_count(&logs, .Warn, LOG_TARGET_STYLE, LINE), 0)
		testing.expect_value(t, log_capture_count(&logs, .Warn, LOG_TARGET_RENDER, "a line"), 0)
		testing.expect_value(t, log_capture_unchecked_count(&logs), 3)
		testing.expect_value(t, log_capture_count(&logs, .Warn, LOG_TARGET_RENDER, LINE), 1)
		testing.expect_value(t, log_capture_unchecked_count(&logs), 2)
		testing.expect_value(t, log_capture_count(&logs, .Info, LOG_TARGET_RENDER, "plain"), 2)
		testing.expect_value(t, log_capture_unchecked_count(&logs), 0)
	}
	testing.expect_value(t, log_capture_unchecked_count(&outer), 0)
	support.log_event(.Error, LOG_TARGET_RENDER, "after")
	testing.expect_value(t, log_capture_count(&outer, .Error, LOG_TARGET_RENDER, "after"), 1)
}
