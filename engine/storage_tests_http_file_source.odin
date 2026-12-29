#+test
#+private file
package mln_engine

// The HTTP transport against a local HTTP server (httpmock), and over a
// transport of the test's that holds its transfers.
//
// A test of the platform's transport allocates from
// `support.process_allocator()`: the HTTP stack's threads free a request after
// they have answered it, when the test may have ended.

import "base:runtime"
import "core:fmt"
import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "mln:support"
import "mln:support/testkit"
import httpmock "mln:third_party/httpmock"

// The caller releases it.
transport :: proc() -> ^Http_Transport {
	return default_transport(USER_AGENT)
}

// Borrowed: valid while `res` is.
data :: proc(t: ^testing.T, res: ^Response, loc := #caller_location) -> string {
	bytes_ := response_data(res)
	if !testing.expect(t, bytes_ != nil, "data", loc = loc) {
		return ""
	}
	return string(bytes_.bytes[:])
}

// Nil, failing the test, when it can't start; free it with
// `httpmock.mock_server_destroy`.
start_server :: proc(t: ^testing.T, loc := #caller_location) -> ^httpmock.Mock_Server {
	server, err := httpmock.mock_server_start()
	testing.expectf(t, err == nil, "the mock server: %v", err, loc = loc)
	return server
}

// The URL of `path` on `server`, in temp memory.
url :: proc(server: ^httpmock.Mock_Server, path: string) -> string {
	return httpmock.mock_server_url(server, path, context.temp_allocator)
}

// What a response carries: its data, no content, absent tile, or error.
Outcome :: union #no_nil {
	string,
	Outcome_No_Content,
	Outcome_Absent_Tile,
	Outcome_Error,
}

Outcome_No_Content :: struct {}

Outcome_Absent_Tile :: struct {}

Outcome_Error :: struct {
	reason:  Reason,
	message: string,
}

// Loads `resource` through `transport_` with the host's `headers`, and returns
// the response, which the caller owns.
answer_with :: proc(
	t: ^testing.T,
	transport_: ^Http_Transport,
	resource: ^Resource,
	headers: []Http_Headers_Header,
	loc := #caller_location,
) -> Response {
	answered, answer_ := support.channel_make(Response, response_destroy)
	defer support.receiver_destroy(&answer_)
	request, responder := request_once(
		support.task_make(answered, proc(answered: ^support.Sender(Response), response: Response) {
				support.sender_send(answered^, response)
			}, proc(answered: ^support.Sender(Response)) {
				support.sender_destroy(answered)
			}),
	)
	defer request_destroy(&request)
	http_transport_start(
		transport_,
		transfer_request_make(resource_clone(resource), http_headers_clone(headers), responder),
	)
	response, ok := support.receiver_recv(answer_)
	testing.expect(t, ok, "an answer", loc = loc)
	return response
}

// Loads `resource` through `transport_`, and returns the response, which the
// caller owns.
answer_transport :: proc(
	t: ^testing.T,
	transport_: ^Http_Transport,
	resource: ^Resource,
	loc := #caller_location,
) -> Response {
	return answer_with(t, transport_, resource, {}, loc)
}

// Loads `url_` through `transport_`, and returns the response, which the caller
// owns.
load_once :: proc(
	t: ^testing.T,
	transport_: ^Http_Transport,
	kind: Kind,
	url_: string,
	loc := #caller_location,
) -> Response {
	resource := resource_make(kind, url_)
	defer resource_destroy(&resource)
	return answer_transport(t, transport_, &resource, loc)
}

// Loads the style at `url_` through `transport_` with the host's `headers`, and
// returns the response, which the caller owns.
load_with :: proc(
	t: ^testing.T,
	transport_: ^Http_Transport,
	url_: string,
	headers: []Http_Headers_Header,
	loc := #caller_location,
) -> Response {
	resource := resource_make(.Style, url_)
	defer resource_destroy(&resource)
	return answer_with(t, transport_, &resource, headers, loc)
}

@(test)
storage__tests__http_file_source__a_status_becomes_data_no_content_or_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_HTTP_TRANSPORT, "an HTTP transport") {
		return
	}
	context.allocator = support.process_allocator()
	Case :: struct {
		status:   int,
		kind:     Kind,
		body:     string,
		expected: Outcome,
	}
	cases := []Case {
		{200, .Unknown, "Hello World!", "Hello World!"},
		{200, .Unknown, "", ""},
		{204, .Unknown, "", Outcome_No_Content{}},
		{404, .Tile, "", Outcome_Absent_Tile{}},
		{404, .Unknown, "", Outcome_Error{.Not_Found, "HTTP status code 404"}},
		{500, .Unknown, "Server Error!", Outcome_Error{.Server, "HTTP status code 500"}},
	}
	for c in cases {
		server := start_server(t)
		if server == nil {
			return
		}
		defer httpmock.mock_server_destroy(server)
		httpmock.mock_server_mock(server, {method = "GET", path = "/test"}, {status = c.status, body = c.body})

		transport_ := transport()
		defer http_transport_release(transport_)
		resource := resource_make(c.kind, url(server, "/test"))
		defer resource_destroy(&resource)
		res := answer_transport(t, transport_, &resource)
		defer response_destroy(&res)
		outcome: Outcome
		switch body in res.body {
		case Response_Body_Data:
			outcome = string(body.bytes[:])
		case Response_Body_No_Content:
			outcome = Outcome_No_Content{}
		case Response_Body_Absent_Tile:
			outcome = Outcome_Absent_Tile{}
		case Resource_Error:
			outcome = Outcome_Error{body.reason, body.message}
		case Response_Body_Not_Modified:
			testing.expectf(t, false, "%d: unexpected NotModified: %v", c.status, res)
			continue
		}
		testing.expectf(t, outcome == c.expected, "%d %v: %v, not %v", c.status, c.kind, outcome, c.expected)
		expires, ok := res.caching.expires.?
		if response_is_error(&res) {
			testing.expectf(t, !ok, "an error has no caching rules: %d", c.status)
		} else {
			// Without caching headers, a response is stale at once.
			testing.expectf(t, ok && expires <= now(), "%d", c.status)
			testing.expectf(t, !res.caching.must_revalidate && res.modified == nil && res.etag == nil, "%d", c.status)
		}
	}
}

