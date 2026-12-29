#+test
#+private file
package mln_ffi_c

import "core:fmt"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import "mln:support"
import "mln:support/testkit"

view :: proc(text: string) -> mln_buffer_view {
	return mln_buffer_view{data = raw_data(text), size = uint(len(text))}
}

@(test)
transforms__tests__headers_must_be_fields_the_library_does_not_manage :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		name, value, err := http_header(view("X-Token"), view("a b"))
		defer delete(name)
		defer delete(value)
		testing.expect(t, err == nil, "the header is valid")
		testing.expect_value(t, name, "X-Token")
		testing.expect_value(t, value, "a b")
	}
	refused := [6][2]string {
		{"Bad Name", "v"},
		{"", "v"},
		{"X", "bad\r\nvalue"},
		{"range", "bytes=0-1"},
		{"X", "\xff"},
		{"X", "a\x00b"},
	}
	for header in refused {
		name, value, err := http_header(view(header[0]), view(header[1]))
		defer delete(name)
		defer delete(value)
		if testing.expectf(t, err != nil, "%q: %q is accepted", header[0], header[1]) {
			testing.expect(t, !strings.contains(err.message, `value"`), err.message)
		}
	}
	null := mln_buffer_view {
		data = nil,
		size = 1,
	}
	name, value, err := http_header(null, view("v"))
	defer delete(name)
	defer delete(value)
	testing.expect(t, err != nil)
}

@(test)
transforms__tests__an_answer_names_a_refused_header_but_not_its_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	headers := [2]mln_http_header {
		{name = view("X-Token"), value = view("token")},
		{name = view("Authorization"), value = view("secret\r\n")},
	}
	response := mln_resource_transform_response {
		size         = size_of(mln_resource_transform_response),
		url          = view(""),
		headers      = &headers[0],
		header_count = len(headers),
	}
	value, error := host_response(&response)
	defer mln_engine.transformed_destroy(&value)
	if !testing.expect(t, error != nil) {
		return
	}
	testing.expect(t, strings.has_prefix(error.message, "header 1:"), error.message)
	testing.expect(t, !strings.contains(error.message, "secret"), error.message)
}

@(test)
transforms__tests__a_released_transform_request_fails_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The result's error lives in temp memory: the channel takes a copy of its
	// message, nil for a result without an error. The dispose runs the task in
	// the library's context, so the copy's allocator is
	// `support.process_allocator()`.
	sender, receiver := support.channel_make(Maybe(string), proc(item: ^Maybe(string)) {
		if message_, ok := item.?; ok {
			delete(message_, support.process_allocator())
		}
	})
	defer support.receiver_destroy(&receiver)
	finished := support.task_make(
		sender,
		proc(sender: ^support.Sender(Maybe(string)), result: mln_engine.Transform_Result) {
			result := result
			message_: Maybe(string)
			if result.err != nil {
				message_ = strings.clone(result.err.message, support.process_allocator())
			}
			mln_engine.transformed_destroy(&result.value)
			support.sender_send(sender^, message_)
		},
		proc(sender: ^support.Sender(Maybe(string))) {support.sender_destroy(sender)},
	)
	request, insert_err := handle_table_insert(
		&transform_requests,
		support.arc_create(Transform_Request{finished = finished}, transform_request_destroy),
	)
	if !testing.expect(t, insert_err == nil, "the table is full") {
		return
	}
	tests_dispose(request)
	sent, ok, _ := support.receiver_try_recv(receiver)
	if testing.expect(t, ok, "the request sent nothing") {
		error, failed_ := sent.?
		defer delete(error, support.process_allocator())
		testing.expect(t, failed_)
		testing.expect(t, strings.contains(error, "without an answer"), error)
	}
	again := _export_mln_resource_transform_request_complete(mln_resource_transform_request(request), nil, nil)
	testing.expect_value(t, again, mln_status.INVALID_STATE)
	_, ok, _ = support.receiver_try_recv(receiver)
	testing.expect(t, !ok)
}

// The paths that end a transform's request.

// What the host was given, and what the library got. Everything runs on the
// test's thread.
Host :: struct {
	request:     mln_resource_transform_request, // NULL: the transform was not called.
	kind:        mln_resource_kind,
	url:         string, // Owned.
	releases:    int, // of the transform's user data
	answers:     int,
	transformed: mln_engine.Transformed, // Owned: the last answer's.
	error:       mln_engine.Resource_Error, // Owned, in the process allocator: the last answer's.
}

