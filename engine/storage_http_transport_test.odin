#+test
#+private file
package mln_engine

import "core:slice"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// From `context.allocator`.
to_vec :: proc(s: string) -> [dynamic]u8 {
	bytes_ := make([dynamic]u8, 0, len(s))
	append(&bytes_, s)
	return bytes_
}

// The answer to `resource` from a transfer with a body. The caller frees it.
response :: proc(status: i64, headers: []Http_Headers_Header, resource: ^Resource) -> Response {
	transfer := Raw_Response {
		status = status,
		headers = http_headers_clone(headers),
		body = {value = to_vec("tile")},
		stale = false,
		allocator = context.allocator,
	}
	return build_response(resource, {value = transfer})
}

@(test)
storage__http_transport__tests__a_byte_range_can_report_the_whole_resources_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	resource := resource_source("https://example.com/video")
	defer resource_destroy(&resource)
	resource.data_range = [2]u64{0, 3}
	size :: proc(range: string, resource: ^Resource) -> Maybe(u64) {
		res := response(206, {{"Content-Range", range}}, resource)
		defer response_destroy(&res)
		return res.total_size
	}
	testing.expect_value(t, size("Bytes 0-3/1234", &resource), 1234)
	testing.expect_value(t, size("bytes 0-3/*", &resource), nil)
	testing.expect_value(t, size("items 0-3/1234", &resource), nil)
	testing.expect_value(t, size("bytes 0-3", &resource), nil)
}

@(test)
storage__http_transport__tests__a_stored_copy_of_unknown_age_counts_as_expired :: proc(t: ^testing.T) {
	testkit.begin(t)
	resource := resource_make(.Tile, "http://example.com/tile.pbf")
	defer resource_destroy(&resource)
	headers := []Http_Headers_Header{{"Cache-Control", "max-age=43200"}}
	before := now()
	fresh := response(200, headers, &resource)
	defer response_destroy(&fresh)
	expires, ok := fresh.caching.expires.?
	testing.expect(t, ok && expires > before)
	transfer := Raw_Response {
		status = 200,
		headers = http_headers_clone(headers),
		body = {value = to_vec("tile")},
		stale = true,
		allocator = context.allocator,
	}
	stale := build_response(&resource, {value = transfer})
	defer response_destroy(&stale)
	expires, ok = stale.caching.expires.?
	testing.expect(t, ok && expires <= now())
	testing.expect(t, !stale.caching.must_revalidate)
	testing.expect(t, response_data(&stale) != nil && !response_is_error(&stale))
}

// A 200 to a ranged request is rejected as an error without caching rules;
// a 206 delivers the range as usual.
@(test)
storage__http_transport__tests__a_200_to_a_ranged_request_is_an_error_without_caching_rules :: proc(t: ^testing.T) {
	testkit.begin(t)
	resource := resource_make(.Source, "https://example.com/archive.pmtiles")
	defer resource_destroy(&resource)
	resource.data_range = [2]u64{1, 2}
	ignored := response(200, {{"Cache-Control", "max-age=600"}}, &resource)
	defer response_destroy(&ignored)
	error := response_error_ref(&ignored)
	if !testing.expect(t, error != nil, "error") {
		return
	}
	testing.expect_value(t, error.reason, Reason.Other)
	testing.expectf(t, strings.contains(error.message, "Range"), "%s", error.message)
	testing.expect(t, response_data(&ignored) == nil)
	testing.expect_value(t, ignored.caching.expires, nil)

	partial := response(206, {{"Cache-Control", "max-age=600"}}, &resource)
	defer response_destroy(&partial)
	testing.expect(t, response_error_ref(&partial) == nil)
	data := response_data(&partial)
	testing.expect(t, data != nil && string(data.bytes[:]) == "tile")
	testing.expect(t, partial.caching.expires != nil)
}

tile :: proc() -> Resource {
	return resource_make(.Tile, "https://example.com/0/0/0.png")
}