// Keeps the transfers it starts, for the test to finish. Always behind an Arc.
Held :: struct {
	using arc:      support.Arc,
	http_transport: Http_Transport,
	mutex:          sync.Mutex,
	requests:       [dynamic]Transfer_Request, // guarded by mutex. Owned.
}

@(rodata)
held_vtable := Http_Transport_VTable {
	start = held_start,
}

// A strong reference; release it with `support.arc_release`.
held_create :: proc() -> ^Held {
	self := support.arc_create(Held{requests = make([dynamic]Transfer_Request)}, held_destroy)
	self.http_transport = {
		owner  = &self.arc,
		vtable = &held_vtable,
	}
	return self
}

// For the last `support.arc_release`: destroys the transfers it still has.
held_destroy :: proc(self: ^Held) {
	support.destroy_list(&self.requests, transfer_request_destroy)
}

// `Http_Transport_VTable.start` of a `Held`. Takes ownership of `request`.
held_start :: proc(http_transport: ^Http_Transport, request: Transfer_Request) {
	self := container_of(http_transport, Held, "http_transport")
	sync.mutex_lock(&self.mutex)
	defer sync.mutex_unlock(&self.mutex)
	append(&self.requests, request)
}

// A request dropped while its transfer is in flight is never answered;
// the transport goes on answering others.
@(test)
storage__tests__http_file_source__a_dropped_request_is_not_answered :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_HTTP_TRANSPORT, "an HTTP transport") {
		return
	}
	// A request's name, and the answer it got.
	Answered :: struct {
		url:      string,
		response: Response, // Owned.
	}
	// What a request's callback captures.
	Named :: struct {
		name:     string,
		answered: support.Sender(Answered), // Owned.
	}
	callback :: proc(name: string, answered: support.Sender(Answered)) -> Callback {
		return support.closure_create(Named{name, answered}, proc(env: rawptr, response: Response) {
			named := (^Named)(env)
			support.sender_send(named.answered, Answered{named.name, response})
		}, proc(env: ^Named) {
			support.sender_destroy(&env.answered)
		})
	}

	held := held_create()
	defer support.arc_release(held)
	resource := resource_make(.Unknown, "http://example.invalid/test")
	answered, answers := support.channel_make(Answered, proc(item: ^Answered) {
		response_destroy(&item.response)
	})
	defer support.receiver_destroy(&answers)
	dropped_transfer, dropped := transfer_request_answered(
		resource_clone(&resource),
		callback("dropped", support.sender_clone(answered)),
	)
	kept_transfer, _kept := transfer_request_answered(resource, callback("kept", answered))
	defer request_destroy(&_kept)
	http_transport_start(&held.http_transport, dropped_transfer)
	http_transport_start(&held.http_transport, kept_transfer)
	request_destroy(&dropped)

	// `transfer_request_finish` sends to the callback on this thread, so every
	// answer is in once the transfers have finished.
	sync.mutex_lock(&held.mutex)
	transfers := held.requests
	held.requests = make([dynamic]Transfer_Request)
	sync.mutex_unlock(&held.mutex)
	defer delete(transfers)
	testing.expect_value(t, len(transfers), 2)
	for transfer in transfers {
		body := make([dynamic]u8)
		append(&body, "Hello World!")
		transfer_request_finish(
			transfer,
			{value = {status = 200, body = {value = body}, stale = false, allocator = context.allocator}},
		)
	}
	count := 0
	for {
		item, ok, _ := support.receiver_try_recv(answers)
		if !ok {
			break
		}
		defer response_destroy(&item.response)
		count += 1
		testing.expect_value(t, item.url, "kept")
		testing.expect_value(t, data(t, &item.response), "Hello World!")
	}
	testing.expect_value(t, count, 1)
}

@(test)
storage__tests__http_file_source__a_range_request_returns_its_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_HTTP_TRANSPORT, "an HTTP transport") {
		return
	}
	context.allocator = support.process_allocator()
	server := start_server(t)
	if server == nil {
		return
	}
	defer httpmock.mock_server_destroy(server)
	httpmock.mock_server_mock(
		server,
		{method = "GET", path = "/test", headers = {{"Range", "bytes=3-8"}}},
		{status = 206, headers = {{"Content-Range", "bytes 3-8/12"}}, body = "lo Wor"},
	)
	resource := resource_make(.Unknown, url(server, "/test"))
	defer resource_destroy(&resource)
	resource.data_range = [2]u64{3, 8}

	transport_ := transport()
	defer http_transport_release(transport_)
	res := answer_transport(t, transport_, &resource)
	defer response_destroy(&res)
	testing.expect_value(t, res.total_size, 12)
	testing.expect(t, response_error_ref(&res) == nil)
	testing.expect_value(t, data(t, &res), "lo Wor")
}

