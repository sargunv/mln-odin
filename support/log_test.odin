#+test
#+private file
// Tests of log.odin and log_capture.odin.
package mln_support

import "base:runtime"
import "core:log"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "mln:support/testkit"

LOG_TARGET_TEST :: "mln_support::test"

level_text := [Level]string {
	.Trace = "TRACE",
	.Debug = "DEBUG",
	.Info  = "INFO",
	.Warn  = "WARN",
	.Error = "ERROR",
}

// The captured events as lines `LEVEL target message name=value..`, in temp
// memory.
lines :: proc(c_: ^Capture) -> []string {
	out := make([]string, len(c_.events), context.temp_allocator)
	for e, i in c_.events {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, level_text[e.level])
		strings.write_byte(&b, ' ')
		strings.write_string(&b, e.target)
		strings.write_byte(&b, ' ')
		event_write_line(&b, e)
		out[i] = strings.to_string(b)
	}
	return out
}

@(test)
port__log__scope_captures_events_with_their_fields :: proc(t: ^testing.T) {
	testkit.begin(t)
	c := capture_make()
	defer capture_destroy(&c)
	sub := capture_subscriber(&c)
	{
		context.logger = subscriber_logger(&sub)
		log_event(.Warn, LOG_TARGET_TEST, "tile request failed", {"status", i64(404)}, {"url", Str("a.pbf")})
		log_event(.Info, LOG_TARGET_TEST, "retrying", {"after", u64(3)}, {"stale", false}, {"empty", nil})
	}
	log_event(.Error, LOG_TARGET_TEST, "after the scope") // no subscriber here
	testing.expect_value(t, len(c.events), 2)
	testing.expect_value(t, lines(&c)[0], "WARN mln_support::test tile request failed status=404 url=a.pbf")
	// An empty field (`field::Empty`) is never recorded.
	testing.expect_value(t, lines(&c)[1], "INFO mln_support::test retrying after=3 stale=false")
}

// A capture keeps its own copy of each event, whose text outlives what the
// caller logged from, and `event_write_line` prints it.
@(test)
port__log__capture_keeps_copies_and_renders_rusts_debug_text :: proc(t: ^testing.T) {
	testkit.begin(t)
	c := capture_make()
	defer capture_destroy(&c)
	sub := capture_subscriber(&c)
	{
		context.logger = subscriber_logger(&sub)
		url := strings.clone("a.pbf")
		log_event(
			.Info,
			LOG_TARGET_TEST,
			"zoomed",
			{"zoom", f64(2)},
			{"scale", f64(1.5e-7)},
			{"url", Str(url)},
			{"tile", url[:1]},
			{"delta", i64(-3)},
		)
		delete(url)
	}
	testing.expect_value(t, len(c.events), 1)
	e := c.events[0]
	testing.expect_value(t, e.level, Level.Info)
	testing.expect_value(t, e.target, LOG_TARGET_TEST)
	testing.expect_value(t, e.message, "zoomed")
	testing.expect_value(t, len(e.fields), 5)
	b := strings.builder_make(context.temp_allocator)
	event_write_line(&b, e)
	testing.expect_value(t, strings.to_string(b), "zoomed zoom=2.0 scale=1.5e-7 url=a.pbf tile=a delta=-3")
}

// tracing-subscriber's default format prints a `&str` field as Debug text and one
// logged with `%` or `?` as the text it is.
@(test)
port__log__the_full_format_quotes_only_str_fields :: proc(t: ^testing.T) {
	testkit.begin(t)
	b := strings.builder_make(context.temp_allocator)
	event_write_full(
		&b,
		{
			level = .Warn,
			target = LOG_TARGET_TEST,
			message = "Failed to load a glyph range",
			fields = {
				{"font_stack", Str("Noto \"Sans\"")},
				{"error", string("HTTP status code 404")},
				{"status", i64(404)},
				{"empty", nil},
			},
		},
	)
	event_write_full(&b, {level = .Error, target = "a", message = "b"})
	testing.expect_value(
		t,
		strings.to_string(b),
		" WARN mln_support::test: Failed to load a glyph range font_stack=\"Noto \\\"Sans\\\"\" error=HTTP status code 404 status=404\n" +
		"ERROR a: b\n",
	)
}