tile_of :: proc(format: Tile_Format) -> Resource {
	scheme := mln_style.Scheme.Xyz
	return resource_tile(
		"https://example.com/{z}/{x}/{y}",
		1.0,
		0,
		0,
		0,
		tile_addressing_from_scheme(scheme),
		format,
		.All,
	)
}

@(test)
storage__http_transport__tests__tiles_and_images_accept_what_they_decode_as_first :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Takes ownership of `resource`.
	accept :: proc(resource: Resource) -> Maybe(string) {
		resource := resource
		defer resource_destroy(&resource)
		value, ok := accept_header(&resource, {})
		return value if ok else nil
	}
	testing.expect_value(
		t,
		accept(tile_of(.Mvt)),
		"application/vnd.mapbox-vector-tile, application/x-protobuf, */*;q=0.1",
	)
	testing.expect_value(t, accept(tile_of(.Mlt)), "application/vnd.maplibre-tile, */*;q=0.1")
	images := "image/png, image/webp, image/jpeg, */*;q=0.1"
	testing.expect_value(t, accept(tile_of(.Image)), images)
	testing.expect_value(t, accept(resource_image("https://example.com/image")), images)
	testing.expect_value(t, accept(resource_sprite_image("https://example.com/sprite", 1.0)), images)
	testing.expect_value(t, accept(resource_style("https://example.com/style.json")), nil)
	testing.expect_value(t, accept(resource_sprite_json("https://example.com/sprite", 1.0)), nil)
}

@(test)
storage__http_transport__tests__a_hosts_accept_replaces_the_defaults :: proc(t: ^testing.T) {
	testkit.begin(t)
	resource := tile_of(.Mlt)
	defer resource_destroy(&resource)
	headers := []Http_Headers_Header{{"accept", "application/x-custom"}}
	expect_absent(t, accept_header(&resource, headers))
	other := []Http_Headers_Header{{"X-Token", "a"}}
	expect_present(t, accept_header(&resource, other), "application/vnd.maplibre-tile, */*;q=0.1")
}

@(test)
storage__http_transport__tests__a_hosts_user_agent_replaces_the_default :: proc(t: ^testing.T) {
	testkit.begin(t)
	headers := []Http_Headers_Header{{"user-agent", "Custom/1.0"}}
	expect_absent(t, user_agent_header("App/1.0", headers))
	other := []Http_Headers_Header{{"X-Token", "a"}}
	expect_present(t, user_agent_header("App/1.0", other), "App/1.0")
}

@(test)
storage__http_transport__tests__request_headers_combine_engine_defaults_and_host_overrides :: proc(t: ^testing.T) {
	testkit.begin(t)
	resource := tile_of(.Mlt)
	defer resource_destroy(&resource)
	resource.data_range = [2]u64{10, 20}
	resource.prior = Prior {
		etag      = strings.clone(`"v1"`),
		modified  = Timestamp(1_420_070_400),
		allocator = context.allocator,
	}
	extra := []Http_Headers_Header{{"X-Token", "secret"}, {"User-Agent", "Override/2.0"}}
	built := build_request_headers(&resource, extra, "Default/1.0")
	defer http_headers_destroy(&built)
	testing.expectf(
		t,
		slice.equal(
			built[:],
			{
				{"Range", "bytes=10-20"},
				{"Accept-Encoding", "identity"},
				{"If-None-Match", `"v1"`},
				{"Accept", "application/vnd.maplibre-tile, */*;q=0.1"},
				{"X-Token", "secret"},
				{"User-Agent", "Override/2.0"},
			},
		),
		"%v",
		built,
	)
	// Without host headers (e.g. after a cross-origin redirect), engine
	// defaults return and no host headers remain.
	stripped := build_request_headers(&resource, {}, "Default/1.0")
	defer http_headers_destroy(&stripped)
	testing.expectf(
		t,
		slice.equal(
			stripped[:],
			{
				{"Range", "bytes=10-20"},
				{"Accept-Encoding", "identity"},
				{"If-None-Match", `"v1"`},
				{"Accept", "application/vnd.maplibre-tile, */*;q=0.1"},
				{"User-Agent", "Default/1.0"},
			},
		),
		"%v",
		stripped,
	)
}