// A server that answers one connection with bytes of its own, on a thread of
// the test's.
Raw_Server :: struct {
	listener: net.TCP_Socket, // Owned.
	endpoint: net.Endpoint,
	thread:   ^thread.Thread, // Owned.
	// The request's head as it was received. Read once the thread has ended.
	head:     [dynamic]u8, // Owned.
	received: sync.Sema, // posted once the head was received, or failed to be
	respond:  sync.Sema, // posted by a test whose server waits to answer
	failed:   string, // what went wrong on the thread, or ""
}

// Starts `serve`, which gets the connection once it has sent its request's
// head, or no connection when `self.failed` is set. `self` must not move.
raw_server_start :: proc(
	t: ^testing.T,
	self: ^Raw_Server,
	serve: proc(self: ^Raw_Server),
	loc := #caller_location,
) -> bool {
	listener, err := net.listen_tcp({net.IP4_Loopback, 0})
	if !testing.expectf(t, err == nil, "%v", err, loc = loc) {
		return false
	}
	endpoint, endpoint_err := net.bound_endpoint(listener)
	if !testing.expectf(t, endpoint_err == nil, "%v", endpoint_err, loc = loc) {
		net.close(listener)
		return false
	}
	self.listener = listener
	self.endpoint = endpoint
	self.head = make([dynamic]u8)
	thread_context: runtime.Context = context
	self.thread = thread.create_and_start_with_poly_data(self, serve, thread_context)
	return true
}

// Accepts the connection and reads the request's head; `ok` is false when
// either fails, and `self.failed` says why.
raw_server_accept :: proc(self: ^Raw_Server) -> (stream: net.TCP_Socket, ok: bool) {
	defer sync.sema_post(&self.received)
	client, _, accept_err := net.accept_tcp(self.listener)
	if accept_err != nil {
		self.failed = "no connection came"
		return 0, false
	}
	buffer: [1024]u8
	for !strings.has_suffix(string(self.head[:]), "\r\n\r\n") {
		read, recv_err := net.recv_tcp(client, buffer[:])
		if recv_err != nil || read == 0 {
			self.failed = "the request ended early"
			net.close(client)
			return 0, false
		}
		append(&self.head, ..buffer[:read])
	}
	return client, true
}

// Waits for the client to drop the connection.
read_to_end :: proc(stream: net.TCP_Socket) {
	buffer: [1024]u8
	for {
		read, err := net.recv_tcp(stream, buffer[:])
		if err != nil || read == 0 {
			return
		}
	}
}

// Waits for the thread to end, fails the test with what went wrong on it, and
// frees the server, but for `head`.
raw_server_join :: proc(t: ^testing.T, self: ^Raw_Server, loc := #caller_location) {
	thread.destroy(self.thread)
	self.thread = nil
	net.close(self.listener)
	testing.expectf(t, self.failed == "", "%s", self.failed, loc = loc)
}

// A server that ignores `Range` and answers 200 fails as soon as its
// headers arrive, without waiting for (or reading) the body.
@(test)
storage__tests__http_file_source__a_200_to_a_range_request_fails_before_reading_the_body :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_HTTP_TRANSPORT, "an HTTP transport") {
		return
	}
	context.allocator = support.process_allocator()
	server: Raw_Server
	started := raw_server_start(
	t,
	&server,
	proc(self: ^Raw_Server) {
		stream, ok := raw_server_accept(self)
		if !ok {
			return
		}
		defer net.close(stream)
		// Promise a 1 TiB body and send only a 2 KiB opening chunk (enough for
		// NSURLSession's MIME sniffer to deliver `didReceiveResponse:`): a
		// transport that waits for the body before checking the status hangs
		// until timeout or OOMs.
		head_and_prefix := make([dynamic]u8)
		defer delete(head_and_prefix)
		append(
			&head_and_prefix,
			"HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: 1099511627776\r\n\r\n",
		)
		resize(&head_and_prefix, len(head_and_prefix) + 2048)
		if _, err := net.send_tcp(stream, head_and_prefix[:]); err != nil {
			self.failed = "the answer could not be sent"
			return
		}
		// Wait for the client to drop the connection rather than sending the body.
		read_to_end(stream)
	},
	)
	if !started {
		return
	}
	defer delete(server.head)

	transport_ := transport()
	defer http_transport_release(transport_)
	resource := resource_make(
		.Unknown,
		fmt.tprintf("http://%s/archive.pmtiles", net.endpoint_to_string(server.endpoint, context.temp_allocator)),
	)
	defer resource_destroy(&resource)
	resource.data_range = [2]u64{3, 8}

	res := answer_transport(t, transport_, &resource)
	defer response_destroy(&res)
	error := response_error_ref(&res)
	if testing.expect(t, error != nil, "error") {
		testing.expectf(t, error.reason == .Other, "%v", error^)
		testing.expectf(t, strings.contains(error.message, "Range"), "%s", error.message)
	}
	testing.expect(t, response_data(&res) == nil)
	testing.expect_value(t, res.caching.expires, nil)
	// The connection closed without dropping the transport.
	raw_server_join(t, &server)
	head := support.to_ascii_lowercase(string(server.head[:]), context.temp_allocator)
	testing.expectf(t, strings.contains(head, "\r\nrange: bytes=3-8\r\n"), "%s", head)
}

