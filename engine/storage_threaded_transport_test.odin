#+build linux, windows
#+build !linux:android
#+test
#+private file
package mln_engine

import "core:fmt"
import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"

import "mln:support"
import "mln:support/testkit"

// The transports on a system's library against servers that hold a connection as no HTTP
// server would. What every transport does is in storage_tests_http_file_source.
//
// The tests allocate from `support.process_allocator()`, as the transport's thread
// frees a request after it answered it.

// A loopback listener, whose address `url` starts with.
listen :: proc(
	t: ^testing.T,
	address: net.Address = net.IP4_Loopback,
) -> (
	listener: net.TCP_Socket,
	url: string,
	ok: bool,
) {
	err: net.Network_Error
	listener, err = net.listen_tcp({address, 0})
	if !testing.expectf(t, err == nil, "%v", err) {
		return
	}
	endpoint, endpoint_err := net.bound_endpoint(listener)
	if !testing.expectf(t, endpoint_err == nil, "%v", endpoint_err) {
		net.close(listener)
		return
	}
	return listener, fmt.tprintf("http://%s", net.endpoint_to_string(endpoint, context.temp_allocator)), true
}

// Reads a request's head from `stream` into `head`. False once the client closed
// it.
read_head :: proc(stream: net.TCP_Socket, head: ^[dynamic]u8) -> bool {
	clear(head)
	byte_: [1]u8
	for !strings.has_suffix(string(head[:]), "\r\n\r\n") {
		if read, err := net.recv_tcp(stream, byte_[:]); err != nil || read == 0 {
			return false
		}
		append(head, byte_[0])
	}
	return true
}

// Starts a request for `resource` over `transport`, which it takes ownership of,
// whose response `answers` gets.
start :: proc(
	transport: ^Http_Transport,
	resource: Resource,
	headers: []Http_Headers_Header = nil,
) -> (
	request: Request,
	answers: support.Receiver(Response),
) {
	answered: support.Sender(Response)
	answered, answers = support.channel_make(Response, response_destroy)
	transfer: Transfer_Request
	transfer, request = transfer_request_answered(
		resource,
		support.closure_create(answered, proc(env: rawptr, response: Response) {
				support.sender_send((^support.Sender(Response))(env)^, response)
			}, support.sender_destroy),
	)
	for header in headers {
		append(&transfer.headers, Http_Headers_Header{strings.clone(header.name), strings.clone(header.value)})
	}
	http_transport_start(transport, transfer)
	return request, answers
}

@(test)
storage__ureq_transport__tests__dropping_the_transport_ends_a_transfer_that_waits_for_its_response :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	Server :: struct {
		listener: net.TCP_Socket,
		received: sync.Sema,
	}
	server: Server
	url: string
	ok: bool
	server.listener, url, ok = listen(t)
	if !ok {
		return
	}
	defer net.close(server.listener)
	serving := thread.create_and_start_with_poly_data(
		&server,
		proc(server: ^Server) {
			defer sync.sema_post(&server.received)
			stream, _, err := net.accept_tcp(server.listener)
			if err != nil {
				return
			}
			defer net.close(stream)
			head: [dynamic]u8
			defer delete(head)
			read_head(stream, &head)
			sync.sema_post(&server.received)
			// Ends once the client closed the connection.
			read_head(stream, &head)
		},
		context,
	)

	transport := default_transport(USER_AGENT)
	request, answers := start(transport, resource_style(url))
	defer support.receiver_destroy(&answers)
	defer request_destroy(&request)
	sync.sema_wait(&server.received)
	http_transport_release(transport)
	thread.destroy(serving)
	_, answered := support.receiver_recv(answers)
	testing.expect(t, !answered)
}

