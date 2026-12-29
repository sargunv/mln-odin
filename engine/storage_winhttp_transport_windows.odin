package mln_engine

import "core:slice"
import "core:strings"
import "core:sync"
import win32 "core:sys/windows"

import "mln:support"
import "mln:sys/platform"
import "mln:sys/winhttp"

// WinHTTP as the `Http_Transport` on Windows: SChannel with the system's
// certificates, HTTP/2, and connections that race a host's addresses (Happy
// Eyeballs). The proxy is that of the environment (`ALL_PROXY`, `HTTPS_PROXY`,
// `HTTP_PROXY`, `NO_PROXY`), else the one in the system's settings.
//
// WinHTTP calls back on its own threads (`on_status`). They only pass on what
// happened, to the transport's thread, which makes every call to WinHTTP, one
// after the other for each transfer, and calls `transfer_request_finish`.
//
// It follows redirects itself, building each request anew
// (`build_request_headers`), and without the host's headers
// (`Transfer_Request.headers`) once a redirect leaves their origin.

@(private = "file")
IDLE_TIMEOUT_MS :: IDLE_TIMEOUT_SECONDS * 1000

// The room for data that a read of a body's part has at least, and the most that a
// `Content-Length` makes room for ahead of the data.
@(private = "file")
MINIMUM_READ :: 16 * 1024
@(private = "file")
MAXIMUM_READ_AHEAD :: 16 * 1024 * 1024

// The platform's transport, whose requests send `user_agent`, which it copies,
// by default: a strong reference to memory from `support.process_allocator()`, to
// release with `http_transport_release`.
@(private, require_results)
default_transport :: proc(user_agent: string) -> ^Http_Transport {
	return threaded_transport_create(user_agent, transfers_run)
}

// One request's transfer. Only the thread uses it, but for `transfers`, which
// WinHTTP's threads read. WinHTTP knows its address and, during a read, that of its
// body's memory, until its handle's last callback, `HANDLE_CLOSING`.
@(private = "file")
Win_Http_Transfer :: struct {
	transfers:    ^Win_Http_Transfers, // Borrowed: valid while the thread runs.
	id:           u64,
	request:      Transfer_Request, // Owned.
	// Whether `request` is finished or dropped, and the transfer is freed once
	// WinHTTP lets go of it.
	ended:        bool,
	connection:   winhttp.Handle, // Owned.
	handle:       winhttp.Handle, // Owned. nil once it is being closed.
	url:          string, // Owned. That of the last redirect.
	// Whether it left the origin that the host's headers are for.
	cross_origin: bool,
	redirects:    int,
	// Of the last response.
	status:       i64,
	headers:      Http_Headers, // Owned.
	// The body's, if the response names it. WinHTTP takes it out of the headers of a
	// body that it decodes.
	length:       Maybe(int),
	body:         [dynamic]u8, // Owned.
}

// What WinHTTP told of a transfer.
@(private = "file")
Win_Http_Event :: struct {
	transfer: ^Win_Http_Transfer,
	status:   winhttp.Callback_Status,
	length:   u32, // of the data, for `READ_COMPLETE`
	error:    winhttp.Error, // for `REQUEST_ERROR`
}

// The transfers of the thread.
@(private = "file")
Win_Http_Transfers :: struct {
	shared:  ^Transfer_Queue, // Borrowed: valid while the thread runs.
	wake:    sync.Cond, // Signalled for `events`, and for what `shared` has.
	events:  [dynamic]Win_Http_Event, // guarded by shared.mutex. Owned.
	api:     ^winhttp.Api,
	session: winhttp.Handle, // Owned.
	// Whether the transport is destroyed, and the thread ends with its last transfer.
	ending:  bool,
	active:  map[u64]^Win_Http_Transfer, // Owned, with the transfers.
}

