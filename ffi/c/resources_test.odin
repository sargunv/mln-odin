#+test
#+private file
package mln_ffi_c

import "core:fmt"
import "core:slice"
import "core:testing"
import mln_engine "mln:engine"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

@(test)
resources__tests__request_handles_reject_the_null_handle :: proc(t: ^testing.T) {
	testkit.begin(t)
	cancelled := false
	answer_ := EMPTY_RESPONSE
	testing.expect_value(t, _export_mln_resource_request_complete(0, &answer_, nil), mln_status.INVALID_ARGUMENT)
	testing.expect_value(t, _export_mln_resource_request_is_cancelled(0, &cancelled, nil), mln_status.INVALID_ARGUMENT)
}

EMPTY_RESPONSE :: mln_resource_response {
	size = size_of(mln_resource_response),
}

// The response that `answer_` responds with, which the caller frees with
// `mln_engine.response_destroy`.
//
// As for `host_answer`.
host_response :: proc(answer_: ^mln_resource_response) -> (value: mln_engine.Response, err: Error) {
	switch given in host_answer(answer_) or_return {
	case Host_Answer_Respond:
		value = mln_engine.Response(given)
	case Host_Answer_Pass_Through:
		panic("the answer passes the request through")
	}
	return value, nil
}

@(test)
resources__tests__a_pass_through_ignores_the_rest_of_the_response :: proc(t: ^testing.T) {
	testkit.begin(t)
	etag := "a\x00b"
	answer_ := EMPTY_RESPONSE
	answer_.status = .PASS_THROUGH
	answer_.fields = transmute(mln_resource_response_fields)max(u32)
	answer_.etag = {
		data = raw_data(etag),
		size = uint(len(etag)),
	}
	value, err := host_answer(&answer_)
	testing.expect(t, err == nil)
	_, passes := value.(Host_Answer_Pass_Through)
	testing.expect(t, passes)
}

@(test)
resources__tests__a_response_carries_what_its_fields_set :: proc(t: ^testing.T) {
	testkit.begin(t)
	body := "tile"
	answer_ := EMPTY_RESPONSE
	answer_.fields = {.MODIFIED}
	answer_.bytes = raw_data(body)
	answer_.byte_count = uint(len(body))
	answer_.modified_unix_ms = 1_700_000_000_999
	answer_.expires_unix_ms = 5
	native, err := host_response(&answer_)
	defer mln_engine.response_destroy(&native)
	testing.expect(t, err == nil, "the answer is valid")
	data := mln_engine.response_data(&native)
	if testing.expect(t, data != nil) {
		testing.expect_value(t, string(data.bytes[:]), body)
	}
	testing.expect_value(t, native.modified, Maybe(mln_engine.Timestamp)(mln_engine.Timestamp(1_700_000_000)))
	testing.expect_value(t, native.caching.expires, nil)
	testing.expect(t, !mln_engine.response_is_error(&native))

	error := EMPTY_RESPONSE
	error.status = .ERROR
	error.error_reason = .RATE_LIMIT
	error.fields = {.RETRY_AFTER}
	error.retry_after_unix_ms = 2000
	failure, failure_err := host_response(&error)
	defer mln_engine.response_destroy(&failure)
	testing.expect(t, failure_err == nil, "the answer is valid")
	expected := mln_engine.resource_error_with_retry_after(
		.Rate_Limit,
		"resource provider failed",
		mln_engine.Timestamp(2),
	)
	given := mln_engine.response_error_ref(&failure)
	if testing.expect(t, given != nil) {
		testing.expect(t, mln_engine.resource_error_equal(given, expected), given.message)
	}
}

@(test)
resources__tests__a_response_carries_its_caching_rules :: proc(t: ^testing.T) {
	testkit.begin(t)
	answer_ := EMPTY_RESPONSE
	answer_.fields = {.EXPIRES}
	answer_.expires_unix_ms = 1_000
	answer_.must_revalidate = true
	answer_.no_store = true
	native, err := host_response(&answer_)
	defer mln_engine.response_destroy(&native)
	testing.expect(t, err == nil, "the answer is valid")
	testing.expect_value(t, native.caching.expires, Maybe(mln_engine.Timestamp)(mln_engine.Timestamp(1)))
	testing.expect(t, native.caching.must_revalidate)
	testing.expect(t, native.no_store)

	unset := EMPTY_RESPONSE
	unset.expires_unix_ms = 1_000
	plain, plain_err := host_response(&unset)
	defer mln_engine.response_destroy(&plain)
	testing.expect(t, plain_err == nil, "the answer is valid")
	testing.expect_value(t, plain.caching.expires, nil)
	testing.expect(t, !plain.caching.must_revalidate)
	testing.expect(t, !plain.no_store)
}