@(test)
storage__ureq_transport__tests__a_burst_of_requests_reuses_the_connections_of_the_one_before :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	BURST :: int(DEFAULT_MAXIMUM_CONCURRENT_REQUESTS)
	// Takes as many connections as a burst has requests, and answers none of a
	// burst before all have arrived: a request on another connection would wait
	// for ever.
	Server :: struct {
		listener: net.TCP_Socket,
		burst:    sync.Barrier,
	}
	server: Server
	sync.barrier_init(&server.burst, BURST)
	url: string
	ok: bool
	server.listener, url, ok = listen(t)
	if !ok {
		return
	}
	defer net.close(server.listener)
	serving: [BURST]^thread.Thread
	for &connection in serving {
		connection = thread.create_and_start_with_poly_data(&server, proc(server: ^Server) {
				stream, _, err := net.accept_tcp(server.listener)
				if err != nil {
					return
				}
				defer net.close(stream)
				head: [dynamic]u8
				defer delete(head)
				for read_head(stream, &head) {
					sync.barrier_wait(&server.burst)
					answer := "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok"
					if _, send_err := net.send_tcp(stream, transmute([]u8)answer); send_err != nil {
						return
					}
				}
			}, context)
	}

	transport := default_transport(USER_AGENT)
	for _ in 0 ..< 2 {
		requests: [BURST]Request
		answers: [BURST]support.Receiver(Response)
		for i in 0 ..< BURST {
			requests[i], answers[i] = start(transport, resource_style(fmt.tprintf("%s/%d.json", url, i)))
		}
		for i in 0 ..< BURST {
			response, answered := support.receiver_recv(answers[i])
			testing.expect(t, answered && !response_is_error(&response))
			response_destroy(&response)
			support.receiver_destroy(&answers[i])
			request_destroy(&requests[i])
		}
	}
	// Closes the connections, which ends their threads.
	http_transport_release(transport)
	for connection in serving {
		thread.destroy(connection)
	}
}

// A server that answers `answers`, each on a connection of its own, and keeps the
// heads of the requests.
Answering :: struct {
	listener: net.TCP_Socket,
	answers:  []string,
	heads:    [dynamic]string,
}

answering_run :: proc(server: ^Answering) {
	for answer in server.answers {
		stream, _, err := net.accept_tcp(server.listener)
		if err != nil {
			return
		}
		defer net.close(stream)
		head: [dynamic]u8
		read_head(stream, &head)
		append(&server.heads, string(head[:]))
		_, _ = net.send_tcp(stream, transmute([]u8)answer)
	}
}

// Requests `resource` with `path` at a server that gives `answers`: the response,
// and the heads of the requests in lower case.
answer_with :: proc(
	t: ^testing.T,
	kind: Kind,
	range: Maybe([2]u64),
	answers: []string,
	headers: []Http_Headers_Header = nil,
	address: net.Address = net.IP4_Loopback,
) -> (
	response: Response,
	heads: []string,
) {
	server := Answering {
		answers = answers,
	}
	url: string
	ok: bool
	server.listener, url, ok = listen(t, address)
	if !ok {
		testing.fail_now(t)
	}
	defer net.close(server.listener)
	serving := thread.create_and_start_with_poly_data(&server, answering_run, context)
	transport := default_transport(USER_AGENT)
	resource := resource_make(kind, fmt.tprintf("%s/resource", url))
	resource.data_range = range
	request, responses := start(transport, resource, headers)
	response, ok = support.receiver_recv(responses)
	testing.expect(t, ok)
	request_destroy(&request)
	support.receiver_destroy(&responses)
	http_transport_release(transport)
	thread.destroy(serving)
	lower := make([]string, len(server.heads), context.temp_allocator)
	for head, i in server.heads {
		lower[i] = strings.to_lower(head, context.temp_allocator)
		delete(head)
	}
	delete(server.heads)
	return response, lower
}

@(test)
storage__ureq_transport__tests__a_range_asks_for_the_identity_encoding :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	{
		response, heads := answer_with(
			t,
			.Source,
			[2]u64{0, 126},
			{"HTTP/1.1 206 Partial Content\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok"},
		)
		defer response_destroy(&response)
		testing.expect(t, !response_is_error(&response))
		testing.expectf(t, strings.contains(heads[0], "\r\nrange: bytes=0-126\r\n"), "%s", heads[0])
		testing.expectf(t, strings.contains(heads[0], "\r\naccept-encoding: identity\r\n"), "%s", heads[0])
		testing.expectf(t, strings.count(heads[0], "accept-encoding") == 1, "%s", heads[0])
	}
	// A whole resource may come compressed: `{}`, in gzip.
	gzip := "\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\xff\xab\xae\x05\x00\x43\xbf\xa6\xa3\x02\x00\x00\x00"
	head := "HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: 22\r\nConnection: close\r\n\r\n"
	response, heads := answer_with(t, .Style, nil, {strings.concatenate({head, gzip}, context.temp_allocator)})
	defer response_destroy(&response)
	testing.expectf(t, strings.contains(heads[0], "\r\naccept-encoding: gzip\r\n"), "%s", heads[0])
	if data := response_data(&response); testing.expect(t, data != nil) {
		testing.expect_value(t, string(data.bytes[:]), "{}")
	}
}

@(test)
port__storage__threaded_transport__redirects_end_after_the_tenth :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	redirect := "HTTP/1.1 302 Found\r\nLocation: again\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
	answers: [11]string
	for &answer in answers {
		answer = redirect
	}
	response, heads := answer_with(t, .Style, nil, answers[:])
	defer response_destroy(&response)
	testing.expect_value(t, len(heads), len(answers))
	if err := response_error_ref(&response); testing.expect(t, err != nil) {
		testing.expect_value(t, err.reason, Reason.Other)
		testing.expect_value(t, err.message, "Too many redirects")
	}
}

