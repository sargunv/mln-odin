#+test
package mln_style

import "core:log"
import "core:strings"
import "core:testing"
import "core:thread"
import "mln:support"
import "mln:support/testkit"

// Tests that cross the package's files, and of the helpers that its tests share
// (`tests_util.odin`).

// `Log_Capture`'s contract: the `mln_` events at `Info` or above that are logged
// under its logger, each as its message and ` name=value` fields, and which
// of them a count has matched.
@(test)
port__tests__util__a_log_capture_records_its_threads_messages :: proc(t: ^testing.T) {
	testkit.begin(t)
	outer := log_capture_make()
	defer log_capture_destroy(&outer)
	context.logger = outer.logger
	capture := log_capture_make()
	testing.expect(t, log_capture_is_empty(&capture))
	{
		context.logger = capture.logger
		support.log_event(
			.Info,
			LOG_TARGET_STYLE,
			"a layer",
			{"id", support.Str("x")},
			{"n", i64(-1)},
			{"zoom", 2.0},
			{"on", true},
		)
		support.log_event(.Warn, LOG_TARGET_PARSE_STYLE, "failed", {"error", string("bad")}, {"after", u64(3)})
		support.log_event(.Error, LOG_TARGET_STYLE, "failed", {"error", 1.5})
		support.log_event(.Debug, LOG_TARGET_STYLE, "too quiet")
		support.log_event(.Error, "other_crate", "another crate's")
		elsewhere := thread.create_and_start(proc() {support.log_event(.Error, LOG_TARGET_STYLE, "another thread's")})
		thread.join(elsewhere)
		thread.destroy(elsewhere)
	}

	messages := log_capture_messages(&capture)
	defer {
		support.destroy_all(messages[:], log_message_destroy)
		delete(messages, context.allocator)
	}
	expected := []Log_Message {
		{level = .Info, target = "mln_style::style", msg = "a layer id=x n=-1 zoom=2.0 on=true"},
		{level = .Warn, target = "mln_style::parse_style", msg = "failed error=bad after=3", error = "bad"},
		{level = .Error, target = "mln_style::style", msg = "failed error=1.5", error = "1.5"},
	}
	if !testing.expect_value(t, len(messages), len(expected)) {
		return
	}
	for &m, i in messages {
		testing.expectf(t, log_message_equal(&m, &expected[i]), "%v", m)
	}
	testing.expect(t, !log_capture_is_empty(&capture))

	unchecked_after :: proc(t: ^testing.T, capture: ^Log_Capture, expected: int, loc := #caller_location) {
		unchecked := log_capture_unchecked(capture)
		defer delete(unchecked, context.allocator)
		testing.expect_value(t, len(unchecked), expected, loc = loc)
		support.destroy_all(unchecked[:], log_message_destroy)
	}
	msg := expected[0].msg
	testing.expect_value(t, log_capture_count(&capture, .Warn, LOG_TARGET_STYLE, msg), 0)
	testing.expect_value(t, log_capture_count(&capture, .Info, LOG_TARGET_GENERAL, msg), 0)
	testing.expect_value(t, log_capture_count(&capture, .Info, LOG_TARGET_STYLE, "a layer"), 0)
	testing.expect_value(t, log_capture_count_error(&capture, .Error, LOG_TARGET_PARSE_STYLE, "bad"), 0)
	testing.expect_value(t, log_capture_count_error(&capture, .Warn, LOG_TARGET_STYLE, "bad"), 0)
	testing.expect_value(t, log_capture_count_error(&capture, .Warn, LOG_TARGET_PARSE_STYLE, "good"), 0)
	unchecked_after(t, &capture, 3)
	testing.expect_value(t, log_capture_count(&capture, .Info, LOG_TARGET_STYLE, msg), 1)
	unchecked_after(t, &capture, 2)
	testing.expect_value(t, log_capture_count_error(&capture, .Warn, LOG_TARGET_PARSE_STYLE, "bad"), 1)
	unchecked_after(t, &capture, 1)

	// Outside the block the logger that it replaced is back.
	log_capture_destroy(&capture)
	log_capture_destroy(&capture)
	support.log_event(.Info, LOG_TARGET_STYLE, "to the outer capture")
	testing.expect_value(t, log_capture_count(&outer, .Info, LOG_TARGET_STYLE, "to the outer capture"), 1)
	unchecked_after(t, &outer, 0)
}

// `log_message_equal` reads every field.
@(test)
port__tests__util__log_messages_differ_by_every_field :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := Log_Message {
		level  = .Info,
		target = "t",
		msg    = "m",
		error  = "e",
	}
	others := [?]Log_Message {
		{level = .Warn, target = "t", msg = "m", error = "e"},
		{level = .Info, target = "u", msg = "m", error = "e"},
		{level = .Info, target = "t", msg = "n", error = "e"},
		{level = .Info, target = "t", msg = "m", error = "f"},
		{level = .Info, target = "t", msg = "m"},
	}
	testing.expect(t, log_message_equal(&a, &a))
	for &other in others {
		testing.expectf(t, !log_message_equal(&a, &other), "%v", other)
	}
}

// The stub feature's members, and `property_map`'s copies of what it is given.
@(test)
port__tests__util__a_stub_feature_has_what_it_was_given :: proc(t: ^testing.T) {
	testkit.begin(t)
	feature := stub_geometry_tile_feature_with_id_type(
		u64(7),
		.Polygon,
		property_map({{"a", f64(1)}, {"b", "x"}, {"a", f64(2)}}),
	)
	defer stub_geometry_tile_feature_destroy(&feature)
	f := &feature.geometry_tile_feature
	testing.expect_value(t, geometry_tile_feature_feature_type(f), Feature_Type.Polygon)
	id := geometry_tile_feature_id(f)
	defer identifier_destroy(&id)
	testing.expect(t, (id.(u64) or_else 0) == 7)
	testing.expect_value(t, sorted_map_len(&feature.properties), 2)
	a, a_ok := geometry_tile_feature_value_ref(f, "a")
	number, is_number := a.(f64)
	testing.expect(t, a_ok && is_number && number == 2)
	_, missing_ok := geometry_tile_feature_value_ref(f, "c")
	testing.expect(t, !missing_ok)
	geometries, err := geometry_tile_feature_geometries(f)
	testing.expect(t, err == nil && geometries == &feature.geometry)
}

@(test)
port__tests__util__start_is_one_instant :: proc(t: ^testing.T) {
	testkit.begin(t)
	first := start()
	testing.expect(t, first._nsec > 0 && start() == first)
}

// Whether `text` tells of an expression that needs the system's locale data
// where the library has none, whose results can't be compared with a golden
// file's. The log says so.
@(private)
lacks_locale_services :: proc(text: string, loc := #caller_location) -> bool {
	if HAS_LOCALE_SERVICES || !strings.contains(text, "locale services are unsupported") {
		return false
	}
	log.info("skipping a result: no locale services on this system", location = loc)
	return true
}