// The thread: runs the requests of `shared` until its transport is destroyed.
@(private = "file")
transfers_run :: proc(shared: ^Transfer_Queue) {
	self := Win_Http_Transfers {
		shared = shared,
		events = make([dynamic]Win_Http_Event),
		active = make(map[u64]^Win_Http_Transfer),
	}
	problem: string
	self.api, problem = winhttp.load()
	if self.api != nil {
		self.session = session_open(self.api)
		if self.session == nil {
			problem = winhttp.error_text(last_error())
		}
	}
	if problem != "" {
		problem = strings.concatenate(
			{"HTTP requests need WinHTTP, which can't be used: ", problem},
			context.temp_allocator,
		)
		support.log_event(.Error, LOG_TARGET_HTTP_REQUEST, "HTTP requests need WinHTTP", {"error", problem})
	} else {
		transfer_queue_set_waker(shared, proc(waker: rawptr) {
				sync.cond_signal(&(^Win_Http_Transfers)(waker).wake)
			}, &self)
		for win_http_transfers_step(&self) {
			free_all(context.temp_allocator)
		}
	}

	transfer_queue_refuse(shared, problem)
	delete(self.active)
	delete(self.events)
	if self.session != nil {
		self.api.CloseHandle(self.session)
	}
	transfer_queue_end(shared)
}

// The error of the call to WinHTTP that failed last.
@(private = "file", require_results)
last_error :: proc() -> winhttp.Error {
	return winhttp.Error(win32.GetLastError())
}

// A session, which keeps the connections that its requests leave open; nil when
// WinHTTP can't make one (`last_error`).
@(private = "file", require_results)
session_open :: proc(api: ^winhttp.Api) -> winhttp.Handle {
	// A request names the user agent itself.
	session: winhttp.Handle
	if proxy, bypass, ok := environment_proxy(environment_variable); ok {
		session = api.Open(
			nil,
			.NAMED_PROXY,
			win32.utf8_to_wstring(proxy, context.temp_allocator),
			win32.utf8_to_wstring(bypass, context.temp_allocator) if bypass != "" else nil,
			winhttp.FLAG_ASYNC,
		)
	} else {
		session = api.Open(nil, .AUTOMATIC_PROXY, nil, nil, winhttp.FLAG_ASYNC)
	}
	if session == nil {
		return nil
	}
	api.SetTimeouts(session, IDLE_TIMEOUT_MS, IDLE_TIMEOUT_MS, IDLE_TIMEOUT_MS, IDLE_TIMEOUT_MS)
	set_option(api, session, .RECEIVE_RESPONSE_TIMEOUT, u32(IDLE_TIMEOUT_MS))
	// An older Windows lacks these, and does without.
	set_option(api, session, .ENABLE_HTTP_PROTOCOL, u32(winhttp.PROTOCOL_FLAG_HTTP2))
	set_option(api, session, .IPV6_FAST_FALLBACK, win32.TRUE)
	return session
}

@(private = "file")
set_option :: proc(api: ^winhttp.Api, handle: winhttp.Handle, option: winhttp.Option, value: $T) -> (ok: bool) {
	value := value
	return bool(api.SetOption(handle, option, &value, size_of(value)))
}

@(private = "file")
environment_variable :: proc(name: string) -> string {
	return platform.environment_lookup(name, context.temp_allocator) or_else ""
}

// The HTTP proxy that the environment names, and the hosts to reach without it, as
// WinHTTP takes them, in temp memory: `proxy.example:8080` and
// `localhost;*.example.com`. Not ok without one. It has no user name and password,
// which are left out where the environment has them.
@(private, require_results)
environment_proxy :: proc(variable: proc(name: string) -> string) -> (proxy, bypass: string, ok: bool) {
	// Windows looks a variable up in any letter case.
	for name in ([?]string{"ALL_PROXY", "HTTPS_PROXY", "HTTP_PROXY"}) {
		value := support.trim(variable(name))
		scheme, rest, has_scheme := support.split_once(value, "://")
		if !has_scheme {
			rest = value
		} else if !support.eq_ignore_ascii_case(scheme, "http") {
			// WinHTTP has no SOCKS, and no TLS to the proxy itself.
			continue
		}
		if end := strings.index_any(rest, "/?#"); end >= 0 {
			rest = rest[:end]
		}
		if _, host, has_user := support.rsplit_once(rest, "@"); has_user {
			rest = host
		}
		if rest == "" {
			continue
		}
		hosts := make([dynamic]string, context.temp_allocator)
		for name_ in strings.split(variable("NO_PROXY"), ",", context.temp_allocator) {
			host := support.trim(name_)
			if strings.has_prefix(host, ".") {
				host = strings.concatenate({"*", host}, context.temp_allocator)
			}
			if host != "" {
				append(&hosts, host)
			}
		}
		return rest, strings.join(hosts[:], ";", context.temp_allocator), true
	}
	return
}

