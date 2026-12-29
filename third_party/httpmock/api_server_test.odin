#+test
#+private file
// Tests of api_server.odin and the server behind it, driven by a raw socket
// client.
package mln_third_party_httpmock

import "core:fmt"
import "core:net"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"

import "mln:support/testkit"

// A raw HTTP/1.1 client connection.
Client :: struct {
	socket: net.TCP_Socket,
	buffer: [dynamic]u8,
}

// A response as the client read it.
Response :: struct {
	status: int,
	head:   string, // Owned.
	body:   string, // Owned.
}

start :: proc(t: ^testing.T) -> (server: ^Mock_Server, ok: bool) {
	err: Start_Error
	server, err = mock_server_start()
	return server, testing.expect_value(t, err, nil)
}

connect :: proc(t: ^testing.T, server: ^Mock_Server) -> (c_: Client, ok: bool) {
	socket, err := net.dial_tcp_from_endpoint(server.endpoint)
	if !testing.expect_value(t, err, nil) {
		return {}, false
	}
	// A server that never answers fails the test instead of hanging it.
	net.set_option(socket, .Receive_Timeout, time.Duration(10 * time.Second))
	return Client{socket = socket, buffer = make([dynamic]u8)}, true
}

client_destroy :: proc(c_: ^Client) {
	if c_.socket != 0 {
		net.close(c_.socket)
	}
	delete(c_.buffer)
	c_^ = {}
}

send :: proc(t: ^testing.T, c_: ^Client, text: string) -> bool {
	_, err := net.send_tcp(c_.socket, transmute([]u8)text)
	return testing.expect_value(t, err, nil)
}

// Reads more of the connection into the client's buffer; false at its end.
read_more :: proc(c_: ^Client) -> bool {
	chunk: [4096]u8
	n, err := net.recv_tcp(c_.socket, chunk[:])
	if err != nil || n == 0 {
		return false
	}
	append(&c_.buffer, ..chunk[:n])
	return true
}

// Reads one response. `bodiless`: the answer to a HEAD request, whose
// `content-length` describes a body that isn't sent.
read_response :: proc(t: ^testing.T, c_: ^Client, bodiless := false) -> (r: Response, ok: bool) {
	head_end := -1
	for {
		head_end = strings.index(string(c_.buffer[:]), "\r\n\r\n")
		if head_end >= 0 {
			break
		}
		if !read_more(c_) {
			testing.expect(t, false, "the connection ended before a response")
			return {}, false
		}
	}
	head := string(c_.buffer[:head_end])
	if !testing.expect(t, strings.has_prefix(head, "HTTP/1.1 ") && len(head) >= 12, head) {
		return {}, false
	}
	status, _ := strconv.parse_int(head[9:12], 10)
	length := 0
	if value, has_length := header_value(head, "content-length"); has_length && !bodiless {
		length, _ = strconv.parse_int(value, 10)
	}
	end := head_end + 4 + length
	for len(c_.buffer) < end {
		if !read_more(c_) {
			testing.expect(t, false, "the connection ended inside a body")
			return {}, false
		}
	}
	r = Response {
		status = status,
		head   = strings.clone(head),
		body   = strings.clone(string(c_.buffer[head_end + 4:end])),
	}
	remove_range(&c_.buffer, 0, end)
	return r, true
}

response_destroy :: proc(r: ^Response) {
	delete(r.head)
	delete(r.body)
	r^ = {}
}

// The value of the first field named `name` in a response head.
header_value :: proc(head: string, name: string) -> (value: string, ok: bool) {
	rest := head
	for line in strings.split_iterator(&rest, "\r\n") {
		colon := strings.index_byte(line, ':')
		if colon > 0 && strings.equal_fold(line[:colon], name) {
			return strings.trim_space(line[colon + 1:]), true
		}
	}
	return "", false
}

// Whether the server has closed the connection: the next read finds its end.
closed_by_server :: proc(c_: ^Client) -> bool {
	chunk: [64]u8
	n, err := net.recv_tcp(c_.socket, chunk[:])
	return n == 0 && err == nil || err == .Connection_Closed
}