@(test)
storage__tests__http_file_source__a_response_takes_its_validators_and_expiry_from_its_headers :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_HTTP_TRANSPORT, "an HTTP transport") {
		return
	}
	context.allocator = support.process_allocator()
	server := start_server(t)
	if server == nil {
		return
	}
	defer httpmock.mock_server_destroy(server)
	httpmock.mock_server_mock(
		server,
		{method = "GET", path = "/test"},
		{
			status = 200,
			headers = {
				{"Last-Modified", rfc1123(Timestamp(1_420_794_326), context.temp_allocator)},
				{"Expires", rfc1123(Timestamp(2_000_000_000), context.temp_allocator)},
				{"ETag", "foo"},
			},
			body = "Hello World!",
		},
	)

	transport_ := transport()
	defer http_transport_release(transport_)
	res := load_once(t, transport_, .Unknown, url(server, "/test"))
	defer response_destroy(&res)
	testing.expect(t, response_error_ref(&res) == nil)
	testing.expect_value(t, data(t, &res), "Hello World!")
	expires, ok := res.caching.expires.?
	testing.expect(t, ok, "expires")
	testing.expect(t, abs(i64(expires) - 2_000_000_000) < 2, "expires at the Expires date")
	testing.expect_value(t, res.modified, Timestamp(1_420_794_326))
	testing.expect_value(t, res.etag, "foo")
}

TOKEN_HEADER :: "X-Test-Token"
TOKEN_VALUE :: "secret-token"

@(rodata)
token := [?]Http_Headers_Header{{TOKEN_HEADER, TOKEN_VALUE}}

@(test)
storage__tests__http_file_source__a_request_sends_the_hosts_headers :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_HTTP_TRANSPORT, "an HTTP transport") {
		return
	}
	context.allocator = support.process_allocator()
	server := start_server(t)
	if server == nil {
		return
	}
	defer httpmock.mock_server_destroy(server)
	with_token := httpmock.mock_server_mock(
		server,
		{method = "GET", path = "/with-token.json", headers = {{TOKEN_HEADER, TOKEN_VALUE}}},
		{status = 200, body = "with token"},
	)
	without := httpmock.mock_server_mock(
		server,
		{method = "GET", path = "/without.json", headers_missing = {TOKEN_HEADER}},
		{status = 200, body = "without"},
	)
	transport_ := transport()
	defer http_transport_release(transport_)

	{
		res := load_with(t, transport_, url(server, "/with-token.json"), token[:])
		defer response_destroy(&res)
		testing.expect(t, !response_is_error(&res))
		testing.expect_value(t, data(t, &res), "with token")
	}

	res := load_once(t, transport_, .Style, url(server, "/without.json"))
	defer response_destroy(&res)
	testing.expect(t, !response_is_error(&res))
	testing.expect_value(t, data(t, &res), "without")
	httpmock.mock_assert_calls(t, with_token, 1)
	httpmock.mock_assert_calls(t, without, 1)
}

@(test)
storage__tests__http_file_source__a_redirect_keeps_headers_only_within_the_origin :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_HTTP_TRANSPORT, "an HTTP transport") {
		return
	}
	context.allocator = support.process_allocator()
	other := start_server(t)
	if other == nil {
		return
	}
	defer httpmock.mock_server_destroy(other)
	elsewhere := httpmock.mock_server_mock(
		other,
		{method = "GET", path = "/elsewhere.json", headers_missing = {TOKEN_HEADER}},
		{status = 200, body = "elsewhere"},
	)
	server := start_server(t)
	if server == nil {
		return
	}
	defer httpmock.mock_server_destroy(server)
	httpmock.mock_server_mock(
		server,
		{method = "GET", path = "/same-origin.json", headers = {{TOKEN_HEADER, TOKEN_VALUE}}},
		{status = 302, headers = {{"Location", "/redirected.json"}}},
	)
	redirected := httpmock.mock_server_mock(
		server,
		{method = "GET", path = "/redirected.json", headers = {{TOKEN_HEADER, TOKEN_VALUE}}},
		{status = 200, body = "redirected"},
	)
	httpmock.mock_server_mock(
		server,
		{method = "GET", path = "/cross-origin.json", headers = {{TOKEN_HEADER, TOKEN_VALUE}}},
		{status = 302, headers = {{"Location", url(other, "/elsewhere.json")}}},
	)
	transport_ := transport()
	defer http_transport_release(transport_)

	{
		res := load_with(t, transport_, url(server, "/same-origin.json"), token[:])
		defer response_destroy(&res)
		testing.expect(t, !response_is_error(&res))
		testing.expect_value(t, data(t, &res), "redirected")
		httpmock.mock_assert_calls(t, redirected, 1)
	}

	res := load_with(t, transport_, url(server, "/cross-origin.json"), token[:])
	defer response_destroy(&res)
	testing.expect(t, !response_is_error(&res))
	testing.expect_value(t, data(t, &res), "elsewhere")
	httpmock.mock_assert_calls(t, elsewhere, 1)
}

MLT_ACCEPT :: "application/vnd.maplibre-tile, */*;q=0.1"

mlt_tile :: proc(url_: string) -> Resource {
	return resource_tile(url_, 1.0, 0, 0, 0, tile_addressing_from_scheme(.Xyz), .Mlt, .All)
}