@(test)
port__log__enabled_filters_before_the_event :: proc(t: ^testing.T) {
	testkit.begin(t)
	c := capture_make(.Warn)
	defer capture_destroy(&c)
	sub := capture_subscriber(&c)
	testing.expect(t, !log_enabled(.Error, LOG_TARGET_TEST)) // no subscriber
	context.logger = subscriber_logger(&sub)
	testing.expect(t, !log_enabled(.Info, LOG_TARGET_TEST))
	testing.expect(t, log_enabled(.Warn, LOG_TARGET_TEST))
	log_event(.Debug, LOG_TARGET_TEST, "dropped")
	log_event(.Error, LOG_TARGET_TEST, "kept")
	testing.expect_value(t, len(c.events), 1)
	testing.expect_value(t, lines(&c)[0], "ERROR mln_support::test kept")
}

@(test)
port__log__scopes_nest_and_restore :: proc(t: ^testing.T) {
	testkit.begin(t)
	outer, inner := capture_make(), capture_make()
	defer capture_destroy(&outer)
	defer capture_destroy(&inner)
	outer_sub, inner_sub := capture_subscriber(&outer), capture_subscriber(&inner)
	{
		context.logger = subscriber_logger(&outer_sub)
		log_event(.Info, LOG_TARGET_TEST, "one")
		{
			context.logger = subscriber_logger(&inner_sub)
			log_event(.Info, LOG_TARGET_TEST, "two")
		}
		log_event(.Info, LOG_TARGET_TEST, "three")
	}
	log_event(.Info, LOG_TARGET_TEST, "four")
	testing.expect_value(t, len(outer.events), 2)
	testing.expect_value(t, lines(&outer)[1], "INFO mln_support::test three")
	testing.expect_value(t, len(inner.events), 1)
	testing.expect_value(t, lines(&inner)[0], "INFO mln_support::test two")
}

@(test)
port__log__a_scoped_subscribers_own_events_are_dropped :: proc(t: ^testing.T) {
	testkit.begin(t)
	count := 0
	sub := Subscriber {
		event = proc(data: rawptr, e: ^Event) {
			(^int)(data)^ += 1
			log_event(.Error, LOG_TARGET_TEST, "from inside the subscriber")
		},
		data = &count,
	}
	context.logger = subscriber_logger(&sub)
	log_event(.Info, LOG_TARGET_TEST, "outer")
	log_event(.Info, LOG_TARGET_TEST, "outer again")
	testing.expect_value(t, count, 2)
}

// Logs one event from inside a subscriber that logs once more for its first
// event and asks `log_enabled` in it: how many events reached it, and what
// `log_enabled` said.
Nested :: struct {
	events:  int,
	enabled: bool,
}

nested_subscriber :: proc(nested: ^Nested) -> Subscriber {
	return {event = proc(data: rawptr, e: ^Event) {
			nested := (^Nested)(data)
			nested.events += 1
			if nested.events == 1 {
				nested.enabled = log_enabled(.Error, LOG_TARGET_TEST)
				log_event(.Error, LOG_TARGET_TEST, "from inside the subscriber")
			}
		}, data = nested}
}