// Passes on what WinHTTP says of a transfer, on one of its threads or, from inside
// a call, on the transport's.
@(private = "file")
on_status :: proc "system" (
	handle: winhttp.Handle,
	user: uintptr,
	status: winhttp.Callback_Status,
	information: rawptr,
	length: u32,
) {
	#partial switch status {
	case .HANDLE_CLOSING, .HEADERS_AVAILABLE, .READ_COMPLETE, .REQUEST_ERROR, .SENDREQUEST_COMPLETE:
	case:
		return
	}
	context = support.thread_context(support.process_allocator())
	event := Win_Http_Event {
		transfer = (^Win_Http_Transfer)(user),
		status   = status,
		length   = length,
	}
	if status == .REQUEST_ERROR {
		event.error = (^winhttp.Async_Result)(information).dwError
	}
	transfers := event.transfer.transfers
	// Signals with the lock held: without it, the last event could have ended the
	// thread, and `transfers` with it.
	sync.guard(&transfers.shared.mutex)
	append(&transfers.events, event)
	sync.cond_signal(&transfers.wake)
}

// Waits for something to do, and does it. Returns false once the transport is
// destroyed and WinHTTP has let go of every transfer.
@(private = "file", require_results)
win_http_transfers_step :: proc(self: ^Win_Http_Transfers) -> (more: bool) {
	requests: []Queued_Transfer
	cancelled: []u64
	events: []Win_Http_Event
	stopping: bool
	{
		sync.guard(&self.shared.mutex)
		for {
			stopping = self.shared.stopping
			requests, cancelled = transfer_queue_take(self.shared)
			events = slice.clone(self.events[:], context.temp_allocator)
			clear(&self.events)
			if len(requests) + len(cancelled) + len(events) > 0 || stopping != self.ending {
				break
			}
			sync.cond_wait(&self.wake, &self.shared.mutex)
		}
	}
	for &queued in requests {
		if stopping || transfer_request_is_cancelled(&queued.request) {
			transfer_request_destroy(&queued.request)
		} else {
			win_http_transfers_add(self, queued.id, queued.request)
		}
	}
	for id in cancelled {
		if transfer, found := self.active[id]; found {
			win_http_transfer_drop(self, transfer)
		}
	}
	for event in events {
		win_http_transfer_handle(self, event)
	}
	if stopping && !self.ending {
		self.ending = true
		transfers, _ := slice.map_values(self.active, context.temp_allocator)
		for transfer in transfers {
			win_http_transfer_drop(self, transfer)
		}
	}
	return !self.ending || len(self.active) > 0
}

// Starts the transfer of `request`, which it takes ownership of.
@(private = "file")
win_http_transfers_add :: proc(self: ^Win_Http_Transfers, id: u64, request: Transfer_Request) {
	transfer := new(Win_Http_Transfer)
	transfer^ = {
		transfers = self,
		id        = id,
		request   = request,
		url       = strings.clone(request.resource.url),
		headers   = make(Http_Headers),
		body      = make([dynamic]u8),
	}
	self.active[id] = transfer
	win_http_transfer_send(self, transfer)
}

// Lets go of WinHTTP's handles, whose last event goes on with the transfer: frees
// it once it has ended, or else sends its next request.
@(private = "file")
win_http_transfer_close :: proc(self: ^Win_Http_Transfers, transfer: ^Win_Http_Transfer) {
	if transfer.handle != nil {
		handle := transfer.handle
		transfer.handle = nil
		self.api.CloseHandle(handle)
	}
}

// Takes the transfer's request, which ends now, and lets go of the rest.
@(private = "file", require_results)
win_http_transfer_end :: proc(self: ^Win_Http_Transfers, transfer: ^Win_Http_Transfer) -> Transfer_Request {
	request := transfer.request
	transfer.request = {}
	transfer.ended = true
	if transfer.handle != nil {
		win_http_transfer_close(self, transfer)
	} else if transfer.connection == nil {
		win_http_transfer_free(self, transfer)
	}
	return request
}

// Frees the transfer, whose handles are closed.
@(private = "file")
win_http_transfer_free :: proc(self: ^Win_Http_Transfers, transfer: ^Win_Http_Transfer) {
	delete_key(&self.active, transfer.id)
	delete(transfer.url)
	http_headers_destroy(&transfer.headers, context.allocator)
	delete(transfer.body)
	free(transfer)
}