@(test)
storage__http_transport__tests__user_agent_validation_accepts_printable_ascii_only :: proc(t: ^testing.T) {
	testkit.begin(t)
	for valid in ([]string{"MyApp/1.0", "io.openbeta", "MyApp/1.0 (Android 15)\tmln-rs"}) {
		testing.expectf(t, validate_user_agent(valid) == nil, "%q", valid)
	}
	for invalid in ([]string{"", "   \t ", "bad\r\nvalue", "bad\x00value", "bad\x7fvalue", "café/1.0"}) {
		testing.expectf(t, validate_user_agent(invalid) != nil, "%q", invalid)
	}
}

// A browser preflights a cross-origin request whose `Accept` isn't
// CORS-safelisted (Fetch standard, "CORS-safelisted request-header").
@(test)
storage__http_transport__tests__every_accept_is_cors_safelisted :: proc(t: ^testing.T) {
	testkit.begin(t)
	unsafe_byte :: proc(b: u8) -> bool {
		return (b < 0x20 && b != '\t') || b == 0x7f || strings.index_byte(`"():<>?@[\]{}`, b) >= 0
	}
	resources := []Resource{tile_of(.Mvt), tile_of(.Mlt), tile_of(.Image), resource_image("https://example.com/image")}
	defer for &resource in resources {
		resource_destroy(&resource)
	}
	for &resource in resources {
		accept, ok := accept_header(&resource, {})
		testing.expect(t, ok)
		any_unsafe := false
		for b in transmute([]u8)accept {
			any_unsafe ||= unsafe_byte(b)
		}
		testing.expectf(t, len(accept) <= 128 && !any_unsafe, "%s", accept)
	}
}

@(test)
storage__http_transport__tests__content_types_name_vector_tile_formats :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_present(t, vector_tile_format("application/vnd.maplibre-tile"), Tile_Format.Mlt)
	expect_present(t, vector_tile_format("application/vnd.maplibre-vector-tile"), Tile_Format.Mlt)
	expect_present(t, vector_tile_format("Application/X-Protobuf; charset=binary"), Tile_Format.Mvt)
	expect_present(t, vector_tile_format("application/vnd.mapbox-vector-tile"), Tile_Format.Mvt)
	expect_absent(t, vector_tile_format("application/octet-stream"))
}

@(test)
storage__http_transport__tests__a_vector_tile_of_the_other_format_warns_and_still_delivers :: proc(t: ^testing.T) {
	testkit.begin(t)
	log := log_capture_make()
	defer log_capture_destroy(&log)
	context.logger = log.logger
	resource := tile_of(.Mlt)
	defer resource_destroy(&resource)
	res := response(200, {{"Content-Type", "application/x-protobuf"}}, &resource)
	defer response_destroy(&res)
	testing.expect(t, response_data(&res) != nil && !response_is_error(&res))
	warning :=
		"The response's content type isn't the tileset's tile format " +
		"url=https://example.com/0/0/0 expected=MLT actual=application/x-protobuf"
	testing.expect_value(t, log_capture_count(&log, .Warn, LOG_TARGET_HTTP_REQUEST, warning), 1)
	testing.expect_value(t, log_capture_unchecked_count(&log), 0)
}

