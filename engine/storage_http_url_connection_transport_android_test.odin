#+build linux:android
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

// The transport on `HttpURLConnection` against servers that hold a connection as
// no HTTP server would. What every transport does is in
// storage_tests_http_file_source.
//
// The tests allocate from `support.process_allocator()`, as the transport's
// threads free a request after they answered it.

// A loopback listener, whose address `url` starts with.
listen :: proc(t: ^testing.T) -> (listener: net.TCP_Socket, url: string) {
	err: net.Network_Error
	listener, err = net.listen_tcp({net.IP4_Loopback, 0})
	testing.expectf(t, err == nil, "%v", err)
	endpoint, endpoint_err := net.bound_endpoint(listener)
	testing.expectf(t, endpoint_err == nil, "%v", endpoint_err)
	return listener, fmt.tprintf("http://%s", net.endpoint_to_string(endpoint, context.temp_allocator))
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
	http_transport_start(transport, transfer)
	return request, answers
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

// Requests `path` at a server that gives `answers`: the response, and the heads
// of the requests in lower case.
answer_with :: proc(
	t: ^testing.T,
	path: string,
	range: Maybe([2]u64),
	answers: []string,
) -> (
	response: Response,
	heads: []string,
) {
	server := Answering {
		answers = answers,
	}
	url: string
	server.listener, url = listen(t)
	defer net.close(server.listener)
	serving := thread.create_and_start_with_poly_data(&server, answering_run, context)
	transport := default_transport(USER_AGENT)
	resource := resource_make(.Source, fmt.tprintf("%s/%s", url, path))
	resource.data_range = range
	request, responses := start(transport, resource)
	answered: bool
	response, answered = support.receiver_recv(responses)
	testing.expect(t, answered)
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
port__storage__http_url_connection_transport__dropping_a_request_ends_its_transfer :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	Server :: struct {
		listener: net.TCP_Socket,
		received: sync.Sema,
	}
	server: Server
	url: string
	server.listener, url = listen(t)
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
	sync.sema_wait(&server.received)
	request_destroy(&request)
	http_transport_release(transport)
	thread.destroy(serving)
	_, answered := support.receiver_recv(answers)
	testing.expect(t, !answered)
}

@(test)
port__storage__http_url_connection_transport__a_range_asks_for_the_identity_encoding :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	response, heads := answer_with(
		t,
		"video",
		[2]u64{0, 126},
		{"HTTP/1.1 206 Partial Content\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok"},
	)
	defer response_destroy(&response)
	testing.expect(t, !response_is_error(&response))
	testing.expectf(t, strings.contains(heads[0], "\r\nrange: bytes=0-126\r\n"), "%s", heads[0])
	testing.expectf(t, strings.contains(heads[0], "\r\naccept-encoding: identity\r\n"), "%s", heads[0])
	testing.expectf(t, strings.contains(heads[0], "\r\nuser-agent: " + USER_AGENT + "\r\n"), "%s", heads[0])
}

// A whole resource may come compressed: `{}`, in gzip.
@(test)
port__storage__http_url_connection_transport__a_compressed_body_is_decoded :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	gzip := "\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\xff\xab\xae\x05\x00\x43\xbf\xa6\xa3\x02\x00\x00\x00"
	head := "HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: 22\r\nConnection: close\r\n\r\n"
	answer := strings.concatenate({head, gzip}, context.temp_allocator)
	response, heads := answer_with(t, "source.json", nil, {answer})
	defer response_destroy(&response)
	testing.expectf(t, strings.contains(heads[0], "\r\naccept-encoding: gzip\r\n"), "%s", heads[0])
	if data := response_data(&response); testing.expect(t, data != nil) {
		testing.expect_value(t, string(data.bytes[:]), "{}")
	}
}

@(test)
port__storage__http_url_connection_transport__redirects_end_after_the_tenth :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	answers: [11]string
	for &answer in answers {
		answer = "HTTP/1.1 302 Found\r\nLocation: again\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
	}
	response, heads := answer_with(t, "style.json", nil, answers[:])
	defer response_destroy(&response)
	testing.expect_value(t, len(heads), len(answers))
	if err := response_error_ref(&response); testing.expect(t, err != nil) {
		testing.expect_value(t, err.reason, Reason.Other)
		testing.expect_value(t, err.message, "Too many redirects")
	}
}

// A body that ends before its length is no whole response.
@(test)
port__storage__http_url_connection_transport__a_body_cut_short_is_a_connection_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	response, _ := answer_with(
		t,
		"style.json",
		nil,
		{"HTTP/1.1 200 OK\r\nContent-Length: 1000\r\nConnection: close\r\n\r\npartial"},
	)
	defer response_destroy(&response)
	if err := response_error_ref(&response); testing.expect(t, err != nil) {
		testing.expect_value(t, err.reason, Reason.Connection)
	}
}

// The errors that end a transfer before a server answers.
@(test)
port__storage__http_url_connection_transport__a_failure_says_why :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	transport := default_transport(USER_AGENT)
	defer http_transport_release(transport)
	cases := [?]struct {
		url:    string,
		reason: Reason,
	}{{"http://127.0.0.1:1/style.json", .Connection}, {"ftp://127.0.0.1/style.json", .Other}, {"http://[/", .Other}}
	for c in cases {
		request, answers := start(transport, resource_style(c.url))
		defer request_destroy(&request)
		defer support.receiver_destroy(&answers)
		response, answered := support.receiver_recv(answers)
		defer response_destroy(&response)
		if err := response_error_ref(&response); testing.expect(t, answered && err != nil) {
			testing.expectf(t, err.reason == c.reason && err.message != "", "%s: %v", c.url, err)
		}
	}
}