@(test)
storage__tests__http_file_source__a_tile_accepts_its_format_past_a_redirect_that_drops_the_hosts_headers :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_HTTP_TRANSPORT, "an HTTP transport") {
		return
	}
	context.allocator = support.process_allocator()
	other := start_server(t)
	if other == nil {
		return
	}
	defer httpmock.mock_server_destroy(other)
	elsewhere := httpmock.mock_server_mock(
		other,
		{
			method = "GET",
			path = "/elsewhere.mlt",
			headers = {{"Accept", MLT_ACCEPT}},
			headers_missing = {TOKEN_HEADER},
		},
		{status = 200, body = "elsewhere"},
	)
	server := start_server(t)
	if server == nil {
		return
	}
	defer httpmock.mock_server_destroy(server)
	httpmock.mock_server_mock(
		server,
		{method = "GET", path = "/tile.mlt", headers = {{"Accept", MLT_ACCEPT}, {TOKEN_HEADER, TOKEN_VALUE}}},
		{status = 302, headers = {{"Location", url(other, "/elsewhere.mlt")}}},
	)
	transport_ := transport()
	defer http_transport_release(transport_)
	resource := mlt_tile(url(server, "/tile.mlt"))
	defer resource_destroy(&resource)
	res := answer_with(t, transport_, &resource, token[:])
	defer response_destroy(&res)
	testing.expect(t, !response_is_error(&res))
	testing.expect_value(t, data(t, &res), "elsewhere")
	httpmock.mock_assert_calls(t, elsewhere, 1)
}

@(test)
storage__tests__http_file_source__a_hosts_accept_replaces_a_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_HTTP_TRANSPORT, "an HTTP transport") {
		return
	}
	context.allocator = support.process_allocator()
	server := start_server(t)
	if server == nil {
		return
	}
	defer httpmock.mock_server_destroy(server)
	custom := httpmock.mock_server_mock(
		server,
		{method = "GET", path = "/tile.mlt", headers = {{"Accept", "application/x-custom"}}},
		{status = 200, body = "custom"},
	)
	accept := []Http_Headers_Header{{"Accept", "application/x-custom"}}
	transport_ := transport()
	defer http_transport_release(transport_)
	resource := mlt_tile(url(server, "/tile.mlt"))
	defer resource_destroy(&resource)
	res := answer_with(t, transport_, &resource, accept)
	defer response_destroy(&res)
	testing.expect(t, !response_is_error(&res))
	testing.expect_value(t, data(t, &res), "custom")
	httpmock.mock_assert_calls(t, custom, 1)
}

@(test)
storage__tests__http_file_source__a_hosts_accept_is_not_leaked_across_a_cross_origin_redirect :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_HTTP_TRANSPORT, "an HTTP transport") {
		return
	}
	context.allocator = support.process_allocator()
	other := start_server(t)
	if other == nil {
		return
	}
	defer httpmock.mock_server_destroy(other)
	tile_elsewhere := httpmock.mock_server_mock(
		other,
		{method = "GET", path = "/elsewhere.mlt", headers = {{"Accept", MLT_ACCEPT}}},
		{status = 200, body = "tile-elsewhere"},
	)
	leaked_style := httpmock.mock_server_mock(
		other,
		{method = "GET", path = "/elsewhere.json", headers = {{"Accept", "application/x-secret"}}},
		{status = 500, body = "leaked"},
	)
	style_elsewhere := httpmock.mock_server_mock(
		other,
		{method = "GET", path = "/elsewhere.json"},
		{status = 200, body = "style-elsewhere"},
	)
	server := start_server(t)
	if server == nil {
		return
	}
	defer httpmock.mock_server_destroy(server)
	httpmock.mock_server_mock(
		server,
		{method = "GET", path = "/tile.mlt", headers = {{"Accept", "application/x-secret"}}},
		{status = 302, headers = {{"Location", url(other, "/elsewhere.mlt")}}},
	)
	httpmock.mock_server_mock(
		server,
		{method = "GET", path = "/style.json", headers = {{"Accept", "application/x-secret"}}},
		{status = 302, headers = {{"Location", url(other, "/elsewhere.json")}}},
	)

	transport_ := transport()
	defer http_transport_release(transport_)
	custom_accept := []Http_Headers_Header{{"Accept", "application/x-secret"}}

	{
		resource := mlt_tile(url(server, "/tile.mlt"))
		defer resource_destroy(&resource)
		res := answer_with(t, transport_, &resource, custom_accept)
		defer response_destroy(&res)
		testing.expect(t, !response_is_error(&res))
		testing.expect_value(t, data(t, &res), "tile-elsewhere")
		httpmock.mock_assert_calls(t, tile_elsewhere, 1)
	}

	res := load_with(t, transport_, url(server, "/style.json"), custom_accept)
	defer response_destroy(&res)
	testing.expect(t, !response_is_error(&res))
	testing.expect_value(t, data(t, &res), "style-elsewhere")
	httpmock.mock_assert_calls(t, leaked_style, 0)
	httpmock.mock_assert_calls(t, style_elsewhere, 1)
}