host_destroy :: proc(self: ^Host) {
	delete(self.url, support.process_allocator())
	mln_engine.transformed_destroy(&self.transformed)
	mln_engine.resource_error_destroy(&self.error, support.process_allocator())
	self^ = {}
}

// Asks a transform of `host` on `queue_handle` to change a request of a tile at
// `url`. `host` must stay at its address until it is destroyed.
host_ask :: proc(host: ^Host, url: string, queue_handle: mln_delivery_queue = NULL) {
	transform :: proc "c" (
		user_data: rawptr,
		kind: mln_resource_kind,
		url: mln_buffer_view,
		request: mln_resource_transform_request,
	) {
		context = library_context()
		host := (^Host)(user_data)
		host.request, host.kind = request, kind
		text, _ := buffer_text(url, "url")
		host.url = strings.clone(text)
	}
	callback, checked, err := registration_make(
		"transform",
		mln_resource_transform_callback(transform),
		host,
		proc "c" (user_data: rawptr) {(^Host)(user_data).releases += 1},
		queue_handle,
	)
	fmt.assertf(err == nil, "the registration failed")
	registration := shared_registration_create(checked)
	registration_accept(&registration.registration)
	closure := host_transform(registration, callback)
	defer support.closure_destroy(&closure)
	finished := support.task_make(host, proc(host: ^^Host, result: mln_engine.Transform_Result) {
		self := host^
		self.answers += 1
		mln_engine.transformed_destroy(&self.transformed)
		mln_engine.resource_error_destroy(&self.error, support.process_allocator())
		self.transformed = result.value
		self.error = mln_engine.resource_error_clone(result.err, support.process_allocator())
	})
	closure.call(closure.env, .Tile, url, finished)
}

RELEASED :: "the resource transform released the request without an answer"

expect_released :: proc(t: ^testing.T, host: ^Host, loc := #caller_location) {
	testing.expect_value(t, host.answers, 1, loc)
	if testing.expect(t, host.error != nil, loc = loc) {
		testing.expect_value(t, host.error.reason, mln_engine.Reason.Other, loc)
		testing.expect_value(t, host.error.message, RELEASED, loc)
	}
}

// The generated shims refuse the call before its proc sees the request, which
// they end all the same.
@(test)
port__transforms__an_answer_refused_for_reentry_ends_its_request :: proc(t: ^testing.T) {
	testkit.begin(t)
	complete :: proc(request: mln_resource_transform_request) -> mln_status {
		return _export_mln_resource_transform_request_complete(request, nil, nil)
	}
	fail :: proc(request: mln_resource_transform_request) -> mln_status {
		error := sized(mln_resource_transform_error)
		return _export_mln_resource_transform_request_fail(request, &error, nil)
	}
	for end in ([?]proc(request: mln_resource_transform_request) -> mln_status{complete, fail}) {
		host: Host
		defer host_destroy(&host)
		host_ask(&host, "https://a.example/")
		testing.expect_value(t, host.answers, 0)
		{
			forbid_reentry_enter("inside a callback")
			testing.expect_value(t, end(host.request), mln_status.INVALID_STATE)
		}
		expect_released(t, &host)
		// The handle is gone.
		testing.expect_value(t, end(host.request), mln_status.INVALID_STATE)
		testing.expect_value(t, host.answers, 1)
		testing.expect_value(t, host.releases, 1)
	}
}

@(test)
port__transforms__a_malformed_answer_ends_its_request :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		host: Host
		defer host_destroy(&host)
		host_ask(&host, "https://a.example/")
		answer_ := sized(mln_resource_transform_response)
		answer_.header_count = 1
		status_ := _export_mln_resource_transform_request_complete(host.request, &answer_, nil)
		testing.expect_value(t, status_, mln_status.INVALID_ARGUMENT)
		expect_released(t, &host)
	}
	{
		host: Host
		defer host_destroy(&host)
		host_ask(&host, "https://a.example/")
		error := sized(mln_resource_transform_error)
		error.reason = mln_resource_error_reason(9)
		diagnostic_ := sized(mln_diagnostic)
		status_ := _export_mln_resource_transform_request_fail(host.request, &error, &diagnostic_)
		testing.expect_value(t, status_, mln_status.INVALID_ARGUMENT)
		testing.expect_value(
			t,
			string(cstring(&diagnostic_.message[0])),
			"mln_resource_transform_error.reason 9 is out of range",
		)
		expect_released(t, &host)
	}
}