// Ends the transfer; its request ends without a response, if it still has it.
@(private = "file")
win_http_transfer_drop :: proc(self: ^Win_Http_Transfers, transfer: ^Win_Http_Transfer) {
	if !transfer.ended {
		request := win_http_transfer_end(self, transfer)
		transfer_request_destroy(&request)
	}
}

// Ends the transfer with an error, which is borrowed.
@(private = "file")
win_http_transfer_fail :: proc(self: ^Win_Http_Transfers, transfer: ^Win_Http_Transfer, err: Resource_Error) {
	transfer_request_finish(win_http_transfer_end(self, transfer), {err = err})
}

// Ends the transfer with WinHTTP's `error`, for a call that failed that of
// `last_error`.
@(private = "file")
win_http_transfer_fail_with :: proc(self: ^Win_Http_Transfers, transfer: ^Win_Http_Transfer, error: winhttp.Error) {
	win_http_transfer_fail(self, transfer, resource_error_make(reason(error), winhttp.error_text(error)))
}

// Connection failures: the host wasn't found, or the connection failed, timed out
// or broke.
@(private = "file", require_results)
reason :: proc(error: winhttp.Error) -> Reason {
	#partial switch error {
	case .TIMEOUT, .NAME_NOT_RESOLVED, .CANNOT_CONNECT, .CONNECTION_ERROR, .INVALID_SERVER_RESPONSE:
		return .Connection
	}
	return .Other
}

// Sends the request for `transfer.url`.
@(private = "file")
win_http_transfer_send :: proc(self: ^Win_Http_Transfers, transfer: ^Win_Http_Transfer) {
	api := self.api
	host_headers := transfer.request.headers[:] if !transfer.cross_origin else {}
	headers, headers_ok := header_lines(
		build_request_headers(
			&transfer.request.resource,
			host_headers,
			self.shared.user_agent,
			context.temp_allocator,
		)[:],
	)
	if !headers_ok {
		win_http_transfer_fail(self, transfer, resource_error_make(.Other, "Invalid HTTP request header"))
		return
	}
	url := string(sendable_url(transfer.url))
	scheme, host, port, url_ok := url_origin(url)
	if !url_ok {
		win_http_transfer_fail(self, transfer, resource_error_make(.Other, "Invalid URL"))
		return
	}

	// The body of a response before this one has nobody to read it.
	transfer.status = 0
	http_headers_destroy(&transfer.headers, context.allocator)
	transfer.headers = make(Http_Headers)
	transfer.length = nil
	clear(&transfer.body)

	if strings.contains_rune(host, ':') {
		// WinHTTP takes an IPv6 address as a URL has it.
		host = strings.concatenate({"[", host, "]"}, context.temp_allocator)
	}
	transfer.connection = api.Connect(self.session, win32.utf8_to_wstring(host, context.temp_allocator), port, 0)
	if transfer.connection == nil {
		win_http_transfer_fail_with(self, transfer, last_error())
		return
	}
	handle := api.OpenRequest(
		transfer.connection,
		"GET",
		win32.utf8_to_wstring(request_target(url), context.temp_allocator),
		nil,
		nil,
		nil,
		winhttp.FLAG_ESCAPE_DISABLE |
		winhttp.FLAG_ESCAPE_DISABLE_QUERY |
		(winhttp.FLAG_SECURE if scheme == "https" else 0),
	)
	// From here on the handle's last callback frees the transfer.
	COMPLETIONS :: winhttp.CALLBACK_FLAG_ALL_COMPLETIONS | winhttp.CALLBACK_FLAG_HANDLES
	if handle == nil ||
	   !set_option(api, handle, .CONTEXT_VALUE, uintptr(transfer)) ||
	   api.SetStatusCallback(handle, on_status, COMPLETIONS, 0) == transmute(winhttp.Status_Callback)~uintptr(0) {
		error := last_error()
		if handle != nil {
			api.CloseHandle(handle)
		}
		api.CloseHandle(transfer.connection)
		transfer.connection = nil
		win_http_transfer_fail_with(self, transfer, error)
		return
	}
	transfer.handle = handle

	// Without authentication Windows doesn't sign the user in to a server or proxy.
	DISABLED :: winhttp.DISABLE_COOKIES | winhttp.DISABLE_REDIRECTS | winhttp.DISABLE_AUTHENTICATION
	set_option(api, handle, .DISABLE_FEATURE, u32(DISABLED))
	if scheme == "https" {
		// A server that asks for a client's certificate goes on without one.
		api.SetOption(handle, .CLIENT_CERT_CONTEXT, nil, 0)
	}
	if transfer.request.resource.data_range == nil {
		// Asks for gzip and decodes it. A range asks for the identity encoding.
		set_option(api, handle, .DECOMPRESSION, u32(winhttp.DECOMPRESSION_FLAG_GZIP))
	}
	if len(headers) > 0 &&
	   !api.AddRequestHeaders(handle, raw_data(headers), u32(len(headers)), winhttp.ADDREQ_FLAG_ADD) {
		win_http_transfer_fail_with(self, transfer, last_error())
		return
	}
	win_http_transfer_submit(self, transfer)
}