// GETs `target` on a new connection, closing it after the response.
get :: proc(t: ^testing.T, server: ^Mock_Server, target: string, headers := "") -> (r: Response, ok: bool) {
	c := connect(t, server) or_return
	defer client_destroy(&c)
	request := strings.concatenate(
		{"GET ", target, " HTTP/1.1\r\nHost: 127.0.0.1\r\n", headers, "Connection: close\r\n\r\n"},
	)
	defer delete(request)
	send(t, &c, request) or_return
	return read_response(t, &c)
}

// The status of a GET of `target`, or 0 when it failed.
get_status :: proc(t: ^testing.T, server: ^Mock_Server, target: string, headers := "") -> int {
	r, ok := get(t, server, target, headers)
	defer response_destroy(&r)
	return r.status if ok else 0
}

@(test)
port__httpmock__a_matching_request_gets_the_mocks_status_headers_and_body :: proc(t: ^testing.T) {
	testkit.begin(t)
	server, server_started := start(t)
	if !server_started {
		return
	}
	defer mock_server_destroy(server)
	m := mock_server_mock(
		server,
		{method = "GET", path = "/style.json"},
		{status = 201, headers = {{"ETag", `"e1"`}, {"Cache-Control", "max-age=60"}}, body = "hello"},
	)

	r, ok := get(t, server, "/style.json")
	defer response_destroy(&r)
	if !ok {
		return
	}
	testing.expect_value(t, r.status, 201)
	testing.expect(t, strings.has_prefix(r.head, "HTTP/1.1 201 Created\r\n"), r.head)
	testing.expect_value(t, r.body, "hello")
	etag, _ := header_value(r.head, "ETag")
	testing.expect_value(t, etag, `"e1"`)
	cache_control, _ := header_value(r.head, "Cache-Control")
	testing.expect_value(t, cache_control, "max-age=60")
	length, _ := header_value(r.head, "content-length")
	testing.expect_value(t, length, "5")
	date, has_date := header_value(r.head, "date")
	testing.expect(t, has_date && strings.has_suffix(date, " GMT"), date)
	testing.expect_value(t, mock_calls(m), 1)
	mock_assert(t, m)
}

@(test)
port__httpmock__a_mock_without_a_status_answers_200 :: proc(t: ^testing.T) {
	testkit.begin(t)
	server, server_started := start(t)
	if !server_started {
		return
	}
	defer mock_server_destroy(server)
	mock_server_mock(server, {path = "/empty"}, {})
	r, ok := get(t, server, "/empty")
	defer response_destroy(&r)
	if !ok {
		return
	}
	testing.expect_value(t, r.status, 200)
	testing.expect_value(t, r.body, "")
	length, _ := header_value(r.head, "content-length")
	testing.expect_value(t, length, "0")
}

@(test)
port__httpmock__an_unmatched_request_gets_a_404_and_counts_no_call :: proc(t: ^testing.T) {
	testkit.begin(t)
	server, server_started := start(t)
	if !server_started {
		return
	}
	defer mock_server_destroy(server)
	m := mock_server_mock(server, {method = "GET", path = "/style.json"}, {status = 200})

	r, ok := get(t, server, "/missing.json")
	defer response_destroy(&r)
	if !ok {
		return
	}
	testing.expect_value(t, r.status, 404)
	testing.expect_value(t, r.body, `{"message":"Request did not match any route or mock"}`)
	content_type, _ := header_value(r.head, "content-type")
	testing.expect_value(t, content_type, "application/json")
	mock_assert_calls(t, m, 0)
}

// The revalidating mock, registered first, takes the request that both match.
@(test)
port__httpmock__the_first_registered_mock_that_matches_answers :: proc(t: ^testing.T) {
	testkit.begin(t)
	server, server_started := start(t)
	if !server_started {
		return
	}
	defer mock_server_destroy(server)
	revalidated := mock_server_mock(
		server,
		{method = "GET", path = "/style.json", headers = {{"If-None-Match", `"style-1"`}}},
		{status = 304},
	)
	fetched := mock_server_mock(server, {method = "GET", path = "/style.json"}, {status = 200, body = "style"})

	testing.expect_value(t, get_status(t, server, "/style.json"), 200)
	testing.expect_value(t, get_status(t, server, "/style.json", "If-None-Match: \"style-1\"\r\n"), 304)
	testing.expect_value(t, mock_calls(fetched), 1)
	testing.expect_value(t, mock_calls(revalidated), 1)
}