// Nothing guards the subscriber of the process against the events that it logs
// itself, also not while another thread has a scoped one. A child of its own, as
// that subscriber is the process's.
@(test)
port__log__the_global_subscribers_own_events_reach_it_while_no_scope_exists :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.in_child_run() {
		run, ok := testkit.child_run(
			t,
			{"mln_support.port__log__the_global_subscribers_own_events_reach_it_while_no_scope_exists"},
		)
		if !ok do return
		testing.expectf(t, run.exited && run.exit_code == 0, "%s", run.output)
		return
	}
	@(static) global: Nested
	@(static) global_sub: Subscriber
	global_sub = nested_subscriber(&global)
	testing.expect(t, log_set_global(&global_sub))
	log_event(.Error, LOG_TARGET_TEST, "no scope")
	testing.expect_value(t, global, Nested{events = 2, enabled = true})

	// A scope on another thread changes nothing for this one.
	Scope :: struct {
		set, done: sync.One_Shot_Event,
	}
	scope: Scope
	other := thread.create_and_start_with_poly_data(&scope, proc(scope: ^Scope) {
		sub := Subscriber{}
		context.logger = subscriber_logger(&sub)
		sync.one_shot_event_signal(&scope.set)
		sync.one_shot_event_wait(&scope.done)
	})
	sync.one_shot_event_wait(&scope.set)
	global = {}
	log_event(.Error, LOG_TARGET_TEST, "a scope elsewhere")
	testing.expect_value(t, global, Nested{events = 2, enabled = true})
	sync.one_shot_event_signal(&scope.done)
	thread.join(other)
	thread.destroy(other)

	// A scoped subscriber is guarded.
	{
		scoped: Nested
		sub := nested_subscriber(&scoped)
		context.logger = subscriber_logger(&sub)
		log_event(.Error, LOG_TARGET_TEST, "scoped")
		testing.expect_value(t, scoped, Nested{events = 1, enabled = false})
	}
	global = {}
	log_event(.Error, LOG_TARGET_TEST, "no scope again")
	testing.expect_value(t, global, Nested{events = 2, enabled = true})
}

Global :: struct {
	events: int, // atomic
}

@(test)
port__log__global_subscriber_installs_once_and_a_scope_wins_over_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The global subscriber outlives the test: it counts only this test's target.
	@(static) global: Global
	@(static) global_sub := Subscriber {
		enabled = proc(data: rawptr, level: Level, target: string) -> bool {
			return target == "mln_support::global_test"
		},
		event = proc(data: rawptr, e: ^Event) {
			sync.atomic_add(&(^Global)(data).events, 1)
		},
	}
	global_sub.data = &global
	testing.expect(t, log_set_global(&global_sub))
	other := Subscriber{}
	testing.expect(t, !log_set_global(&other))

	// A thread with no scope reaches the global subscriber.
	th := thread.create_and_start(proc() {
		log_event(.Info, "mln_support::global_test", "from a thread")
	})
	thread.join(th)
	thread.destroy(th)
	testing.expect_value(t, sync.atomic_load(&global.events), 1)

	// This thread's scope shadows it, and other threads don't see the scope.
	c := capture_make()
	defer capture_destroy(&c)
	sub := capture_subscriber(&c)
	context.logger = subscriber_logger(&sub)
	log_event(.Info, "mln_support::global_test", "scoped")
	testing.expect_value(t, sync.atomic_load(&global.events), 1)
	testing.expect_value(t, len(c.events), 1)
	th = thread.create_and_start(proc() {
		log_event(.Info, "mln_support::global_test", "from another thread")
	})
	thread.join(th)
	thread.destroy(th)
	testing.expect_value(t, sync.atomic_load(&global.events), 2)
	testing.expect_value(t, len(c.events), 1)
}

// A line that a logger got: its text, level, options and where it was logged.
Text_Line :: struct {
	text:     string,
	level:    runtime.Logger_Level,
	options:  runtime.Logger_Options,
	location: runtime.Source_Code_Location,
}

// A logger that appends to `lines`; free them with `text_lines_destroy`.
text_logger :: proc(lines: ^[dynamic]Text_Line, lowest_level: runtime.Logger_Level) -> runtime.Logger {
	return {
		procedure = proc(
			data: rawptr,
			level: runtime.Logger_Level,
			text: string,
			options: runtime.Logger_Options,
			location := #caller_location,
		) {
			lines := (^[dynamic]Text_Line)(data)
			append(lines, Text_Line{strings.clone(text, lines.allocator), level, options, location})
		},
		data = lines,
		lowest_level = lowest_level,
		options = {.Level, .Line},
	}
}

text_lines_destroy :: proc(lines: ^[dynamic]Text_Line) {
	for line in lines {
		delete(line.text, lines.allocator)
	}
	delete(lines^)
}