@(test)
storage__http_transport__tests__a_vector_tile_of_its_own_or_no_named_format_doesnt_warn :: proc(t: ^testing.T) {
	testkit.begin(t)
	log := log_capture_make()
	defer log_capture_destroy(&log)
	context.logger = log.logger
	answer_and_destroy :: proc(status: i64, content_type: string, format: Tile_Format) {
		resource := tile_of(format)
		defer resource_destroy(&resource)
		res := response(status, {{"Content-Type", content_type}}, &resource)
		response_destroy(&res)
	}
	answer_and_destroy(200, "application/vnd.maplibre-tile", .Mlt)
	answer_and_destroy(200, "application/octet-stream", .Mlt)
	answer_and_destroy(200, "application/x-protobuf", .Mvt)
	answer_and_destroy(200, "application/x-protobuf", .Image)
	answer_and_destroy(404, "application/x-protobuf", .Mlt)
	testing.expect_value(t, log_capture_unchecked_count(&log), 0)
}

// Seconds from now until the response expires.
lifetime :: proc(t: ^testing.T, res: ^Response, loc := #caller_location) -> i64 {
	expires, ok := res.caching.expires.?
	testing.expect(t, ok, "expires", loc = loc)
	return i64(expires) - i64(now())
}

// A response's caching rules come from its headers, as servers send
// them, in any order and over several lines, and a 304 renews the
// requester's copy: with a heuristic lifetime from its modification
// date, unless it must revalidate. nil is a response stale at once.
@(test)
storage__http_transport__tests__caching_rules_come_from_the_headers :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		status:                int,
		headers:               []Http_Headers_Header,
		prior_modified:        Maybe(Timestamp),
		prior_must_revalidate: bool,
		expected:              Maybe(i64),
		must_revalidate:       bool,
	}
	modified := Timestamp(i64(now()) - 1000)
	//odinfmt: disable
	cases := []Case {
		// NSURLSession's order on Apple platforms, and the other.
		{200, {{"Cache-Control", "max-age=600"}, {"Expires", "Fri, 20 Nov 2026 22:59:19 GMT"}, {"Age", "530"}}, nil, false, 70, false},
		{200, {{"Expires", "Fri, 20 Nov 2026 22:59:19 GMT"}, {"Cache-Control", "max-age=600"}, {"Age", "530"}}, nil, false, 70, false},
		{200, {{"Expires", "Sat, 21 Nov 2026 00:21:36 GMT"}, {"Cache-Control", "max-age=3600"}, {"cache-control", "public"}, {"Age", "1134"}}, nil, false, 3600 - 1134, false},
		{200, {{"Cache-Control", "max-age=600"}, {"Age", "99999999999999999999999"}}, nil, false, nil, false},
		{304, {{"Cache-Control", "public"}}, modified, false, 100, false},
		{304, {{"ETag", `"a"`}}, modified, false, 100, false},
		{304, {{"ETag", `"a"`}}, modified, true, nil, true},
		// A 200 without `Last-Modified` gets no heuristic from the copy's.
		{200, {{"Cache-Control", "public"}}, modified, false, nil, false},
	}
	//odinfmt: enable
	testing.expect_value(t, len(cases), 8)
	for c in cases {
		resource := tile()
		defer resource_destroy(&resource)
		if c.prior_modified != nil || c.prior_must_revalidate {
			resource.prior = Prior {
				modified = c.prior_modified,
				caching = Caching{expires = nil, must_revalidate = c.prior_must_revalidate},
			}
		}
		res := response(i64(c.status), c.headers, &resource)
		defer response_destroy(&res)
		testing.expectf(t, (c.status == 304) == response_is_not_modified(&res), "%v", c.headers)
		testing.expectf(t, c.must_revalidate == res.caching.must_revalidate, "%v", c.headers)
		seconds := lifetime(t, &res)
		if expected, ok := c.expected.?; ok {
			testing.expectf(t, abs(seconds - expected) <= 1, "%v: %ds", c.headers, seconds)
		} else {
			testing.expectf(t, seconds <= 0, "%v: %ds", c.headers, seconds)
		}
	}
}

@(test)
storage__http_transport__tests__no_store_is_not_stored :: proc(t: ^testing.T) {
	testkit.begin(t)
	resource := tile()
	defer resource_destroy(&resource)
	res := response(200, {{"Cache-Control", "no-store"}}, &resource)
	defer response_destroy(&res)
	testing.expect(t, res.no_store)
}

