package mln_support

import "base:runtime"
import "core:strings"
import "core:sync"

// Keeps a copy of every event at `min_level` or above, for a test that checks
// what was logged:
//
//	c := support.capture_make()
//	defer support.capture_destroy(&c)
//	sub := support.capture_subscriber(&c)
//	context.logger = support.subscriber_logger(&sub)
//
// Crosses threads: as a global subscriber, any thread may log into it. Read
// `events` after the logging threads are joined, or under `mutex`. Must not
// move while installed.
Capture :: struct {
	mutex:     sync.Mutex,
	// guarded by mutex. Each event's target, message, fields slice and string
	// field values are Owned.
	events:    [dynamic]Event,
	min_level: Level, // events below it are not enabled (`.Trace`: every event)
	allocator: runtime.Allocator,
}

// An empty capture of the events at `min_level` or above. Returns memory from
// `allocator`; free it with `capture_destroy`.
@(require_results)
capture_make :: proc(min_level := Level.Trace, allocator := context.allocator) -> Capture {
	return {events = make([dynamic]Event, allocator), min_level = min_level, allocator = allocator}
}

// The subscriber that records into `c`. It borrows `c`: valid while `c`
// lives, at the same address. What core:log logs is not recorded: it goes on to
// the present `context.logger`, a test's.
@(require_results)
capture_subscriber :: proc(c_: ^Capture) -> Subscriber {
	return {enabled = capture_enabled, event = capture_event, data = c_, text_logger = context.logger}
}

@(private = "file")
capture_enabled :: proc(data: rawptr, level: Level, target: string) -> bool {
	return level >= (^Capture)(data).min_level
}

@(private = "file")
capture_event :: proc(data: rawptr, e: ^Event) {
	c := (^Capture)(data)
	fields := make([]Field, len(e.fields), c.allocator)
	for f, i in e.fields {
		fields[i] = {strings.clone(f.name, c.allocator), f.value}
		#partial switch s in f.value {
		case string:
			fields[i].value = strings.clone(s, c.allocator)
		case Str:
			fields[i].value = Str(strings.clone(string(s), c.allocator))
		}
	}
	kept := Event {
		level   = e.level,
		target  = strings.clone(e.target, c.allocator),
		message = strings.clone(e.message, c.allocator),
		fields  = fields,
	}
	sync.guard(&c.mutex)
	append(&c.events, kept)
}

// Frees the kept events.
capture_destroy :: proc(c_: ^Capture) {
	if c_.allocator.procedure == nil {
		return
	}
	for e in c_.events {
		for f in e.fields {
			delete(f.name, c_.allocator)
			#partial switch s in f.value {
			case string:
				delete(s, c_.allocator)
			case Str:
				delete(string(s), c_.allocator)
			}
		}
		delete(e.fields, c_.allocator)
		delete(e.target, c_.allocator)
		delete(e.message, c_.allocator)
	}
	delete(c_.events)
	c_^ = {}
}

// Writes `e` as its message, then ` name=value` for each field that has a
// value, in order. A float prints as `write_rust_debug_f64` prints it (`1.0`),
// text as it is.
event_write_line :: proc(b: ^strings.Builder, e: Event) {
	write_fields(b, e, false)
}

// Writes `e` and a line end in the format of the Rust crate tracing-subscriber,
// without the time and the colors: the level right-aligned in five columns, the
// target, the message and the fields, ` WARN mln_engine::storage: tile request
// failed status=404 url="a.pbf"`. Unlike in `event_write_line`, a `Str` is
// quoted, by `write_rust_debug_str`.
event_write_full :: proc(b: ^strings.Builder, e: Event) {
	switch e.level {
	case .Trace:
		strings.write_string(b, "TRACE ")
	case .Debug:
		strings.write_string(b, "DEBUG ")
	case .Info:
		strings.write_string(b, " INFO ")
	case .Warn:
		strings.write_string(b, " WARN ")
	case .Error:
		strings.write_string(b, "ERROR ")
	}
	strings.write_string(b, e.target)
	strings.write_string(b, ": ")
	write_fields(b, e, true)
	strings.write_byte(b, '\n')
}

// The message and the fields of `e`, a `Str` as Debug text when `quoted`.
@(private = "file")
write_fields :: proc(b: ^strings.Builder, e: Event, quoted: bool) {
	strings.write_string(b, e.message)
	for f in e.fields {
		if f.value == nil {
			continue
		}
		strings.write_byte(b, ' ')
		strings.write_string(b, f.name)
		strings.write_byte(b, '=')
		switch v in f.value {
		case i64:
			strings.write_i64(b, v)
		case u64:
			strings.write_u64(b, v)
		case f64:
			write_rust_debug_f64(b, v)
		case bool:
			strings.write_string(b, "true" if v else "false")
		case string:
			strings.write_string(b, v)
		case Str:
			if quoted {
				write_rust_debug_str(b, string(v))
			} else {
				strings.write_string(b, string(v))
			}
		}
	}
}