@(test)
port__transforms__a_request_queued_to_a_disposed_queue_fails :: proc(t: ^testing.T) {
	testkit.begin(t)
	host: Host
	defer host_destroy(&host)
	queue_handle := queue_()
	host_ask(&host, "https://a.example/", queue_handle)
	testing.expect_value(t, host.answers, 0)
	tests_dispose(queue_handle)
	testing.expect(t, host.request == NULL, "the transform was called")
	expect_released(t, &host)
}

@(test)
port__transforms__an_answer_carries_the_url_and_headers :: proc(t: ^testing.T) {
	testkit.begin(t)
	host: Host
	defer host_destroy(&host)
	host_ask(&host, "https://a.example/")
	testing.expect_value(t, host.kind, mln_resource_kind.TILE)
	testing.expect_value(t, host.url, "https://a.example/")
	headers := [1]mln_http_header{{name = view("X-Token"), value = view("token")}}
	answer_ := sized(mln_resource_transform_response)
	answer_.url = view("https://b.example/")
	answer_.headers = &headers[0]
	answer_.header_count = len(headers)
	status_ := _export_mln_resource_transform_request_complete(host.request, &answer_, nil)
	testing.expect_value(t, status_, mln_status.OK)
	testing.expect_value(t, host.answers, 1)
	testing.expect(t, host.error == nil)
	testing.expect_value(t, host.transformed.url.? or_else "", "https://b.example/")
	if testing.expect_value(t, len(host.transformed.headers), 1) {
		testing.expect_value(t, host.transformed.headers[0], mln_engine.Http_Headers_Header{"X-Token", "token"})
	}
}

@(test)
port__transforms__a_failure_carries_its_reason_and_retry_time :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		host: Host
		defer host_destroy(&host)
		host_ask(&host, "https://a.example/")
		error := sized(mln_resource_transform_error)
		error.reason = .RATE_LIMIT
		error.fields = {.RETRY_AFTER}
		error.retry_after_unix_ms = 2999
		error.message = view("slow down")
		status_ := _export_mln_resource_transform_request_fail(host.request, &error, nil)
		testing.expect_value(t, status_, mln_status.OK)
		expected := mln_engine.resource_error_with_retry_after(.Rate_Limit, "slow down", mln_engine.Timestamp(2))
		testing.expect(t, mln_engine.resource_error_equal(host.error, expected))
	}
	{
		host: Host
		defer host_destroy(&host)
		host_ask(&host, "https://a.example/")
		error := sized(mln_resource_transform_error)
		error.reason = .SERVER
		error.retry_after_unix_ms = 2999
		status_ := _export_mln_resource_transform_request_fail(host.request, &error, nil)
		testing.expect_value(t, status_, mln_status.OK)
		expected := mln_engine.resource_error_make(.Server, "resource transform failed")
		testing.expect(t, mln_engine.resource_error_equal(host.error, expected))
	}
}

@(test)
port__transforms__a_null_answer_changes_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	host: Host
	defer host_destroy(&host)
	host_ask(&host, "https://a.example/")
	status_ := _export_mln_resource_transform_request_complete(host.request, nil, nil)
	testing.expect_value(t, status_, mln_status.OK)
	testing.expect_value(t, host.answers, 1)
	testing.expect(t, host.error == nil)
	testing.expect_value(t, host.transformed.url, nil)
	testing.expect_value(t, len(host.transformed.headers), 0)

	// Nor does an empty URL, which isn't one to load.
	empty := sized(mln_resource_transform_response)
	value, err := host_response(&empty)
	defer mln_engine.transformed_destroy(&value)
	testing.expect(t, err == nil, "the answer is valid")
	testing.expect_value(t, value.url, nil)
	// A null list of headers that counts one.
	empty.header_count = 1
	_, err = host_response(&empty)
	if testing.expect(t, err != nil) {
		testing.expect_value(t, err.message, "headers must not be null with a nonzero header_count")
	}
}