@(test)
resources__tests__a_malformed_response_is_refused_or_fails_its_request :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_refused :: proc(t: ^testing.T, answer_: ^mln_resource_response, loc := #caller_location) {
		native, err := host_response(answer_)
		defer mln_engine.response_destroy(&native)
		if testing.expect(t, err != nil, loc = loc) {
			testing.expect_value(t, error_status(err), mln_status.INVALID_ARGUMENT, loc = loc)
		}
	}
	expect_failure :: proc(t: ^testing.T, answer_: ^mln_resource_response, expected: string, loc := #caller_location) {
		native, err := host_response(answer_)
		defer mln_engine.response_destroy(&native)
		testing.expect(t, err == nil, "the answer is refused", loc = loc)
		given := mln_engine.response_error_ref(&native)
		if testing.expect(t, given != nil, loc = loc) {
			testing.expect_value(t, given.message, expected, loc = loc)
		}
	}
	etag := "a\x00b"
	refused := EMPTY_RESPONSE
	refused.etag = {
		data = raw_data(etag),
		size = uint(len(etag)),
	}
	expect_refused(t, &refused)
	expect_refused(t, nil)
	small := EMPTY_RESPONSE
	small.size = 4
	expect_refused(t, &small)
	unknown := EMPTY_RESPONSE
	unknown.status = mln_resource_response_status(9)
	expect_failure(t, &unknown, "resource provider returned an unknown response status")
	null := EMPTY_RESPONSE
	null.byte_count = 3
	expect_failure(t, &null, "resource provider returned a null byte buffer")
}

// The paths that end a request's handle, and what a provider and its routes
// see.

RELEASED :: "resource request was released without a response"
REENTRY :: "inside a callback"

// A host whose provider keeps each request's handle, and the request that it
// was given. Everything runs on the test's thread.
Host :: struct {
	handle:    mln_resource_request, // NULL: the provider was not called.
	info:      mln_resource_request_info, // Its views and data are the call's alone.
	url:       string, // Owned.
	prior:     string, // Owned: the prior copy's data.
	releases:  int, // of the provider's user data
	cancels:   int,
	source:    ^mln_engine.Provider_File_Source, // Strong.
	request:   mln_engine.Request, // Owned.
	responses: [dynamic]mln_engine.Response, // Owned.
}

host_destroy :: proc(self: ^Host) {
	mln_engine.request_destroy(&self.request)
	support.arc_release(self.source)
	support.destroy_list(&self.responses, mln_engine.response_destroy)
	delete(self.url, support.process_allocator())
	delete(self.prior, support.process_allocator())
	self^ = {}
}

host_provide :: proc "c" (user_data: rawptr, info: ^mln_resource_request_info, handle: mln_resource_request) {
	context = library_context()
	host := (^Host)(user_data)
	host.handle = handle
	host.info = info^
	host.url = fmt.aprint(string(slice.from_ptr((^u8)(info.requested_url.data), int(info.requested_url.size))))
	host.prior = fmt.aprint(string(slice.from_ptr(info.prior_data, int(info.prior_data_size))))
}

host_release :: proc "c" (user_data: rawptr) {
	(^Host)(user_data).releases += 1
}

// Loads `resource`, of which it takes ownership, through a provider of `host`
// on `queue_handle`. `host` must stay at its address until it is destroyed.
host_load :: proc(host: ^Host, resource: mln_engine.Resource, queue_handle: mln_delivery_queue = NULL) {
	resource := resource
	defer mln_engine.resource_destroy(&resource)
	callback, checked, err := registration_make(
		"provider",
		mln_resource_provider_callback(host_provide),
		host,
		host_release,
		queue_handle,
	)
	fmt.assertf(err == nil, "the registration failed")
	registration := shared_registration_create(checked)
	registration_accept(&registration.registration)
	hooks := support.arc_create(mln_engine.Resource_Hooks{}, mln_engine.resource_hooks_destroy)
	provider := host_provider_create(registration, callback, Routes{})
	mln_engine.resource_provider_destroy(mln_engine.resource_hooks_set_provider(hooks, provider))
	network := support.arc_create(mln_engine.network_status_make(), mln_engine.network_status_destroy)
	host.source = mln_engine.provider_file_source_create(mln_engine.online_file_source_create(network), hooks)
	host.responses = make([dynamic]mln_engine.Response)
	responder: mln_engine.Responder
	host.request, responder = mln_engine.request_once(
		support.task_make(
			&host.responses,
			proc(responses: ^^[dynamic]mln_engine.Response, given: mln_engine.Response) {append(responses^, given)},
		),
	)
	mln_engine.file_source_load(&host.source.file_source, &resource, responder)
}