@(test)
port__httpmock__the_method_matches_ignoring_case_and_the_path_exactly_without_the_query :: proc(t: ^testing.T) {
	testkit.begin(t)
	server, server_started := start(t)
	if !server_started {
		return
	}
	defer mock_server_destroy(server)
	m := mock_server_mock(server, {method = "get", path = "/style.json"}, {status = 200})

	testing.expect_value(t, get_status(t, server, "/style.json?again"), 200)
	testing.expect_value(t, get_status(t, server, "http://127.0.0.1/style.json"), 200)
	testing.expect_value(t, get_status(t, server, "/Style.json"), 404)
	testing.expect_value(t, get_status(t, server, "/style.json/"), 404)
	c, ok := connect(t, server)
	if !ok {
		return
	}
	defer client_destroy(&c)
	send(t, &c, "POST /style.json HTTP/1.1\r\nContent-Length: 0\r\n\r\n")
	r, read := read_response(t, &c)
	defer response_destroy(&r)
	testing.expect(t, read && r.status == 404)
	testing.expect_value(t, mock_calls(m), 2)
}

@(test)
port__httpmock__headers_match_by_name_ignoring_case_and_by_exact_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	server, server_started := start(t)
	if !server_started {
		return
	}
	defer mock_server_destroy(server)
	with_token := mock_server_mock(
		server,
		{method = "GET", path = "/a", headers = {{"x-token", "secret"}, {"user-agent", "CustomApp/1.0"}}},
		{status = 200, body = "with token"},
	)
	without := mock_server_mock(
		server,
		{method = "GET", path = "/b", headers_missing = {"x-token"}},
		{status = 200, body = "without"},
	)

	testing.expect_value(t, get_status(t, server, "/a", "X-Token: secret\r\nUser-Agent: CustomApp/1.0\r\n"), 200)
	testing.expect_value(t, get_status(t, server, "/a", "X-Token:secret \r\nUSER-AGENT:  CustomApp/1.0\r\n"), 200)
	testing.expect_value(t, get_status(t, server, "/a", "X-Token: Secret\r\nUser-Agent: CustomApp/1.0\r\n"), 404)
	testing.expect_value(t, get_status(t, server, "/a", "X-Token: secret\r\n"), 404)
	testing.expect_value(t, get_status(t, server, "/b"), 200)
	testing.expect_value(t, get_status(t, server, "/b", "X-TOKEN: anything\r\n"), 404)
	mock_assert_calls(t, with_token, 2)
	mock_assert(t, without)
}

@(test)
port__httpmock__query_params_match_once_form_decoded :: proc(t: ^testing.T) {
	testkit.begin(t)
	server, server_started := start(t)
	if !server_started {
		return
	}
	defer mock_server_destroy(server)
	m := mock_server_mock(
		server,
		{path = "/tiles", query_params = {{"name", "a b&c"}, {"z", "3"}}, query_params_missing = {"debug"}},
		{status = 200},
	)

	testing.expect_value(t, get_status(t, server, "/tiles?z=3&name=a+b%26c"), 200)
	testing.expect_value(t, get_status(t, server, "/tiles?&name=a%20b%26c&&z=3&x"), 200)
	testing.expect_value(t, get_status(t, server, "/tiles?name=a+b%26c&z=4"), 404)
	testing.expect_value(t, get_status(t, server, "/tiles?Name=a+b%26c&z=3"), 404)
	testing.expect_value(t, get_status(t, server, "/tiles?name=a+b%26c&z=3&debug"), 404)
	testing.expect_value(t, get_status(t, server, "/tiles"), 404)
	mock_assert_calls(t, m, 2)
}

@(test)
port__httpmock__form_decoding_keeps_a_stray_percent :: proc(t: ^testing.T) {
	testkit.begin(t)
	params := make([dynamic]Query_Param)
	defer {
		for p in params {
			delete(p.name)
			delete(p.value)
		}
		delete(params)
	}
	form_urlencoded_parse("a=%&b=%4&c=%zz1&%41=%e2%82%ac&=v&k", &params)
	if !testing.expect_value(t, len(params), 6) {
		return
	}
	testing.expect_value(t, params[0], Query_Param{"a", "%"})
	testing.expect_value(t, params[1], Query_Param{"b", "%4"})
	testing.expect_value(t, params[2], Query_Param{"c", "%zz1"})
	testing.expect_value(t, params[3], Query_Param{"A", "€"})
	testing.expect_value(t, params[4], Query_Param{"", "v"})
	testing.expect_value(t, params[5], Query_Param{"k", ""})
}