// Sends the request that the transfer's handle has.
@(private = "file")
win_http_transfer_submit :: proc(self: ^Win_Http_Transfers, transfer: ^Win_Http_Transfer) {
	if !self.api.SendRequest(transfer.handle, nil, 0, nil, 0, 0, uintptr(transfer)) {
		if error := last_error(); error != .IO_PENDING {
			win_http_transfer_fail_with(self, transfer, error)
		}
	}
}

// The path and query of the absolute `url`, as a request names them, in temp
// memory.
@(private, require_results)
request_target :: proc(url: string) -> string {
	_, rest, _ := support.split_once(url, "://")
	target, _, _ := support.split_once(rest, "#")
	start := strings.index_any(target, "/?")
	if start < 0 {
		return "/"
	}
	target = target[start:]
	return target if target[0] == '/' else strings.concatenate({"/", target}, context.temp_allocator)
}

// `headers` as the lines of a request's head, in temp memory. Not ok when one can't
// be sent.
@(private = "file", require_results)
header_lines :: proc(headers: []Http_Headers_Header) -> (lines: []u16, ok: bool) {
	text := make([dynamic]u16, context.temp_allocator)
	for header in headers {
		header_is_sendable(header) or_return
		for part in ([?]string{header.name, ": ", header.value, "\r\n"}) {
			for byte_ in transmute([]u8)part {
				append(&text, u16(byte_))
			}
		}
	}
	return text[:], true
}

// Goes on with a transfer after what WinHTTP says of it.
@(private = "file")
win_http_transfer_handle :: proc(self: ^Win_Http_Transfers, event: Win_Http_Event) {
	transfer := event.transfer
	if event.status == .HANDLE_CLOSING {
		self.api.CloseHandle(transfer.connection)
		transfer.connection = nil
		if transfer.ended {
			win_http_transfer_free(self, transfer)
		} else {
			// It follows a redirect.
			win_http_transfer_send(self, transfer)
		}
		return
	}
	if transfer.handle == nil {
		return
	}
	#partial switch event.status {
	case .SENDREQUEST_COMPLETE:
		if !self.api.ReceiveResponse(transfer.handle, nil) {
			win_http_transfer_fail_with(self, transfer, last_error())
		}
	case .HEADERS_AVAILABLE:
		win_http_transfer_take_head(self, transfer)
	case .READ_COMPLETE:
		if event.length == 0 {
			win_http_transfer_done(self, transfer)
			return
		}
		if reads_body(transfer) {
			// The data is there already.
			non_zero_resize(&transfer.body, len(transfer.body) + int(event.length))
		}
		win_http_transfer_read(self, transfer)
	case .REQUEST_ERROR:
		switch {
		case event.error == .RESEND_REQUEST && transfer.redirects < MAXIMUM_REDIRECTS:
			transfer.redirects += 1
			win_http_transfer_submit(self, transfer)
		case transfer.status != 0 && !reads_body(transfer):
			// Only a body that is read has to arrive.
			win_http_transfer_done(self, transfer)
		case:
			win_http_transfer_fail_with(self, transfer, event.error)
		}
	}
}

// Whether the response's body is kept: only that of a 200 or a 206.
@(private = "file", require_results)
reads_body :: proc(transfer: ^Win_Http_Transfer) -> bool {
	return transfer.status == 200 || transfer.status == 206
}