// The one response so far is a failure with `message`.
expect_failed :: proc(t: ^testing.T, host: ^Host, message: string, loc := #caller_location) {
	if !testing.expect_value(t, len(host.responses), 1, loc) {
		return
	}
	given := mln_engine.response_error_ref(&host.responses[0])
	if testing.expect(t, given != nil, loc = loc) {
		testing.expect_value(t, given.reason, mln_engine.Reason.Other, loc)
		testing.expect_value(t, given.message, message, loc)
	}
}

// The generated shim refuses the call before its proc sees the handle, which
// it ends all the same.
@(test)
port__resources__an_answer_refused_for_reentry_ends_its_request :: proc(t: ^testing.T) {
	testkit.begin(t)
	host: Host
	defer host_destroy(&host)
	host_load(&host, mln_engine.resource_style("custom://style"))
	testing.expect(t, host.handle != NULL)
	answer_ := EMPTY_RESPONSE
	{
		forbid_reentry_enter(REENTRY)
		diagnostic_ := sized(mln_diagnostic)
		status_ := _export_mln_resource_request_complete(host.handle, &answer_, &diagnostic_)
		testing.expect_value(t, status_, mln_status.INVALID_STATE)
		testing.expect_value(t, string(cstring(&diagnostic_.message[0])), REENTRY)
	}
	expect_failed(t, &host, RELEASED)
	// The handle is gone.
	status_ := _export_mln_resource_request_complete(host.handle, &answer_, nil)
	testing.expect_value(t, status_, mln_status.INVALID_STATE)
	cancelled := false
	status_ = _export_mln_resource_request_is_cancelled(host.handle, &cancelled, nil)
	testing.expect_value(t, status_, mln_status.INVALID_STATE)
	testing.expect_value(t, len(host.responses), 1)
}

@(test)
port__resources__a_malformed_answer_ends_its_request :: proc(t: ^testing.T) {
	testkit.begin(t)
	host: Host
	defer host_destroy(&host)
	host_load(&host, mln_engine.resource_style("custom://style"))
	status_ := _export_mln_resource_request_complete(host.handle, nil, nil)
	testing.expect_value(t, status_, mln_status.INVALID_ARGUMENT)
	expect_failed(t, &host, RELEASED)
	tests_dispose(host.handle)
	testing.expect_value(t, len(host.responses), 1)
}

@(test)
port__resources__a_disposed_request_fails_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	host: Host
	defer host_destroy(&host)
	host_load(&host, mln_engine.resource_style("custom://style"))
	testing.expect_value(t, len(host.responses), 0)
	tests_dispose(host.handle)
	expect_failed(t, &host, RELEASED)
	tests_dispose(host.handle)
	testing.expect_value(t, len(host.responses), 1)
}

@(test)
port__resources__a_request_queued_to_a_disposed_queue_fails :: proc(t: ^testing.T) {
	testkit.begin(t)
	host: Host
	defer host_destroy(&host)
	queue_handle := queue_()
	host_load(&host, mln_engine.resource_style("custom://style"), queue_handle)
	testing.expect_value(t, len(host.responses), 0)
	tests_dispose(queue_handle)
	testing.expect(t, host.handle == NULL, "the provider was called")
	expect_failed(t, &host, RELEASED)
}

@(test)
port__resources__a_queued_request_reaches_the_provider_in_dispatch :: proc(t: ^testing.T) {
	testkit.begin(t)
	host: Host
	defer host_destroy(&host)
	queue_handle := queue_()
	defer tests_dispose(queue_handle)
	host_load(&host, mln_engine.resource_style("custom://style"), queue_handle)
	testing.expect(t, host.handle == NULL, "the provider was called at once")
	testing.expect_value(t, _export_mln_delivery_queue_dispatch(queue_handle, nil), mln_status.OK)
	testing.expect_value(t, host.url, "custom://style")
	answer_ := EMPTY_RESPONSE
	answer_.status = .NO_CONTENT
	testing.expect_value(t, _export_mln_resource_request_complete(host.handle, &answer_, nil), mln_status.OK)
	if testing.expect_value(t, len(host.responses), 1) {
		testing.expect(t, !mln_engine.response_is_error(&host.responses[0]))
	}
}