// The platform's transport hands the builder the response's `Content-Type`,
// which it warns of on the thread the transfer ends on.
@(test)
storage__tests__http_file_source__a_tile_served_as_the_other_vector_format_warns_over_the_default_transport :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_HTTP_TRANSPORT, "an HTTP transport") {
		return
	}
	context.allocator = support.process_allocator()
	// What the watch captures.
	Captures :: struct {
		url:    string, // Owned.
		warned: support.Sender(struct {}), // Owned.
	}
	server := start_server(t)
	if server == nil {
		return
	}
	defer httpmock.mock_server_destroy(server)
	httpmock.mock_server_mock(
		server,
		{method = "GET", path = "/tile.mlt"},
		{status = 200, headers = {{"Content-Type", "application/x-protobuf"}}, body = "tile"},
	)
	url_ := url(server, "/tile.mlt")
	warned, warnings := support.channel_make(struct {})
	defer support.receiver_destroy(&warnings)
	_unwatch := watch(
		support.closure_create(Captures{strings.clone(url_), warned}, proc(env: rawptr, message: string) {
				captures := (^Captures)(env)
				if strings.contains(message, "content type isn't the tileset's tile format") &&
				   strings.contains(message, captures.url) {
					support.sender_send(captures.warned)
				}
			}, proc(captures: ^Captures) {
				delete(captures.url, support.process_allocator())
				support.sender_destroy(&captures.warned)
			}),
	)
	defer unwatch_destroy(&_unwatch)

	transport_ := transport()
	defer http_transport_release(transport_)
	resource := mlt_tile(url_)
	defer resource_destroy(&resource)
	res := answer_transport(t, transport_, &resource)
	defer response_destroy(&res)
	testing.expect(t, !response_is_error(&res))
	// The warning comes before the answer.
	count := 0
	for {
		if _, ok, _ := support.receiver_try_recv(warnings); !ok {
			break
		}
		count += 1
	}
	testing.expect_value(t, count, 1)
}

@(test)
storage__tests__http_file_source__user_agent_defaults_follow_redirects_and_the_hosts_stay_same_origin :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_HTTP_TRANSPORT, "an HTTP transport") {
		return
	}
	context.allocator = support.process_allocator()
	other := start_server(t)
	if other == nil {
		return
	}
	defer httpmock.mock_server_destroy(other)
	elsewhere := httpmock.mock_server_mock(
		other,
		{method = "GET", path = "/elsewhere.json", headers = {{"User-Agent", "RuntimeApp/1.0"}}},
		{status = 200, body = "elsewhere"},
	)
	server := start_server(t)
	if server == nil {
		return
	}
	defer httpmock.mock_server_destroy(server)
	direct := httpmock.mock_server_mock(
		server,
		{method = "GET", path = "/default.json", headers = {{"User-Agent", "RuntimeApp/1.0"}}},
		{status = 200, body = "default"},
	)
	httpmock.mock_server_mock(
		server,
		{method = "GET", path = "/same-origin.json", headers = {{"User-Agent", "OverrideApp/2.0"}}},
		{status = 302, headers = {{"Location", "/redirected.json"}}},
	)
	redirected := httpmock.mock_server_mock(
		server,
		{method = "GET", path = "/redirected.json", headers = {{"User-Agent", "OverrideApp/2.0"}}},
		{status = 200, body = "redirected"},
	)
	httpmock.mock_server_mock(
		server,
		{method = "GET", path = "/cross-origin.json", headers = {{"User-Agent", "OverrideApp/2.0"}}},
		{status = 302, headers = {{"Location", url(other, "/elsewhere.json")}}},
	)

	transport_ := default_transport("RuntimeApp/1.0")
	defer http_transport_release(transport_)
	{
		res := load_once(t, transport_, .Style, url(server, "/default.json"))
		defer response_destroy(&res)
		testing.expect(t, !response_is_error(&res))
		testing.expect_value(t, data(t, &res), "default")
		httpmock.mock_assert_calls(t, direct, 1)
	}

	user_agent := []Http_Headers_Header{{"User-Agent", "OverrideApp/2.0"}}
	{
		res := load_with(t, transport_, url(server, "/same-origin.json"), user_agent)
		defer response_destroy(&res)
		testing.expect(t, !response_is_error(&res))
		testing.expect_value(t, data(t, &res), "redirected")
		httpmock.mock_assert_calls(t, redirected, 1)
	}

	res := load_with(t, transport_, url(server, "/cross-origin.json"), user_agent)
	defer response_destroy(&res)
	testing.expect(t, !response_is_error(&res))
	testing.expect_value(t, data(t, &res), "elsewhere")
	httpmock.mock_assert_calls(t, elsewhere, 1)
}

@(test)
storage__tests__http_file_source__origins_compare_scheme_host_and_effective_port :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, same_origin("https://EXAMPLE.test/a", "https://example.test:443/b"))
	testing.expect(t, same_origin("http://example.test?a", "http://user@example.test:80#b"))
	testing.expect(t, same_origin("http://[::1]:8080/a", "http://[::1]:8080/b"))
	testing.expect(t, !same_origin("http://example.test/a", "https://example.test/b"))
	testing.expect(t, !same_origin("https://example.test/a", "https://other.test/b"))
	testing.expect(t, !same_origin("https://example.test:444/a", "https://example.test/b"))
	testing.expect(t, !same_origin("http://[::1]:8080/a", "http://[::1]:8081/b"))
	testing.expect(t, !same_origin("file:///a", "file:///a"))
	testing.expect(t, !same_origin("http:///a", "http:///a"))
}