@(test)
port__httpmock__the_date_header_is_an_imf_fixdate :: proc(t: ^testing.T) {
	testkit.begin(t)
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	write_http_date(&b, time.unix(784111777, 0))
	testing.expect_value(t, strings.to_string(b), "Sun, 06 Nov 1994 08:49:37 GMT")
}

// A mock copies what it is given: the test's strings may go away.
@(test)
port__httpmock__a_mock_keeps_its_own_copy_of_its_requirements_and_response :: proc(t: ^testing.T) {
	testkit.begin(t)
	server, server_started := start(t)
	if !server_started {
		return
	}
	defer mock_server_destroy(server)
	path := strings.clone("/copied")
	name := strings.clone("X-Copied")
	body := strings.clone("copied body")
	headers := make([]Header, 1)
	headers[0] = {name, "yes"}
	m := mock_server_mock(server, {path = path, headers = headers}, {status = 200, headers = headers, body = body})
	delete(path)
	delete(name)
	delete(body)
	delete(headers)

	r, ok := get(t, server, "/copied", "X-Copied: yes\r\n")
	defer response_destroy(&r)
	if !ok {
		return
	}
	testing.expect_value(t, r.status, 200)
	testing.expect_value(t, r.body, "copied body")
	value, _ := header_value(r.head, "X-Copied")
	testing.expect_value(t, value, "yes")
	mock_assert(t, m)
}

@(test)
port__httpmock__a_connection_serves_requests_until_the_client_asks_to_close :: proc(t: ^testing.T) {
	testkit.begin(t)
	server, server_started := start(t)
	if !server_started {
		return
	}
	defer mock_server_destroy(server)
	a := mock_server_mock(server, {method = "GET", path = "/a"}, {status = 200, body = "first"})
	b := mock_server_mock(server, {method = "POST", path = "/b"}, {status = 200, body = "second"})
	c, ok := connect(t, server)
	if !ok {
		return
	}
	defer client_destroy(&c)

	// Pipelined: a GET, a POST whose body the server skips, and a GET that
	// asks to close the connection.
	send(
		t,
		&c,
		"GET /a HTTP/1.1\r\n\r\nPOST /b HTTP/1.1\r\nContent-Length: 11\r\n\r\nhello worldGET /a HTTP/1.1\r\nConnection: close\r\n\r\n",
	)
	for want, i in ([]string{"first", "second", "first"}) {
		r, read := read_response(t, &c)
		defer response_destroy(&r)
		if !read {
			return
		}
		testing.expect_value(t, r.body, want)
		// Only the last answer says the connection closes.
		_, closes := header_value(r.head, "connection")
		testing.expect_value(t, closes, i == 2)
	}
	testing.expect(t, closed_by_server(&c), "the server closes the connection")
	testing.expect_value(t, mock_calls(a), 2)
	testing.expect_value(t, mock_calls(b), 1)
}

@(test)
port__httpmock__an_http_1_0_request_closes_its_connection :: proc(t: ^testing.T) {
	testkit.begin(t)
	server, server_started := start(t)
	if !server_started {
		return
	}
	defer mock_server_destroy(server)
	mock_server_mock(server, {path = "/a"}, {status = 200, body = "a"})
	c, ok := connect(t, server)
	if !ok {
		return
	}
	defer client_destroy(&c)
	send(t, &c, "GET /a HTTP/1.0\r\n\r\n")
	r, read := read_response(t, &c)
	defer response_destroy(&r)
	testing.expect(t, read && r.body == "a")
	testing.expect(t, closed_by_server(&c), "the server closes the connection")
}