@(test)
port__resources__a_provider_learns_of_the_request_and_answers_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	host: Host
	defer host_destroy(&host)
	resource := mln_engine.resource_style("custom://tile")
	resource.kind = .Tile
	resource.loading_method = .Network_Only
	resource.priority = .Low
	resource.usage = .Offline
	resource.storage_policy = .Volatile
	resource.data_range = [2]u64{3, 9}
	resource.prior = mln_engine.Prior {
		modified = mln_engine.Timestamp(max(i64)),
		caching = {expires = mln_engine.Timestamp(-2)},
		withheld = shared_bytes("old"),
		allocator = context.allocator,
	}
	host_load(&host, resource)
	info := host.info
	testing.expect_value(t, info.size, u32(size_of(mln_resource_request_info)))
	testing.expect_value(t, info.fields, mln_resource_request_fields{.RANGE, .PRIOR_MODIFIED, .PRIOR_EXPIRES})
	testing.expect_value(t, host.url, "custom://tile")
	testing.expect_value(t, info.kind, mln_resource_kind.TILE)
	testing.expect_value(t, info.loading_method, mln_resource_loading_method.NETWORK_ONLY)
	testing.expect_value(t, info.priority, mln_resource_priority.LOW)
	testing.expect_value(t, info.usage, mln_resource_usage.OFFLINE)
	testing.expect_value(t, info.storage_policy, mln_resource_storage_policy.VOLATILE)
	testing.expect_value(t, info.range, mln_resource_range{3, 9})
	testing.expect_value(t, info.prior_modified_unix_ms, max(i64))
	testing.expect_value(t, info.prior_expires_unix_ms, -2000)
	testing.expect_value(t, info.prior_etag.size, 0)
	testing.expect_value(t, host.prior, "old")

	body := "new"
	answer_ := EMPTY_RESPONSE
	answer_.bytes = raw_data(body)
	answer_.byte_count = uint(len(body))
	testing.expect_value(t, _export_mln_resource_request_complete(host.handle, &answer_, nil), mln_status.OK)
	if testing.expect_value(t, len(host.responses), 1) {
		data := mln_engine.response_data(&host.responses[0])
		if testing.expect(t, data != nil) {
			testing.expect_value(t, string(data.bytes[:]), body)
		}
	}
	testing.expect_value(
		t,
		_export_mln_resource_request_complete(host.handle, &answer_, nil),
		mln_status.INVALID_STATE,
	)
	testing.expect_value(t, len(host.responses), 1)
}

shared_bytes :: proc(text: string) -> mln_engine.Data {
	return mln_wire.shared_bytes_create(slice.clone_to_dynamic(transmute([]u8)text))
}

// A cancel handler of `host`, which counts its calls and releases.
cancel_handler :: proc(host: ^Host) -> mln_resource_request_cancel_handler {
	return mln_resource_request_cancel_handler {
		size = size_of(mln_resource_request_cancel_handler),
		callback = proc "c" (user_data: rawptr, handle: mln_resource_request) {
			host := (^Host)(user_data)
			host.cancels += 1 if handle == host.handle else 100
		},
		user_data = host,
		release_user_data = host_release,
	}
}

@(test)
port__resources__a_cancel_callback_runs_and_releases_its_data_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	host: Host
	defer host_destroy(&host)
	host_load(&host, mln_engine.resource_style("custom://style"))
	handler := cancel_handler(&host)
	cancelled := true
	status_ := _export_mln_resource_request_set_cancel_callback(host.handle, &handler, &cancelled, nil)
	testing.expect_value(t, status_, mln_status.OK)
	testing.expect(t, !cancelled)
	// A request takes one, and the refused one's data stays the caller's.
	status_ = _export_mln_resource_request_set_cancel_callback(host.handle, &handler, &cancelled, nil)
	testing.expect_value(t, status_, mln_status.INVALID_STATE)
	testing.expect_value(t, host.releases, 0)
	status_ = _export_mln_resource_request_is_cancelled(host.handle, &cancelled, nil)
	testing.expect_value(t, status_, mln_status.OK)
	testing.expect(t, !cancelled)

	mln_engine.request_destroy(&host.request)
	testing.expect_value(t, host.cancels, 1)
	testing.expect_value(t, host.releases, 1)
	status_ = _export_mln_resource_request_is_cancelled(host.handle, &cancelled, nil)
	testing.expect_value(t, status_, mln_status.OK)
	testing.expect(t, cancelled)
	// The request takes no answer once it is cancelled.
	answer_ := EMPTY_RESPONSE
	status_ = _export_mln_resource_request_complete(host.handle, &answer_, nil)
	testing.expect_value(t, status_, mln_status.INVALID_STATE)
	testing.expect_value(t, len(host.responses), 0)
	testing.expect_value(t, host.cancels, 1)
	testing.expect_value(t, host.releases, 1)
}

