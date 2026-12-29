package mln_third_party_httpmock

import "base:runtime"
import "core:fmt"
import "core:net"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:sys/posix" // lint: system-import (a server for tests)
import "core:time"

import "mln:support"

// One accepted connection and the thread that serves it.
@(private)
Connection :: struct {
	// Borrowed: valid until `mock_server_destroy`, which joins this thread
	// before it frees the server.
	server:   ^Mock_Server,
	socket:   net.TCP_Socket, // Owned; closed by the connection's thread.
	thread:   posix.pthread_t,
	closed:   bool, // guarded by server.mutex
	// Set as the thread's last act on the connection; the accepting thread
	// then joins and frees it.
	finished: bool, // atomic
}

// A request head, parsed. Reused across a connection's requests.
@(private)
Request :: struct {
	// The strings below and in `headers` are Borrowed: valid until the
	// connection drops the request's bytes from its buffer.
	method:       string,
	path:         string,
	query:        string,
	headers:      [dynamic]Header, // Owned array.
	// Decoded from `query`. Owned: the array and every string.
	query_params: [dynamic]Query_Param,
	body_length:  int,
	chunked:      bool,
	keep_alive:   bool,
}

// The longest request head the server reads; a longer one ends the
// connection.
@(private = "file")
MAX_HEAD_LENGTH :: 64 * 1024

// The longest request body the server reads and discards.
@(private = "file")
MAX_BODY_LENGTH :: 16 * 1024 * 1024

// The answer to a request that no mock matches.
@(private = "file")
NOT_FOUND_BODY :: `{"message":"Request did not match any route or mock"}`

@(private = "file", rodata)
not_found_headers := [1]Header{{"content-type", "application/json"}}

// The accepting thread's entry.
@(private)
accept_entry :: proc "c" (arg: rawptr) -> rawptr {
	server := (^Mock_Server)(arg)
	context = support.thread_context(server.allocator)
	defer support.run_thread_destructors()
	defer runtime.free_all(context.temp_allocator)
	support.autorelease_scope()
	accept_loop(server)
	return nil
}

// Accepts connections until `mock_server_destroy` wakes it.
@(private = "file")
accept_loop :: proc(server: ^Mock_Server) {
	for {
		fds := [2]posix.pollfd{{fd = server.wake[0], events = {.IN}}, {fd = posix.FD(server.listener), events = {.IN}}}
		if posix.poll(raw_data(fds[:]), 2, -1) <= 0 {
			continue // interrupted
		}
		if fds[0].revents != {} {
			return
		}
		client, _, err := net.accept_tcp(server.listener)
		if err != nil {
			continue // the client hung up before the accept
		}
		// An accepted socket inherits the listener's O_NONBLOCK on macOS; the
		// connection's thread blocks in its sends.
		if net.set_blocking(client, true) != nil {
			net.close(client)
			continue
		}
		connection_start(server, client)
	}
}

// Takes ownership of `client` and serves it on a thread of its own.
@(private = "file")
connection_start :: proc(server: ^Mock_Server, client: net.TCP_Socket) {
	sync.mutex_lock(&server.mutex)
	defer sync.mutex_unlock(&server.mutex)
	if server.stopping {
		net.close(client)
		return
	}
	connections_reap(server)
	c := new(Connection, server.allocator)
	c^ = Connection {
		server = server,
		socket = client,
	}
	if posix.pthread_create(&c.thread, nil, connection_entry, c) != .NONE {
		net.close(client)
		free(c, server.allocator)
		return
	}
	append(&server.connections, c)
}

// Joins and frees the connections whose threads are done with them. Called
// with server.mutex held, which a finished thread no longer takes.
@(private = "file")
connections_reap :: proc(server: ^Mock_Server) {
	for i := 0; i < len(server.connections); {
		c := server.connections[i]
		if !sync.atomic_load_explicit(&c.finished, .Acquire) {
			i += 1
			continue
		}
		posix.pthread_join(c.thread, nil)
		free(c, server.allocator)
		unordered_remove(&server.connections, i)
	}
}

// A connection thread's entry.
@(private = "file")
connection_entry :: proc "c" (arg: rawptr) -> rawptr {
	c := (^Connection)(arg)
	context = support.thread_context(c.server.allocator)
	defer support.run_thread_destructors()
	defer runtime.free_all(context.temp_allocator)
	support.autorelease_scope()
	connection_serve(c)
	return nil
}