@(test)
port__httpmock__head_and_bodiless_statuses_send_no_body :: proc(t: ^testing.T) {
	testkit.begin(t)
	server, server_started := start(t)
	if !server_started {
		return
	}
	defer mock_server_destroy(server)
	mock_server_mock(server, {path = "/body"}, {status = 200, body = "twelve bytes"})
	mock_server_mock(server, {path = "/not-modified"}, {status = 304, body = "ignored"})
	mock_server_mock(server, {path = "/no-content"}, {status = 204, body = "ignored"})
	c, ok := connect(t, server)
	if !ok {
		return
	}
	defer client_destroy(&c)

	send(
		t,
		&c,
		"HEAD /body HTTP/1.1\r\n\r\nGET /not-modified HTTP/1.1\r\n\r\nGET /no-content HTTP/1.1\r\n\r\nGET /body HTTP/1.1\r\n\r\n",
	)
	head, read := read_response(t, &c, bodiless = true)
	defer response_destroy(&head)
	testing.expect(t, read && head.status == 200)
	length, _ := header_value(head.head, "content-length")
	testing.expect_value(t, length, "12")
	for status in ([]int{304, 204}) {
		r, bodiless_read := read_response(t, &c)
		defer response_destroy(&r)
		testing.expect(t, bodiless_read && r.status == status)
		_, has_length := header_value(r.head, "content-length")
		testing.expect(t, !has_length, r.head)
	}
	// The connection's framing held: the last response is the GET's.
	r, last_read := read_response(t, &c)
	defer response_destroy(&r)
	testing.expect(t, last_read && r.body == "twelve bytes")
}

@(test)
port__httpmock__a_malformed_request_gets_a_400_and_closes_the_connection :: proc(t: ^testing.T) {
	testkit.begin(t)
	server, server_started := start(t)
	if !server_started {
		return
	}
	defer mock_server_destroy(server)
	m := mock_server_mock(server, {}, {status = 200})
	c, ok := connect(t, server)
	if !ok {
		return
	}
	defer client_destroy(&c)
	send(t, &c, "NONSENSE\r\n\r\n")
	r, read := read_response(t, &c)
	defer response_destroy(&r)
	testing.expect(t, read && r.status == 400)
	testing.expect(t, closed_by_server(&c), "the server closes the connection")
	mock_assert_calls(t, m, 0)
}

@(test)
port__httpmock__a_delayed_response_waits_out_its_delay :: proc(t: ^testing.T) {
	testkit.begin(t)
	server, server_started := start(t)
	if !server_started {
		return
	}
	defer mock_server_destroy(server)
	m := mock_server_mock(server, {path = "/slow"}, {status = 200, body = "late", delay = 2 * time.Second})
	c, ok := connect(t, server)
	if !ok {
		return
	}
	defer client_destroy(&c)
	send(t, &c, "GET /slow HTTP/1.1\r\n\r\n")
	// Nothing to read yet: the delay has just begun.
	fds := [1]posix.pollfd{{fd = posix.FD(c.socket), events = {.IN}}}
	testing.expect_value(t, posix.poll(raw_data(fds[:]), 1, 0), 0)
	r, read := read_response(t, &c)
	defer response_destroy(&r)
	testing.expect(t, read && r.body == "late")
	mock_assert(t, m)
}

// Destroying a server ends the response that waits out its delay and closes
// the idle connection a client keeps open; the test hangs otherwise.
@(test)
port__httpmock__destroy_ends_delays_and_open_connections :: proc(t: ^testing.T) {
	testkit.begin(t)
	server, server_started := start(t)
	if !server_started {
		return
	}
	mock_server_mock(server, {path = "/never"}, {status = 200, delay = 24 * time.Hour})
	mock_server_mock(server, {path = "/now"}, {status = 200})
	waiting, waiting_ok := connect(t, server)
	defer client_destroy(&waiting)
	idle, idle_ok := connect(t, server)
	defer client_destroy(&idle)
	if !waiting_ok || !idle_ok {
		mock_server_destroy(server)
		return
	}
	send(t, &waiting, "GET /never HTTP/1.1\r\n\r\n")
	send(t, &idle, "GET /now HTTP/1.1\r\n\r\n")
	r, read := read_response(t, &idle)
	defer response_destroy(&r)
	testing.expect(t, read && r.status == 200)

	mock_server_destroy(server)
	testing.expect(t, closed_by_server(&waiting), "the delayed response's connection closes")
	testing.expect_value(t, len(waiting.buffer), 0)
	testing.expect(t, closed_by_server(&idle), "the idle connection closes")
}