@(test)
port__resources__an_answered_request_releases_its_cancel_data_without_a_call :: proc(t: ^testing.T) {
	testkit.begin(t)
	host: Host
	defer host_destroy(&host)
	host_load(&host, mln_engine.resource_style("custom://style"))
	handler := cancel_handler(&host)
	cancelled := true
	status_ := _export_mln_resource_request_set_cancel_callback(host.handle, &handler, &cancelled, nil)
	testing.expect_value(t, status_, mln_status.OK)
	answer_ := EMPTY_RESPONSE
	testing.expect_value(t, _export_mln_resource_request_complete(host.handle, &answer_, nil), mln_status.OK)
	testing.expect_value(t, host.cancels, 0)
	testing.expect_value(t, host.releases, 1)
}

@(test)
port__resources__a_cancel_callback_for_a_cancelled_request_stays_with_the_caller :: proc(t: ^testing.T) {
	testkit.begin(t)
	host: Host
	defer host_destroy(&host)
	host_load(&host, mln_engine.resource_style("custom://style"))
	mln_engine.request_destroy(&host.request)
	handler := cancel_handler(&host)
	cancelled := false
	status_ := _export_mln_resource_request_set_cancel_callback(host.handle, &handler, &cancelled, nil)
	testing.expect_value(t, status_, mln_status.OK)
	testing.expect(t, cancelled)
	tests_dispose(host.handle)
	testing.expect_value(t, host.cancels, 0)
	testing.expect_value(t, host.releases, 0)
}

// A route as a caller built against later headers declares it.
Later_Route :: struct {
	using route: mln_resource_route,
	later:       [2]u64,
}

@(test)
port__resources__a_provider_serves_what_its_routes_cover :: proc(t: ^testing.T) {
	testkit.begin(t)
	view :: proc(text: string) -> mln_buffer_view {
		return mln_buffer_view{data = raw_data(text), size = uint(len(text))}
	}
	given := [2]Later_Route {
		{route = {size = size_of(Later_Route), kinds = {.TILE, .PLUGIN}, url_prefix = view("app://")}},
		{route = {size = size_of(Later_Route), url_prefix = view("https://a.example/")}},
	}
	Case :: struct {
		kind:   mln_engine.Kind,
		url:    string,
		serves: bool,
	}
	cases := [?]Case {
		{.Tile, "app://1", true},
		{.Plugin, "app://1", true},
		{.Style, "app://1", false},
		{.Tile, "APP://1", false},
		{.Style, "https://a.example/style.json", true},
		{.Unknown, "https://a.example/", true},
		{.Style, "https://a.example", false},
	}
	routes, err := routes_copy(&given[0], len(given))
	testing.expect(t, err == nil, "the routes are valid")
	provider := host_provider_create(nil, host_provide, routes)
	defer mln_engine.resource_provider_destroy(provider)
	for case_ in cases {
		served := mln_engine.resource_provider_serves(provider, case_.kind, case_.url)
		testing.expectf(t, served == case_.serves, "%v %s: %v", case_.kind, case_.url, served)
	}
	every := host_provider_create(nil, host_provide, Routes{})
	defer mln_engine.resource_provider_destroy(every)
	testing.expect(t, mln_engine.resource_provider_serves(every, .Style, "app://1"))
}