@(test)
storage__http_transport__tests__an_error_has_no_caching_rules :: proc(t: ^testing.T) {
	testkit.begin(t)
	resource := tile()
	defer resource_destroy(&resource)
	res := response(503, {{"Cache-Control", "max-age=600"}}, &resource)
	defer response_destroy(&res)
	testing.expect(t, response_is_error(&res))
	testing.expect_value(t, res.caching.expires, nil)
}

// The constant follows the version that every package of the workspace has.
@(test)
port__storage__http_transport__the_user_agent_has_the_workspaces_version :: proc(t: ^testing.T) {
	testkit.begin(t)
	manifest, ok := testkit.read_crate_file(t, "", "Cargo.toml", context.temp_allocator)
	if !ok {
		return
	}
	_, _, package_ := strings.partition(string(manifest), "[workspace.package]")
	_, _, value := strings.partition(package_, "\nversion = \"")
	version, _, _ := strings.partition(value, "\"")
	testing.expect_value(t, USER_AGENT, strings.concatenate({"mln-rs/", version}, context.temp_allocator))
}

// How often a cancel handler ran and was freed.
Handled :: struct {
	ran:   int,
	freed: int,
}

// A cancel handler that counts in `handled`.
handler :: proc(handled: ^Handled) -> support.Job {
	return support.job_make(handled, proc(handled: ^^Handled) {
		handled^.ran += 1
	}, proc(handled: ^^Handled) {
		handled^.freed += 1
	})
}

// A transfer of a request whose responses go to the returned receiver, which
// is disconnected once the request's callback was released.
transfer_make :: proc() -> (transfer: Transfer_Request, request: Request, answers: support.Receiver(Response)) {
	answered: support.Sender(Response)
	answered, answers = support.channel_make(Response, response_destroy)
	transfer, request = transfer_request_answered(
		resource_make(.Unknown, "http://example.invalid/test"),
		support.closure_create(answered, proc(env: rawptr, response: Response) {
				support.sender_send((^support.Sender(Response))(env)^, response)
			}, support.sender_destroy),
	)
	return transfer, request, answers
}

// A transfer that ends without `transfer_request_finish` releases its
// request's callback without an answer.
@(test)
port__storage__http_transport__a_transfer_dropped_unfinished_answers_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	transfer, request, answers := transfer_make()
	defer support.receiver_destroy(&answers)
	defer request_destroy(&request)
	transfer_request_destroy(&transfer)
	_, answered, released := support.receiver_try_recv(answers)
	testing.expect(t, !answered && released)
	transfer_request_destroy(&transfer)
}

// Dropping the request runs the transfer's cancel handler once, and the
// transfer answers nothing after that.
@(test)
port__storage__http_transport__dropping_the_request_runs_the_cancel_handler :: proc(t: ^testing.T) {
	testkit.begin(t)
	handled: Handled
	transfer, request, answers := transfer_make()
	defer support.receiver_destroy(&answers)
	transfer_request_set_cancel_handler(&transfer, handler(&handled))
	testing.expect(t, !transfer_request_is_cancelled(&transfer))
	request_destroy(&request)
	testing.expect(t, transfer_request_is_cancelled(&transfer))
	testing.expect_value(t, handled, Handled{1, 1})
	// One set after the drop runs right away.
	transfer_request_set_cancel_handler(&transfer, handler(&handled))
	testing.expect_value(t, handled, Handled{2, 2})
	transfer_request_finish(transfer, {value = {status = 204, allocator = context.allocator}})
	_, answered, released := support.receiver_try_recv(answers)
	testing.expect(t, !answered && released)
}