// A 503 is a server error that waits for its `Retry-After`, and a 408 a
// connection error, which the online file source retries.
@(test)
storage__tests__http_file_source__unavailable_and_request_timeout_are_retried :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_HTTP_TRANSPORT, "an HTTP transport") {
		return
	}
	context.allocator = support.process_allocator()
	server := start_server(t)
	if server == nil {
		return
	}
	defer httpmock.mock_server_destroy(server)
	httpmock.mock_server_mock(
		server,
		{method = "GET", path = "/unavailable"},
		{status = 503, headers = {{"Retry-After", "120"}}},
	)
	httpmock.mock_server_mock(server, {method = "GET", path = "/timeout"}, {status = 408})
	transport_ := transport()
	defer http_transport_release(transport_)

	{
		res := load_once(t, transport_, .Tile, url(server, "/unavailable"))
		defer response_destroy(&res)
		error := response_error_ref(&res)
		if !testing.expect(t, error != nil, "error") {
			return
		}
		testing.expect_value(t, error.reason, Reason.Server)
		at, ok := error.retry_after.?
		testing.expect(t, ok, "retry after")
		retry_after := i64(at) - i64(now())
		testing.expectf(t, 118 <= retry_after && retry_after <= 120, "%d", retry_after)
	}

	res := load_once(t, transport_, .Tile, url(server, "/timeout"))
	defer response_destroy(&res)
	error := response_error_ref(&res)
	if !testing.expect(t, error != nil, "error") {
		return
	}
	testing.expect_value(t, error.reason, Reason.Connection)
}

// A request with a prior copy asks the server whether it changed: by its
// `ETag` if it has one, else by its modification date.
@(test)
storage__tests__http_file_source__a_request_with_a_prior_copy_is_conditional :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_HTTP_TRANSPORT, "an HTTP transport") {
		return
	}
	context.allocator = support.process_allocator()
	modified := Timestamp(1_420_070_400)
	server := start_server(t)
	if server == nil {
		return
	}
	defer httpmock.mock_server_destroy(server)
	by_etag := httpmock.mock_server_mock(
		server,
		{
			method = "GET",
			path = "/etag",
			headers = {{"If-None-Match", `"v1"`}},
			headers_missing = {"If-Modified-Since"},
		},
		{status = 304},
	)
	by_date := httpmock.mock_server_mock(
		server,
		{
			method = "GET",
			path = "/modified",
			headers = {{"If-Modified-Since", rfc1123(modified, context.temp_allocator)}},
			headers_missing = {"If-None-Match"},
		},
		{status = 304},
	)
	transport_ := transport()
	defer http_transport_release(transport_)

	{
		resource := resource_make(.Unknown, url(server, "/etag"))
		defer resource_destroy(&resource)
		resource.prior = Prior {
			etag      = strings.clone(`"v1"`),
			modified  = modified,
			allocator = context.allocator,
		}
		res := answer_transport(t, transport_, &resource)
		defer response_destroy(&res)
		testing.expect(t, !response_is_error(&res))
		testing.expect(t, response_is_not_modified(&res))
		httpmock.mock_assert_calls(t, by_etag, 1)
	}

	resource := resource_make(.Unknown, url(server, "/modified"))
	defer resource_destroy(&resource)
	resource.prior = Prior {
		modified = modified,
	}
	res := answer_transport(t, transport_, &resource)
	defer response_destroy(&res)
	testing.expect(t, !response_is_error(&res))
	testing.expect(t, response_is_not_modified(&res))
	httpmock.mock_assert_calls(t, by_date, 1)
}

// A refused connection is a connection error, which the online file
// source retries with a backoff.
@(test)
storage__tests__http_file_source__a_refused_connection_is_a_connection_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_HTTP_TRANSPORT, "an HTTP transport") {
		return
	}
	context.allocator = support.process_allocator()
	// Port 1 is reserved, and nothing listens on it: a freed ephemeral
	// port could be taken by another test's server before the dial.
	transport_ := transport()
	defer http_transport_release(transport_)
	res := load_once(t, transport_, .Unknown, "http://127.0.0.1:1/test")
	defer response_destroy(&res)
	error := response_error_ref(&res)
	if testing.expect(t, error != nil, "error") {
		testing.expect_value(t, error.reason, Reason.Connection)
	}
	testing.expect(t, response_data(&res) == nil)
}

// Starts loading a style from `server` through `transport_`. The caller owns
// both: `answers` is disconnected once the request's callback was released.
start_raw :: proc(
	transport_: ^Http_Transport,
	server: ^Raw_Server,
) -> (
	request: Request,
	answers: support.Receiver(Response),
) {
	answered: support.Sender(Response)
	answered, answers = support.channel_make(Response, response_destroy)
	transfer: Transfer_Request
	address := net.endpoint_to_string(server.endpoint, context.temp_allocator)
	transfer, request = transfer_request_answered(
		resource_make(.Style, fmt.tprintf("http://%s/style.json", address)),
		support.closure_create(answered, proc(env: rawptr, response: Response) {
				support.sender_send((^support.Sender(Response))(env)^, response)
			}, support.sender_destroy),
	)
	http_transport_start(transport_, transfer)
	return request, answers
}

// Dropping a request cancels its transfer on the platform's transport: the
// connection closes, so that the server can't send the body, and no answer
// comes.
@(test)
port__storage__tests__http_file_source__a_dropped_request_closes_its_connection :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_HTTP_TRANSPORT, "an HTTP transport") {
		return
	}
	context.allocator = support.process_allocator()
	server: Raw_Server
	started := raw_server_start(
	t,
	&server,
	proc(self: ^Raw_Server) {
		stream, ok := raw_server_accept(self)
		if !ok {
			return
		}
		defer net.close(stream)
		sync.sema_wait(&self.respond)
		// More than the sockets hold: a transfer that goes on takes it all.
		piece := make([]u8, 1 << 20)
		defer delete(piece)
		head := "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 1099511627776\r\n\r\n"
		copy(piece, head)
		for _ in 0 ..< 64 {
			if _, err := net.send_tcp(stream, piece); err != nil {
				return
			}
		}
		self.failed = "the transfer went on"
	},
	)
	if !started {
		return
	}
	defer delete(server.head)
	transport_ := transport()
	defer http_transport_release(transport_)
	request, answers := start_raw(transport_, &server)
	defer support.receiver_destroy(&answers)
	sync.sema_wait(&server.received)
	request_destroy(&request)
	sync.sema_post(&server.respond)
	// The server's thread ends once the connection closed.
	raw_server_join(t, &server)
	_, answered := support.receiver_recv(answers)
	testing.expect(t, !answered)
}