// A body that ends before its length, its last chunk or the end of its gzip data is
// no whole response.
@(test)
port__storage__threaded_transport__a_body_cut_short_is_a_connection_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	// The start of `{"answer":"answer answer answer answer"}`, which has 36 bytes.
	gzip := "\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\xff\xab\x56\x4a\xcc\x2b\x2e\x4f\x2d\x52\xb2\x82\x32\x14\xb0\x51"
	answers := [?]string {
		"HTTP/1.1 200 OK\r\nContent-Length: 1000\r\nConnection: close\r\n\r\npartial",
		"HTTP/1.1 200 OK\r\nContent-Length: 1000\r\nConnection: close\r\n\r\n",
		"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n7\r\npartial\r\n",
		strings.concatenate(
			{"HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: 36\r\nConnection: close\r\n\r\n", gzip},
			context.temp_allocator,
		),
	}
	for answer in answers {
		response, _ := answer_with(t, .Style, nil, {answer})
		defer response_destroy(&response)
		if err := response_error_ref(&response); testing.expectf(t, err != nil, "%q", answer) {
			testing.expectf(t, err.reason == .Connection, "%q: %v: %s", answer, err.reason, err.message)
		}
	}
}

@(test)
port__storage__threaded_transport__a_url_can_have_an_ipv6_address :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	response, heads := answer_with(
		t,
		.Style,
		nil,
		{"HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok"},
		address = net.IP6_Loopback,
	)
	defer response_destroy(&response)
	testing.expect(t, !response_is_error(&response))
	testing.expectf(t, strings.contains(heads[0], "\r\nhost: [::1]:"), "%s", heads[0])
}

@(test)
port__storage__threaded_transport__a_url_is_sent_percent_encoded :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, string(sendable_url("http://host.localhost/a%20b?c=d")), "http://host.localhost/a%20b?c=d")
	testing.expect_value(
		t,
		string(sendable_url("http://host.localhost/a b/ü.json")),
		"http://host.localhost/a%20b/%C3%BC.json",
	)
}

// Headers go out as the host has them: one without a value, one twice, and one with
// bytes that aren't ASCII.
@(test)
port__storage__threaded_transport__the_hosts_headers_are_sent_as_they_are :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	headers := []Http_Headers_Header{{"X-Empty", ""}, {"X-Twice", "one"}, {"X-Twice", "two"}, {"X-Name", "Zürich"}}
	response, heads := answer_with(
		t,
		.Style,
		nil,
		{"HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok"},
		headers,
	)
	defer response_destroy(&response)
	testing.expect(t, !response_is_error(&response))
	for line in ([]string{"x-empty:", "x-twice: one", "x-twice: two", "x-name: zürich"}) {
		found := false
		for sent in strings.split(heads[0], "\r\n", context.temp_allocator) {
			found ||= strings.trim_right_space(sent) == line
		}
		testing.expectf(t, found, "%s in %s", line, heads[0])
	}
}

when ODIN_OS == .Linux {
	// Without libcurl the library starts, and each request says what is missing.
	@(test)
	port__storage__curl_transport__without_libcurl_a_request_says_so :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.in_child_run() {
			hidden := testkit.hidden_libraries(
				t,
				{"libcurl.so.4", "libcurl-gnutls.so.4", "libcurl-nss.so.4", "libcurl.so"},
			)
			run, ran := testkit.child_run(
				t,
				{"mln_engine.port__storage__curl_transport__without_libcurl_a_request_says_so"},
				{hidden},
			)
			if ran {
				testing.expectf(t, run.exited && run.exit_code == 0, "%s", run.output)
			}
			return
		}
		context.allocator = support.process_allocator()
		transport := default_transport(USER_AGENT)
		defer http_transport_release(transport)
		for _ in 0 ..< 2 {
			request, answers := start(transport, resource_style("http://127.0.0.1:1/style.json"))
			defer request_destroy(&request)
			defer support.receiver_destroy(&answers)
			response, answered := support.receiver_recv(answers)
			defer response_destroy(&response)
			if err := response_error_ref(&response); testing.expect(t, answered && err != nil) {
				testing.expect_value(t, err.reason, Reason.Other)
				testing.expectf(
					t,
					strings.has_prefix(err.message, "HTTP requests need libcurl, which can't be used: "),
					"%s",
					err.message,
				)
			}
		}
	}
}
