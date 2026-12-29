package mln_support

import "base:runtime"
import "core:strings"
import "core:sync"

// The severity of an event, in ascending order.
Level :: enum u8 {
	Trace,
	Debug,
	Info,
	Warn,
	Error,
}

// The value of a field. A `string` is text that the caller formatted, into temp
// memory if need be; a `Str` is a string that is itself the value. Nil is an
// empty field, which is not printed.
Field_Value :: union {
	i64,
	u64,
	f64,
	bool,
	string,
	Str,
}

// A string as a value, `{"font_stack", support.Str(name)}`: a subscriber that
// quotes values, as `event_write_full` does, quotes it, and writes a `string`
// as it is.
Str :: distinct string

// One `name = value` of an event; `{"status", i64(404)}`.
Field :: struct {
	name:  string,
	value: Field_Value,
}

// An event as a subscriber gets it. Everything in it is borrowed for the length
// of the `event` call; a subscriber that keeps any of it clones.
Event :: struct {
	level:   Level,
	target:  string, // a package's `LOG_TARGET_*`, such as "mln_engine::storage"
	message: string, // static text; values are fields
	fields:  []Field,
}

// Receives the library's events. `enabled` (nil: every event) filters by level
// and target before `event` sees one. Both run on the thread that logs, with its
// context but for `logger`. `log_set_global` makes one the process's, which any
// thread calls at any time; `subscriber_logger` makes one a `context.logger`.
Subscriber :: struct {
	enabled:     proc(data: rawptr, level: Level, target: string) -> bool,
	event:       proc(data: rawptr, event: ^Event),
	data:        rawptr,
	// Gets the text that core:log's procs log while `subscriber_logger` of this
	// subscriber is `context.logger`. Zero: `event` gets it, with the target
	// "log". A test puts the logger it replaces here, which prints what
	// `testing.expect` says about a failure.
	text_logger: runtime.Logger,
}

@(private = "file")
global_subscriber: ^Subscriber // atomic; set at most once

// Makes `s` the subscriber of the whole process, for good: it gets the events
// that are logged where `context.logger` is not set, and so all those of the
// library's own threads and of its C API. Only the first call installs (true);
// later ones change nothing (false). `s` must live until the process exits. An
// event that `s` logs itself reaches it again.
log_set_global :: proc "contextless" (s: ^Subscriber) -> (installed: bool) {
	_, installed = sync.atomic_compare_exchange_strong_explicit(&global_subscriber, nil, s, .Acq_Rel, .Acquire)
	return
}

// The logger that gives `s` the events logged under it:
//
//	context.logger = support.subscriber_logger(&subscriber)
//
// What `s` logs itself is dropped. The library's threads have a context of
// their own, so their events reach only the process's subscriber. Borrows `s`.
@(require_results)
subscriber_logger :: proc "contextless" (s: ^Subscriber) -> runtime.Logger {
	return {procedure = subscriber_logger_proc, data = s, lowest_level = .Debug}
}

// Whether an event with this level and target reaches a subscriber or a logger,
// so that a caller can skip formatting fields nobody reads.
@(require_results)
log_enabled :: proc(level: Level, target: string) -> bool {
	switch logger := context.logger; logger.procedure {
	case subscriber_logger_proc:
		s := (^Subscriber)(logger.data)
		context.logger = subscriber_busy_logger(s)
		return subscriber_accepts(s, level, target)
	case subscriber_busy_logger_proc:
		return false
	case nil, runtime.default_logger_proc:
	case:
		when !ODIN_TEST {
			return logger_levels[level] >= logger.lowest_level
		}
	}
	return subscriber_accepts(sync.atomic_load_explicit(&global_subscriber, .Acquire), level, target)
}