// Answers the connection's requests until it ends, then closes it.
@(private = "file")
connection_serve :: proc(c_: ^Connection) {
	server := c_.server
	buffer := make([dynamic]u8, server.allocator)
	request := Request {
		headers      = make([dynamic]Header, server.allocator),
		query_params = make([dynamic]Query_Param, server.allocator),
	}
	for connection_serve_request(c_, &buffer, &request) {
	}
	request_destroy(&request)
	delete(buffer)
	sync.mutex_lock(&server.mutex)
	c_.closed = true
	sync.mutex_unlock(&server.mutex)
	net.close(c_.socket)
	sync.atomic_store_explicit(&c_.finished, true, .Release)
}

// Reads, matches and answers one request. False when the connection ends.
@(private = "file")
connection_serve_request :: proc(c_: ^Connection, buffer: ^[dynamic]u8, request: ^Request) -> bool {
	head_end := read_head(c_, buffer) or_return
	if !request_parse(request, string(buffer[:head_end])) {
		write_status(c_, 400)
		return false
	}
	if request.chunked {
		// A chunked request body: no test sends one, so it isn't decoded.
		write_status(c_, 501)
		return false
	}
	if request.body_length > MAX_BODY_LENGTH {
		write_status(c_, 413)
		return false
	}
	end := head_end + len("\r\n\r\n") + request.body_length
	if len(buffer) < end {
		// Reading moves the buffer, which the parsed strings borrow: read the
		// body (which is discarded), then parse the head again.
		for len(buffer) < end {
			read_more(c_, buffer) or_return
		}
		request_parse(request, string(buffer[:head_end]))
	}
	m := server_match(c_.server, request)
	answered := respond(c_, request, m)
	remove_range(buffer, 0, end)
	return answered && request.keep_alive
}

// Waits out the mock's delay, then sends its response, or a 404 when no mock
// matched. False when the connection must end.
@(private = "file")
respond :: proc(c_: ^Connection, request: ^Request, m: ^Mock) -> bool {
	if m == nil {
		return write_response(c_, request, 404, not_found_headers[:], NOT_FOUND_BODY)
	}
	if m.response.delay > 0 && !wait_delay(c_, m.response.delay) {
		return false
	}
	status := m.response.status if m.response.status != 0 else 200
	return write_response(c_, request, status, m.response.headers, m.response.body)
}

// Waits `delay`; false, early, when the client closes the connection or the
// server stops.
// lint: clock (a mock response's delay is wall-clock time, as httpmock's tokio sleep is)
@(private = "file")
wait_delay :: proc(c_: ^Connection, delay: time.Duration) -> bool {
	start := time.tick_now()
	watch_client := true
	for {
		remaining := delay - time.tick_since(start)
		if remaining <= 0 {
			return true
		}
		// Rounded up, so the wait never ends early.
		ms := min(i64(remaining / time.Millisecond) + 1, i64(max(i32)))
		fds := [2]posix.pollfd{{fd = c_.server.wake[0], events = {.IN}}, {fd = posix.FD(c_.socket), events = {.IN}}}
		count: posix.nfds_t = 2 if watch_client else 1
		if posix.poll(raw_data(fds[:]), count, i32(ms)) <= 0 {
			continue
		}
		if fds[0].revents != {} {
			return false
		}
		if watch_client && fds[1].revents != {} {
			peek: [1]u8
			n := posix.recv(posix.FD(c_.socket), raw_data(peek[:]), 1, {.PEEK})
			if n == 0 || (n < 0 && posix.errno() != .EINTR) {
				return false
			}
			// A pipelined request, served after this one: stop watching the
			// socket, which stays readable, and wait out the delay.
			watch_client = n < 0
		}
	}
}

// Writes a response with no body other than the status, closing the
// connection after it.
@(private = "file")
write_status :: proc(c_: ^Connection, status: int) {
	request := Request {
		method = "GET",
	}
	write_response(c_, &request, status, nil, "")
}