// Dropping the platform's transport lets the transfers in flight finish. Those on
// libcurl and WinHTTP end them (storage_threaded_transport_test.odin).
when ODIN_OS != .Linux && ODIN_OS != .Windows {
	@(test)
	port__storage__tests__http_file_source__a_dropped_transport_finishes_its_transfers :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_service(t, HAS_HTTP_TRANSPORT, "an HTTP transport") {
			return
		}
		context.allocator = support.process_allocator()
		server: Raw_Server
		started := raw_server_start(t, &server, proc(self: ^Raw_Server) {
			stream, ok := raw_server_accept(self)
			if !ok {
				return
			}
			defer net.close(stream)
			sync.sema_wait(&self.respond)
			answer_ := "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}"
			if _, err := net.send_tcp(stream, transmute([]u8)answer_); err != nil {
				self.failed = "the answer could not be sent"
			}
		})
		if !started {
			return
		}
		defer delete(server.head)
		transport_ := transport()
		request, answers := start_raw(transport_, &server)
		defer support.receiver_destroy(&answers)
		defer request_destroy(&request)
		sync.sema_wait(&server.received)
		http_transport_release(transport_)
		sync.sema_post(&server.respond)
		res, answered := support.receiver_recv(answers)
		defer response_destroy(&res)
		if testing.expect(t, answered, "an answer") {
			testing.expect_value(t, data(t, &res), "{}")
		}
		raw_server_join(t, &server)
	}
}

// A body that comes in many pieces arrives whole, with the caching headers of
// its response.
@(test)
port__storage__tests__http_file_source__a_large_body_arrives_whole :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_HTTP_TRANSPORT, "an HTTP transport") {
		return
	}
	context.allocator = support.process_allocator()
	server := start_server(t)
	if server == nil {
		return
	}
	defer httpmock.mock_server_destroy(server)
	body := make([]u8, 3 << 20)
	defer delete(body)
	for &byte_, i in body {
		byte_ = 'a' + u8(i * 7 / 5 % 26)
	}
	httpmock.mock_server_mock(
		server,
		{method = "GET", path = "/large"},
		{
			status = 200,
			headers = {{"Cache-Control", "no-store, max-age=600"}, {"Age", "100"}, {"X-Other", "a"}},
			body = string(body),
		},
	)
	transport_ := transport()
	defer http_transport_release(transport_)
	res := load_once(t, transport_, .Style, url(server, "/large"))
	defer response_destroy(&res)
	testing.expect(t, data(t, &res) == string(body))
	testing.expect(t, res.no_store)
	expires, ok := res.caching.expires.?
	seconds := i64(expires) - i64(now())
	testing.expectf(t, ok && 498 <= seconds && seconds <= 500, "%ds", seconds)
}

// A URL that doesn't parse fails without a transfer.
@(test)
port__storage__tests__http_file_source__a_url_that_doesnt_parse_fails :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_HTTP_TRANSPORT, "an HTTP transport") {
		return
	}
	context.allocator = support.process_allocator()
	transport_ := transport()
	defer http_transport_release(transport_)
	res := load_once(t, transport_, .Style, "http://[")
	defer response_destroy(&res)
	error := response_error_ref(&res)
	if testing.expect(t, error != nil, "error") {
		testing.expect_value(t, error.reason, Reason.Other)
		// On Android, the words are those of `java.net.URL`.
		message := "Invalid authority field: [" when ODIN_PLATFORM_SUBTARGET == .Android else "Invalid URL"
		testing.expect_value(t, error.message, message)
	}
}

// The platform's transport answers on a thread of the system's, whose own temp
// allocator nothing frees when it ends: what runs there gets another.
@(test)
port__storage__tests__http_file_source__an_answer_has_temp_memory_of_its_own :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_HTTP_TRANSPORT, "an HTTP transport") {
		return
	}
	context.allocator = support.process_allocator()
	Own_Temp :: struct {
		own: bool,
	}
	told, telling := support.channel_make(Own_Temp)
	defer support.receiver_destroy(&telling)
	request, responder := request_once(
		support.task_make(told, proc(told: ^support.Sender(Own_Temp), response: Response) {
				response := response
				response_destroy(&response)
				own := context.temp_allocator.data != &runtime.global_default_temp_allocator_data
				support.sender_send(told^, Own_Temp{own})
			}, proc(told: ^support.Sender(Own_Temp)) {
				support.sender_destroy(told)
			}),
	)
	defer request_destroy(&request)
	transport_ := transport()
	defer http_transport_release(transport_)
	http_transport_start(
		transport_,
		transfer_request_make(resource_style("http://127.0.0.1:1/test"), make(Http_Headers), responder),
	)
	answer, answered := support.receiver_recv(telling)
	testing.expect(t, answered && answer.own)
}