// A client that hangs up during a delay gets no answer, and the server goes
// on serving others.
@(test)
port__httpmock__a_client_that_hangs_up_during_a_delay_ends_only_its_connection :: proc(t: ^testing.T) {
	testkit.begin(t)
	server, server_started := start(t)
	if !server_started {
		return
	}
	defer mock_server_destroy(server)
	mock_server_mock(server, {path = "/never"}, {status = 200, delay = 24 * time.Hour})
	quick := mock_server_mock(server, {path = "/now"}, {status = 200})
	gone, ok := connect(t, server)
	if !ok {
		return
	}
	send(t, &gone, "GET /never HTTP/1.1\r\n\r\n")
	client_destroy(&gone)
	testing.expect_value(t, get_status(t, server, "/now"), 200)
	mock_assert(t, quick)
}

@(test)
port__httpmock__servers_run_side_by_side_on_their_own_ports :: proc(t: ^testing.T) {
	testkit.begin(t)
	server, server_started := start(t)
	if !server_started {
		return
	}
	defer mock_server_destroy(server)
	other, other_started := start(t)
	if !other_started {
		return
	}
	defer mock_server_destroy(other)
	here := mock_server_mock(server, {path = "/same"}, {status = 200, body = "here"})
	there := mock_server_mock(other, {path = "/same"}, {status = 200, body = "there"})
	mock_server_mock(other, {path = "/only-there"}, {status = 200})

	testing.expect(t, u16(server.endpoint.port) != u16(other.endpoint.port))
	testing.expect(t, u16(server.endpoint.port) != 0)
	for each in ([]struct {
			server: ^Mock_Server,
			body:   string,
		}{{server, "here"}, {other, "there"}, {server, "here"}}) {
		r, ok := get(t, each.server, "/same")
		defer response_destroy(&r)
		testing.expect(t, ok && r.body == each.body, r.body)
	}
	testing.expect_value(t, get_status(t, server, "/only-there"), 404)
	testing.expect_value(t, mock_calls(here), 2)
	testing.expect_value(t, mock_calls(there), 1)
}

@(test)
port__httpmock__urls_name_the_servers_address :: proc(t: ^testing.T) {
	testkit.begin(t)
	server, server_started := start(t)
	if !server_started {
		return
	}
	defer mock_server_destroy(server)
	address := server.endpoint
	testing.expect_value(t, address.address, net.Address(net.IP4_Loopback))
	testing.expect_value(t, address.port, int(u16(server.endpoint.port)))

	port := fmt.tprintf("%d", u16(server.endpoint.port))
	base := mock_server_base_url(server)
	defer delete(base)
	testing.expect_value(t, base, strings.concatenate({"http://127.0.0.1:", port}, context.temp_allocator))
	url := mock_server_url(server, "/style.json")
	defer delete(url)
	testing.expect_value(
		t,
		url,
		strings.concatenate({"http://127.0.0.1:", port, "/style.json"}, context.temp_allocator),
	)
	testing.expect_value(
		t,
		net.endpoint_to_string(address, context.temp_allocator),
		strings.concatenate({"127.0.0.1:", port}, context.temp_allocator),
	)
}

// Connections come and go; the server joins the threads of those that ended
// (the tracking allocator and `mock_server_destroy` see the rest).
@(test)
port__httpmock__many_short_connections_are_served_and_reaped :: proc(t: ^testing.T) {
	testkit.begin(t)
	server, server_started := start(t)
	if !server_started {
		return
	}
	defer mock_server_destroy(server)
	m := mock_server_mock(server, {path = "/n"}, {status = 200})
	for _ in 0 ..< 64 {
		if !testing.expect_value(t, get_status(t, server, "/n"), 200) {
			return
		}
	}
	mock_assert_calls(t, m, 64)
}

@(test)
port__httpmock__destroy_accepts_nil :: proc(t: ^testing.T) {
	testkit.begin(t)
	mock_server_destroy(nil)
}

@(test)
port__start_error__is_nil_only_without_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	err: Start_Error = net.Network_Error(net.Create_Socket_Error.Network_Unreachable)
	testing.expect(t, err != nil)
	err = posix.Errno.EPERM
	testing.expect(t, err != nil)
	err = net.Network_Error(nil)
	testing.expect(t, err == nil)
	err = posix.Errno.NONE
	testing.expect(t, err == nil)
}