// Finishing a transfer discards its cancel handler without running it.
@(test)
port__storage__http_transport__finishing_a_transfer_discards_the_cancel_handler :: proc(t: ^testing.T) {
	testkit.begin(t)
	handled: Handled
	transfer, request, answers := transfer_make()
	defer support.receiver_destroy(&answers)
	transfer_request_set_cancel_handler(&transfer, handler(&handled))
	transfer_request_finish(transfer, {err = resource_error_make(.Connection, "refused")})
	testing.expect_value(t, handled, Handled{0, 1})
	request_destroy(&request)
	testing.expect_value(t, handled, Handled{0, 1})
	res, answered, _ := support.receiver_try_recv(answers)
	defer response_destroy(&res)
	if !testing.expect(t, answered, "an answer") {
		return
	}
	error := response_error_ref(&res)
	testing.expect(t, error != nil && error.reason == .Connection && error.message == "refused")
}

// The other statuses: what each answers, when it may be retried, and whether it
// has caching rules.
@(test)
port__storage__http_transport__each_status_has_its_answer :: proc(t: ^testing.T) {
	testkit.begin(t)
	resource := resource_make(.Style, "https://example.com/style.json")
	defer resource_destroy(&resource)
	Case :: struct {
		status:      i64,
		reason:      Reason,
		message:     string,
		retry_after: Maybe(i64),
	}
	headers := []Http_Headers_Header{{"X-Rate-Limit-Reset", "1420070400"}, {"Cache-Control", "no-store"}}
	cases := []Case {
		{0, .Other, "HTTP status code 0", nil},
		{302, .Other, "HTTP status code 302", nil},
		{400, .Other, "HTTP status code 400", nil},
		{404, .Not_Found, "HTTP status code 404", nil},
		{408, .Connection, "HTTP status code 408", nil},
		{429, .Rate_Limit, "HTTP status code 429", 1_420_070_400},
		{499, .Other, "HTTP status code 499", nil},
		// A server error reads only `Retry-After`.
		{500, .Server, "HTTP status code 500", nil},
		{599, .Server, "HTTP status code 599", nil},
		{600, .Other, "HTTP status code 600", nil},
	}
	for c in cases {
		res := response(c.status, headers, &resource)
		defer response_destroy(&res)
		error := response_error_ref(&res)
		if !testing.expectf(t, error != nil, "%d", c.status) {
			continue
		}
		testing.expectf(t, error.reason == c.reason && error.message == c.message, "%d: %v", c.status, error^)
		retry_after: Maybe(i64)
		if at, ok := error.retry_after.?; ok {
			retry_after = i64(at)
		}
		testing.expectf(t, retry_after == c.retry_after, "%d: %v", c.status, retry_after)
		testing.expectf(t, res.caching == Caching{} && !res.no_store, "%d: %v", c.status, res.caching)
	}
	limited := response(
		429,
		{{"Retry-After", "Thu, 01 Jan 2015 00:00:00 GMT"}, {"X-Rate-Limit-Reset", "5"}},
		&resource,
	)
	defer response_destroy(&limited)
	testing.expect_value(t, response_error_ref(&limited).retry_after, Timestamp(1_420_070_400))
}