// Sends the status line, `headers`, the `content-length`, `date` and
// `connection` headers the server adds, and `body`. False when the client is
// gone.
@(private = "file")
write_response :: proc(c_: ^Connection, request: ^Request, status: int, headers: []Header, body: string) -> bool {
	b := strings.builder_make(c_.server.allocator)
	defer strings.builder_destroy(&b)
	fmt.sbprintf(&b, "HTTP/1.1 %d %s\r\n", status, reason_phrase(status))
	has_length, has_date := false, false
	for h in headers {
		has_length ||= strings.equal_fold(h.name, "content-length")
		has_date ||= strings.equal_fold(h.name, "date")
		fmt.sbprintf(&b, "%s: %s\r\n", h.name, h.value)
	}
	bodiless := status < 200 || status == 204 || status == 304
	if !has_length && !bodiless {
		fmt.sbprintf(&b, "content-length: %d\r\n", len(body))
	}
	if !has_date {
		strings.write_string(&b, "date: ")
		write_http_date(&b, time.now()) // lint: clock (the Date header carries the wall-clock time, as hyper writes it)
		strings.write_string(&b, "\r\n")
	}
	if !request.keep_alive {
		strings.write_string(&b, "connection: close\r\n")
	}
	strings.write_string(&b, "\r\n")
	if !bodiless && !strings.equal_fold(request.method, "HEAD") {
		strings.write_string(&b, body)
	}
	_, err := net.send_tcp(c_.socket, b.buf[:])
	return err == nil
}

// Writes `t` as an IMF-fixdate (RFC 9110 §5.6.7): `Sun, 06 Nov 1994 08:49:37
// GMT`.
@(private)
write_http_date :: proc(b: ^strings.Builder, t: time.Time) {
	@(static, rodata)
	weekdays := [time.Weekday]string {
		.Sunday    = "Sun",
		.Monday    = "Mon",
		.Tuesday   = "Tue",
		.Wednesday = "Wed",
		.Thursday  = "Thu",
		.Friday    = "Fri",
		.Saturday  = "Sat",
	}
	@(static, rodata)
	months := [time.Month]string {
		.January   = "Jan",
		.February  = "Feb",
		.March     = "Mar",
		.April     = "Apr",
		.May       = "May",
		.June      = "Jun",
		.July      = "Jul",
		.August    = "Aug",
		.September = "Sep",
		.October   = "Oct",
		.November  = "Nov",
		.December  = "Dec",
	}
	year, month, day := time.date(t)
	hour, minute, second := time.clock_from_time(t)
	fmt.sbprintf(
		b,
		"%s, %02d %s %04d %02d:%02d:%02d GMT",
		weekdays[time.weekday(t)],
		day,
		months[month],
		year,
		hour,
		minute,
		second,
	)
}

// The canonical reason phrase of `status`, or "" for one without.
@(private = "file")
reason_phrase :: proc(status: int) -> string {
	switch status {
	case 100:
		return "Continue"
	case 101:
		return "Switching Protocols"
	case 200:
		return "OK"
	case 201:
		return "Created"
	case 202:
		return "Accepted"
	case 204:
		return "No Content"
	case 206:
		return "Partial Content"
	case 301:
		return "Moved Permanently"
	case 302:
		return "Found"
	case 303:
		return "See Other"
	case 304:
		return "Not Modified"
	case 307:
		return "Temporary Redirect"
	case 308:
		return "Permanent Redirect"
	case 400:
		return "Bad Request"
	case 401:
		return "Unauthorized"
	case 403:
		return "Forbidden"
	case 404:
		return "Not Found"
	case 408:
		return "Request Timeout"
	case 410:
		return "Gone"
	case 413:
		return "Payload Too Large"
	case 416:
		return "Range Not Satisfiable"
	case 429:
		return "Too Many Requests"
	case 500:
		return "Internal Server Error"
	case 501:
		return "Not Implemented"
	case 502:
		return "Bad Gateway"
	case 503:
		return "Service Unavailable"
	case 504:
		return "Gateway Timeout"
	}
	return ""
}

// Reads until `buffer` holds a whole request head; returns where it ends
// (the index of its blank line's `\r\n\r\n`).
@(private = "file")
read_head :: proc(c_: ^Connection, buffer: ^[dynamic]u8) -> (head_end: int, ok: bool) {
	for {
		if i := strings.index(string(buffer[:]), "\r\n\r\n"); i >= 0 {
			return i, true
		}
		if len(buffer) > MAX_HEAD_LENGTH {
			return 0, false
		}
		read_more(c_, buffer) or_return
	}
}