// Takes the response's status and headers, and starts to read its body, or follows
// its redirect.
@(private = "file")
win_http_transfer_take_head :: proc(self: ^Win_Http_Transfers, transfer: ^Win_Http_Transfer) {
	status: u32
	size := u32(size_of(status))
	if !self.api.QueryHeaders(
		transfer.handle,
		winhttp.QUERY_STATUS_CODE | winhttp.QUERY_FLAG_NUMBER,
		nil,
		&status,
		&size,
		nil,
	) {
		win_http_transfer_fail_with(self, transfer, last_error())
		return
	}
	transfer.status = i64(status)
	head, head_ok := raw_head(self.api, transfer.handle)
	if !head_ok {
		win_http_transfer_fail_with(self, transfer, last_error())
		return
	}
	// The first line is the status.
	_, rest, _ := support.split_once(head, "\r\n")
	for line in strings.split(rest, "\r\n", context.temp_allocator) {
		name, value := support.split_once(line, ":") or_continue
		value = strings.trim(value, " \t")
		if support.eq_ignore_ascii_case(name, "content-length") {
			if length, valid := support.parse_int(int, value); valid && length >= 0 {
				transfer.length = length
			}
		}
		append(&transfer.headers, Http_Headers_Header{strings.clone(name), strings.clone(value)})
	}

	if range_ignored(&transfer.request.resource, transfer.status) {
		win_http_transfer_fail(self, transfer, range_not_supported_error())
		return
	}
	if length, named := transfer.length.?; named && reads_body(transfer) {
		// And one byte, so that the read that finds the end has room. Without
		// memory for it, a later read fails.
		_ = body_try_reserve(&transfer.body, min(length, MAXIMUM_READ_AHEAD) + 1)
	}
	win_http_transfer_read(self, transfer)
}

// The status line and headers of the response, in temp memory. Not ok when WinHTTP
// doesn't give them (`last_error`).
@(private = "file", require_results)
raw_head :: proc(api: ^winhttp.Api, handle: winhttp.Handle) -> (head: string, ok: bool) {
	size: u32
	api.QueryHeaders(handle, winhttp.QUERY_RAW_HEADERS_CRLF, nil, nil, &size, nil)
	wide := make([]u16, size / size_of(u16) + 1, context.temp_allocator)
	if !api.QueryHeaders(handle, winhttp.QUERY_RAW_HEADERS_CRLF, nil, raw_data(wide), &size, nil) {
		return
	}
	head, _ = win32.utf16_to_utf8(wide[:size / size_of(u16)], context.temp_allocator)
	return head, true
}

// Reads the next part of the body behind what it has, or over it when it isn't
// kept.
@(private = "file")
win_http_transfer_read :: proc(self: ^Win_Http_Transfers, transfer: ^Win_Http_Transfer) {
	body := &transfer.body
	if len(body) == cap(body) && !body_try_reserve(body, MINIMUM_READ) {
		win_http_transfer_fail(self, transfer, resource_error_make(.Other, "Out of memory reading HTTP response"))
		return
	}
	room := u32(min(cap(body) - len(body), int(max(i32))))
	if !self.api.ReadData(transfer.handle, raw_data(body^)[len(body):], room, nil) {
		win_http_transfer_fail_with(self, transfer, last_error())
	}
}

// The whole response is there: follows its redirect, or finishes its request.
@(private = "file")
win_http_transfer_done :: proc(self: ^Win_Http_Transfers, transfer: ^Win_Http_Transfer) {
	if next, ok := redirect_target(transfer.url, transfer.status, transfer.headers[:]); ok {
		if transfer.redirects == MAXIMUM_REDIRECTS {
			win_http_transfer_fail(self, transfer, resource_error_make(.Other, "Too many redirects"))
			return
		}
		transfer.redirects += 1
		// It stays so when a later redirect goes back.
		transfer.cross_origin ||= !same_origin(transfer.url, next)
		delete(transfer.url)
		transfer.url = strings.clone(next)
		win_http_transfer_close(self, transfer)
		return
	}
	if length, named := transfer.length.?; named && reads_body(transfer) && len(transfer.body) < length {
		// WinHTTP takes the end of the connection for that of the body.
		win_http_transfer_fail_with(self, transfer, .CONNECTION_ERROR)
		return
	}
	response := Raw_Response {
		status = transfer.status,
		headers = transfer.headers,
		body = {value = transfer.body},
		allocator = context.allocator,
	}
	transfer.headers, transfer.body = {}, {}
	transfer_request_finish(win_http_transfer_end(self, transfer), {value = response})
}