// A tile that isn't there and an empty answer are cached as their headers say,
// and a header sent again replaces the one before, but for `Cache-Control`.
@(test)
port__storage__http_transport__answers_without_a_body_have_caching_rules :: proc(t: ^testing.T) {
	testkit.begin(t)
	resource := tile()
	defer resource_destroy(&resource)
	headers := []Http_Headers_Header {
		{"ETAG", "old"},
		{"Last-Modified", "Thu, 01 Jan 2015 00:00:00 GMT"},
		{"cache-control", "must-revalidate"},
		{"Age", " 100 "},
		{"Age", "1x"},
		{"etag", "new"},
		{"last-modified", "Fri, 02 Jan 2015 00:00:00 GMT"},
		{"Cache-Control", "max-age=600, no-store"},
		{"Content-Range", "bytes 0-3/9"},
		{"content-range", "bytes 0-3/ 7 "},
	}
	for status in ([]i64{204, 206, 404}) {
		res := response(status, headers, &resource)
		defer response_destroy(&res)
		testing.expectf(t, response_is_no_content(&res) == (status == 204), "%d", status)
		testing.expectf(t, response_is_absent_tile(&res) == (status == 404), "%d", status)
		seconds := lifetime(t, &res)
		testing.expectf(t, abs(seconds - 600) <= 1, "%d: %ds", status, seconds)
		testing.expectf(t, res.caching.must_revalidate && res.no_store, "%d", status)
		testing.expect_value(t, res.etag, "new")
		testing.expect_value(t, res.modified, Timestamp(1_420_156_800))
		testing.expect_value(t, res.total_size, 7)
	}
	// An `Age` without a number is none, not the oldest.
	ageless := response(200, {{"Cache-Control", "max-age=600"}, {"Age", " "}}, &resource)
	defer response_destroy(&ageless)
	testing.expect(t, abs(lifetime(t, &ageless) - 600) <= 1)
	// A failed transfer has its own error, with nothing else.
	failed := build_response(&resource, {err = resource_error_with_retry_after(.Server, "lost", Timestamp(9))})
	defer response_destroy(&failed)
	error := response_error_ref(&failed)
	testing.expect(t, error != nil && error.reason == .Server && error.message == "lost")
	testing.expect_value(t, error.retry_after, Timestamp(9))
	testing.expect_value(t, failed.caching, Caching{})
	// So has a body that failed to arrive after a success status.
	cut := build_response(
		&resource,
		{
			value = Raw_Response {
				status = 200,
				headers = http_headers_clone(headers),
				body = {err = resource_error_make(.Connection, "cut")},
				allocator = context.allocator,
			},
		},
	)
	defer response_destroy(&cut)
	error = response_error_ref(&cut)
	testing.expect(t, error != nil && error.reason == .Connection && error.message == "cut")
	testing.expect_value(t, cut.caching, Caching{})
	testing.expect_value(t, cut.etag, "new")
}

@(test)
port__storage__http_transport__a_prior_modification_date_asks_only_without_an_etag :: proc(t: ^testing.T) {
	testkit.begin(t)
	resource := resource_make(.Style, "https://example.com/style.json")
	defer resource_destroy(&resource)
	resource.prior = Prior {
		modified = Timestamp(1_420_070_400),
	}
	built := build_request_headers(&resource, {}, nil)
	defer http_headers_destroy(&built)
	testing.expectf(t, slice.equal(built[:], {{"If-Modified-Since", "Thu, 01 Jan 2015 00:00:00 GMT"}}), "%v", built)
	testing.expect_value(t, sanitize_url("https://example.com/a?b?c"), "https://example.com/a")
	testing.expect_value(t, sanitize_url("https://example.com/a#b"), "https://example.com/a#b")
}

// Odd authorities: an empty port is the default one, the user goes with what is
// before the last `@`, and what isn't a port or a closed bracket has no origin.
@(test)
port__storage__http_transport__an_origin_needs_a_host_and_a_port :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, same_origin("https://example.test:/a", "HTTPS://example.test:443"))
	testing.expect(t, same_origin("http://a@b:1@example.test:81", "http://example.test:81/"))
	testing.expect(t, same_origin("http://[::A]", "http://[::a]:80"))
	testing.expect(t, same_origin("http://example.test/@other.test", "http://example.test/a:81"))
	testing.expect(t, !same_origin("http://example.test:65536/", "http://example.test:65536/"))
	testing.expect(t, !same_origin("http://example.test:x/", "http://example.test:x/"))
	testing.expect(t, !same_origin("http://[::1/", "http://[::1/"))
	testing.expect(t, !same_origin("http://user@/", "http://user@/"))
	testing.expect(t, !same_origin("example.test", "example.test"))
	testing.expect(t, !same_origin("http://example.test:80/", "https://example.test:80/"))
}