// Appends what the client sends next to `buffer`. False when the client has
// closed the connection or the server stops.
@(private = "file")
read_more :: proc(c_: ^Connection, buffer: ^[dynamic]u8) -> bool {
	for {
		fds := [2]posix.pollfd{{fd = c_.server.wake[0], events = {.IN}}, {fd = posix.FD(c_.socket), events = {.IN}}}
		if posix.poll(raw_data(fds[:]), 2, -1) <= 0 {
			continue // interrupted
		}
		if fds[0].revents != {} {
			return false
		}
		if fds[1].revents != {} {
			break
		}
	}
	chunk: [4096]u8
	n, err := net.recv_tcp(c_.socket, chunk[:])
	if err != nil || n == 0 {
		return false
	}
	append(buffer, ..chunk[:n])
	return true
}

// Parses a request head (without its blank line) into `r`, replacing what it
// held. False for a head that isn't HTTP/1.x.
@(private = "file")
request_parse :: proc(r: ^Request, head: string) -> bool {
	request_reset(r)
	rest := head
	line_end := strings.index(rest, "\r\n")
	line := rest if line_end < 0 else rest[:line_end]
	rest = "" if line_end < 0 else rest[line_end + 2:]

	// method SP request-target SP HTTP-version
	method_end := strings.index_byte(line, ' ')
	target_end := strings.last_index_byte(line, ' ')
	if method_end <= 0 || target_end <= method_end + 1 {
		return false
	}
	version := line[target_end + 1:]
	if !strings.has_prefix(version, "HTTP/1.") {
		return false
	}
	r.method = line[:method_end]
	target := line[method_end + 1:target_end]
	// An absolute-form target keeps only its path and query.
	if scheme_end := strings.index(target, "://"); scheme_end >= 0 && !strings.has_prefix(target, "/") {
		authority := target[scheme_end + 3:]
		slash := strings.index_byte(authority, '/')
		target = "/" if slash < 0 else authority[slash:]
	}
	if hash := strings.index_byte(target, '#'); hash >= 0 {
		target = target[:hash]
	}
	r.path = target
	if q := strings.index_byte(target, '?'); q >= 0 {
		r.path = target[:q]
		r.query = target[q + 1:]
	}
	// HTTP/1.1 keeps a connection open unless it asks to close; HTTP/1.0
	// closes it unless it asks to keep it.
	r.keep_alive = version != "HTTP/1.0"

	for len(rest) > 0 {
		field_end := strings.index(rest, "\r\n")
		field := rest if field_end < 0 else rest[:field_end]
		rest = "" if field_end < 0 else rest[field_end + 2:]
		colon := strings.index_byte(field, ':')
		if colon <= 0 || field[0] == ' ' || field[0] == '\t' {
			return false
		}
		name := field[:colon]
		if strings.contains_any(name, " \t") {
			return false
		}
		value := strings.trim(field[colon + 1:], " \t")
		append(&r.headers, Header{name, value})
		switch {
		case strings.equal_fold(name, "content-length"):
			length, ok := strconv.parse_int(value, 10)
			if !ok || length < 0 {
				return false
			}
			r.body_length = length
		case strings.equal_fold(name, "transfer-encoding"):
			r.chunked = true
		case strings.equal_fold(name, "connection"):
			options := value
			for option in strings.split_iterator(&options, ",") {
				token := strings.trim(option, " \t")
				if strings.equal_fold(token, "close") {
					r.keep_alive = false
				} else if strings.equal_fold(token, "keep-alive") {
					r.keep_alive = true
				}
			}
		}
	}
	form_urlencoded_parse(r.query, &r.query_params)
	return true
}

// Empties `r`, keeping its arrays.
@(private = "file")
request_reset :: proc(r: ^Request) {
	for p in r.query_params {
		delete(p.name, r.query_params.allocator)
		delete(p.value, r.query_params.allocator)
	}
	clear(&r.query_params)
	clear(&r.headers)
	r.method, r.path, r.query = "", "", ""
	r.body_length = 0
	r.chunked = false
	r.keep_alive = false
}

@(private = "file")
request_destroy :: proc(r: ^Request) {
	request_reset(r)
	delete(r.query_params)
	delete(r.headers)
	r^ = {}
}