// What a logger of another kind gets of an event, in a build that isn't a
// test's: one line of text, with the logger's options and the caller's place.
@(test)
port__log__any_other_logger_gets_an_event_as_text :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines := make([dynamic]Text_Line)
	defer text_lines_destroy(&lines)
	loc := #location()
	event := Event {
		level   = .Warn,
		target  = LOG_TARGET_TEST,
		message = "tile request failed",
		fields  = {{"status", i64(404)}, {"empty", nil}, {"url", Str("a.pbf")}, {"zoom", f64(2)}},
	}
	logger := text_logger(&lines, .Info)
	logger_send(logger, event, loc)
	logger_send(logger, {level = .Trace, message = "too fine"}, loc)
	logger_send(logger, {level = .Debug, message = "too fine"}, loc)
	logger_send(logger, {level = .Info, message = "info"}, loc)
	logger_send(logger, {level = .Error, message = "error"}, loc)
	logger.lowest_level = .Debug
	logger_send(logger, {level = .Trace, message = "trace"}, loc)
	logger_send(logger, {level = .Debug, message = "debug"}, loc)

	expected := [?]Text_Line {
		{"tile request failed status=404 url=a.pbf zoom=2.0", .Warning, {.Level, .Line}, loc},
		{"info", .Info, {.Level, .Line}, loc},
		{"error", .Error, {.Level, .Line}, loc},
		{"trace", .Debug, {.Level, .Line}, loc},
		{"debug", .Debug, {.Level, .Line}, loc},
	}
	if !testing.expect_value(t, len(lines), len(expected)) do return
	for line, i in lines {
		testing.expect_value(t, line, expected[i])
	}
}

// What core:log's procs log under a subscriber is an event of the target "log",
// or the text of another logger if the subscriber names one, also while the
// subscriber handles an event.
@(test)
port__log__text_reaches_the_subscriber_or_its_text_logger :: proc(t: ^testing.T) {
	testkit.begin(t)
	c := capture_make()
	defer capture_destroy(&c)
	sub := capture_subscriber(&c)
	sub.text_logger = {}
	{
		context.logger = subscriber_logger(&sub)
		log.debug("a", 1)
		log.info("b")
		log.warnf("c %d", 2)
		log.error("d")
		log.fatal("e")
	}
	expected := []string{"DEBUG log a 1", "INFO log b", "WARN log c 2", "ERROR log d", "ERROR log e"}
	testing.expectf(t, slice.equal(lines(&c), expected), "%v", lines(&c))

	text := make([dynamic]Text_Line)
	defer text_lines_destroy(&text)
	events := 0
	logging := Subscriber {
		event = proc(data: rawptr, event: ^Event) {
			(^int)(data)^ += 1
			log.warn("from the handler")
			log_event(.Error, LOG_TARGET_TEST, "from the handler")
		},
		data = &events,
		text_logger = text_logger(&text, .Info),
	}
	{
		context.logger = subscriber_logger(&logging)
		log.debug("too fine")
		log.info("text")
		log_event(.Info, LOG_TARGET_TEST, "event")
	}
	testing.expect_value(t, events, 1)
	if !testing.expect_value(t, len(text), 2) do return
	testing.expect_value(t, text[0].text, "text")
	testing.expect_value(t, text[0].level, runtime.Logger_Level.Info)
	testing.expect_value(t, text[0].location.procedure, #procedure)
	testing.expect_value(t, text[1].text, "from the handler")
}

// A capture in a test leaves the test's own logger its text, which is what a
// failed `testing.expect` prints.
@(test)
port__log__a_capture_leaves_text_to_the_logger_it_replaces :: proc(t: ^testing.T) {
	testkit.begin(t)
	text := make([dynamic]Text_Line)
	defer text_lines_destroy(&text)
	c := capture_make()
	defer capture_destroy(&c)
	{
		context.logger = text_logger(&text, .Debug)
		sub := capture_subscriber(&c)
		context.logger = subscriber_logger(&sub)
		failing: testing.T
		testing.expect(&failing, false, "what failed")
		log_event(.Info, LOG_TARGET_TEST, "event")
	}
	testing.expect_value(t, len(c.events), 1)
	if !testing.expect_value(t, len(text), 1) do return
	testing.expect_value(t, text[0].text, "what failed")
	testing.expect_value(t, text[0].level, runtime.Logger_Level.Error)
}