// Logs an event. `target` is the package's `LOG_TARGET_*` constant, `message` a
// static string; values go in `fields`. It goes to
//
// - the subscriber whose `subscriber_logger` is `context.logger`;
// - without a `context.logger`, or with the default one, the subscriber of the
//   process (`log_set_global`), if there is one;
// - any other `context.logger`, as text (`event_write_line`). Not in a test
//   build, where core:testing's logger counts every error as a failure of the
//   test: there the subscriber of the process gets it.
//
// ```
// support.log_event(.Warn, LOG_TARGET_STORAGE, "tile request failed", {"status", i64(404)}, {"url", support.Str("a.pbf")})
// ```
log_event :: proc(level: Level, target: string, message: string, fields: ..Field, loc := #caller_location) {
	event := Event{level, target, message, fields}
	switch logger := context.logger; logger.procedure {
	case subscriber_logger_proc:
		subscriber_send((^Subscriber)(logger.data), &event)
		return
	case subscriber_busy_logger_proc:
		return
	case nil, runtime.default_logger_proc:
	case:
		when !ODIN_TEST {
			logger_send(logger, event, loc)
			return
		}
	}
	s := sync.atomic_load_explicit(&global_subscriber, .Acquire)
	if subscriber_accepts(s, level, target) {
		s.event(s.data, &event)
	}
}

// Whether `s` takes an event with this level and target. Nil takes none.
@(private = "file")
subscriber_accepts :: proc(s: ^Subscriber, level: Level, target: string) -> bool {
	return s != nil && s.event != nil && (s.enabled == nil || s.enabled(s.data, level, target))
}

// Gives `event` to `s`, whose logger is `context.logger`.
@(private = "file")
subscriber_send :: proc(s: ^Subscriber, event: ^Event) {
	context.logger = subscriber_busy_logger(s)
	if subscriber_accepts(s, event.level, event.target) {
		s.event(s.data, event)
	}
}

// The procedure of `subscriber_logger`, whose `data` is the `^Subscriber`. Only
// core:log's procs call it, with their text: `log_event` calls the subscriber.
@(private = "file")
subscriber_logger_proc :: proc(
	data: rawptr,
	level: runtime.Logger_Level,
	text: string,
	options: runtime.Logger_Options,
	loc := #caller_location,
) {
	s := (^Subscriber)(data)
	if s.text_logger.procedure != nil {
		subscriber_forward_text(s, level, text, loc)
		return
	}
	event := Event {
		target  = "log",
		message = text,
	}
	switch level {
	case .Debug:
		event.level = .Debug
	case .Info:
		event.level = .Info
	case .Warning:
		event.level = .Warn
	case .Error, .Fatal:
		event.level = .Error
	}
	subscriber_send(s, &event)
}

// `context.logger` while `s` handles an event. It drops events, which the
// default logger would pass on to the subscriber of the process.
@(private = "file")
subscriber_busy_logger :: proc "contextless" (s: ^Subscriber) -> runtime.Logger {
	return {procedure = subscriber_busy_logger_proc, data = s, lowest_level = .Debug}
}

@(private = "file")
subscriber_busy_logger_proc :: proc(
	data: rawptr,
	level: runtime.Logger_Level,
	text: string,
	options: runtime.Logger_Options,
	loc := #caller_location,
) {
	subscriber_forward_text((^Subscriber)(data), level, text, loc)
}

// Logs `text` to the `text_logger` of `s`, if it has one.
@(private = "file")
subscriber_forward_text :: proc(
	s: ^Subscriber,
	level: runtime.Logger_Level,
	text: string,
	loc: runtime.Source_Code_Location,
) {
	logger := s.text_logger
	if logger.procedure != nil && level >= logger.lowest_level {
		logger.procedure(logger.data, level, text, logger.options, loc)
	}
}

// The level of core:log for each level of an event.
@(private = "file", rodata)
logger_levels := [Level]runtime.Logger_Level {
	.Trace = .Debug,
	.Debug = .Debug,
	.Info  = .Info,
	.Warn  = .Warning,
	.Error = .Error,
}

// Logs `event` to `logger`, which is not a subscriber's, as text that `loc`
// logged. Formats nothing if the logger doesn't take the level.
@(private)
logger_send :: proc(logger: runtime.Logger, event: Event, loc: runtime.Source_Code_Location) {
	level := logger_levels[event.level]
	if level < logger.lowest_level {
		return
	}
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	text := strings.builder_make(context.temp_allocator)
	event_write_line(&text, event)
	logger.procedure(logger.data, level, strings.to_string(text), logger.options, loc)
}