@(test)
port__resources__invalid_routes_are_refused_by_their_index :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect :: proc(
		t: ^testing.T,
		routes: ^mln_resource_route,
		count: uint,
		expected: string,
		loc := #caller_location,
	) {
		copied, err := routes_copy(routes, count)
		defer routes_destroy(&copied)
		if testing.expect(t, err != nil, loc = loc) {
			testing.expect_value(t, error_status(err), mln_status.INVALID_ARGUMENT, loc)
			testing.expect_value(t, err.message, expected, loc)
		}
	}
	expect(t, nil, 1, "routes must not be null with a nonzero route_count")
	prefix := "app://"
	valid := mln_resource_route {
		size = size_of(mln_resource_route),
		url_prefix = {data = raw_data(prefix), size = uint(len(prefix))},
	}
	routes := [2]mln_resource_route{valid, valid}
	routes[1].size -= 1
	expect(t, &routes[0], 2, "route 1 has an invalid size")
	routes[1].size += 2
	expect(t, &routes[0], 2, "route 1 has an invalid size")
	routes[1] = valid
	routes[1].url_prefix.data = nil
	expect(t, &routes[0], 2, "route 1 has an invalid url_prefix")
	routes[1] = valid
	routes[1].kinds = transmute(mln_resource_kind_flags)u32(1 << 9)
	expect(t, &routes[0], 2, "route 1 has unknown kind bits")
}

@(test)
port__resources__a_response_keeps_its_status_and_etag :: proc(t: ^testing.T) {
	testkit.begin(t)
	etag := "\"v1\""
	for status_ in ([?]mln_resource_response_status{.OK, .NO_CONTENT, .NOT_MODIFIED}) {
		answer_ := EMPTY_RESPONSE
		answer_.status = status_
		answer_.etag = {
			data = raw_data(etag),
			size = uint(len(etag)),
		}
		// A C host may store any nonzero byte in a `bool`.
		(^u8)(&answer_.must_revalidate)^ = 2
		native, err := host_response(&answer_)
		defer mln_engine.response_destroy(&native)
		testing.expect(t, err == nil, "the answer is valid")
		testing.expect_value(t, native.etag.? or_else "", etag)
		testing.expect(t, native.caching.must_revalidate)
		data, has_data := native.body.(mln_engine.Response_Body_Data)
		_, no_content := native.body.(mln_engine.Response_Body_No_Content)
		_, not_modified := native.body.(mln_engine.Response_Body_Not_Modified)
		testing.expect_value(t, has_data, status_ == .OK)
		testing.expect_value(t, no_content, status_ == .NO_CONTENT)
		testing.expect_value(t, not_modified, status_ == .NOT_MODIFIED)
		if has_data {
			testing.expect_value(t, len((^mln_wire.Shared_Bytes)(data).bytes), 0)
		}
	}
	answer_ := EMPTY_RESPONSE
	native, err := host_response(&answer_)
	defer mln_engine.response_destroy(&native)
	testing.expect(t, err == nil, "the answer is valid")
	testing.expect_value(t, native.etag, nil)
}

@(test)
port__resources__an_error_keeps_its_reason_and_message :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		given:    mln_resource_error_reason,
		expected: mln_engine.Reason,
	}
	cases := [?]Case {
		{.OTHER, .Other},
		{.NOT_FOUND, .Not_Found},
		{.SERVER, .Server},
		{.CONNECTION, .Connection},
		{.RATE_LIMIT, .Rate_Limit},
		{mln_resource_error_reason(99), .Other},
	}
	message_ := "gone"
	for c_ in cases {
		answer_ := EMPTY_RESPONSE
		answer_.status = .ERROR
		answer_.error_reason = c_.given
		answer_.error_message = {
			data = raw_data(message_),
			size = uint(len(message_)),
		}
		answer_.retry_after_unix_ms = 2000
		native, err := host_response(&answer_)
		defer mln_engine.response_destroy(&native)
		testing.expect(t, err == nil, "the answer is valid")
		given := mln_engine.response_error_ref(&native)
		if testing.expect(t, given != nil) {
			expected := mln_engine.resource_error_make(c_.expected, message_)
			testing.expect(t, mln_engine.resource_error_equal(given, expected), fmt.tprint(c_.given))
		}
	}
	unknown := EMPTY_RESPONSE
	unknown.fields = transmute(mln_resource_response_fields)u32(1 << 31)
	native, err := host_response(&unknown)
	defer mln_engine.response_destroy(&native)
	testing.expect(t, err == nil, "the answer is valid")
	given := mln_engine.response_error_ref(&native)
	if testing.expect(t, given != nil) {
		testing.expect_value(t, given.message, "mln_resource_response.fields contains unknown bits")
	}
}
