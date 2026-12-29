#+build !linux:android
package mln_engine

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:sys/posix"

import "mln:support"
import "mln:sys/curl"

// The system's libcurl as the `Http_Transport` on Linux: its TLS library with
// the system's certificates, a proxy from the environment (`HTTPS_PROXY`,
// `ALL_PROXY`, `NO_PROXY`, ...), HTTP/2, and connections that race a host's
// addresses (Happy Eyeballs).
//
// The transport's thread runs all its transfers, through libcurl's multi
// interface, and calls `transfer_request_finish`. `curl_multi_wakeup` wakes it.
//
// It follows redirects itself, building each request anew
// (`build_request_headers`), and without the host's headers
// (`Transfer_Request.headers`) once a redirect leaves their origin.

// The most connections at once, and the most that stay open for later requests:
// as many as the online file source's default maximum of concurrent requests, so
// that a burst of requests finds the connections that the last one opened.
@(private = "file")
MAXIMUM_CONNECTIONS :: DEFAULT_MAXIMUM_CONCURRENT_REQUESTS

// How long the thread sleeps when libcurl has nothing to wait for.
@(private = "file")
POLL_TIMEOUT_MS :: 60 * 60 * 1000

// The platform's transport, whose requests send `user_agent`, which it copies,
// by default: a strong reference to memory from `support.process_allocator()`, to
// release with `http_transport_release`.
@(private, require_results)
default_transport :: proc(user_agent: string) -> ^Http_Transport {
	return threaded_transport_create(user_agent, transfers_run)
}

// One request's transfer. Only the thread uses it.
@(private = "file")
Curl_Transfer :: struct {
	transfers:    ^Curl_Transfers, // Borrowed: valid while the thread runs.
	id:           u64,
	request:      Transfer_Request, // Owned.
	easy:         ^curl.Easy, // Owned.
	url:          string, // Owned. That of the last redirect.
	header_list:  ^curl.Slist, // Owned.
	// Whether it left the origin that the host's headers are for.
	cross_origin: bool,
	redirects:    int,
	// Of the last response.
	status:       i64,
	headers:      Http_Headers, // Owned.
	headers_done: bool,
	body:         [dynamic]u8, // Owned.
	// The error that the transfer ended itself for.
	rejected:     Resource_Error, // Owned: a clone; nil for none.
	error_buffer: [curl.ERROR_SIZE]u8,
}

// The transfers of the thread.
@(private = "file")
Curl_Transfers :: struct {
	shared: ^Transfer_Queue, // Borrowed: valid while the thread runs.
	api:    ^curl.Api,
	multi:  ^curl.Multi, // Owned.
	active: map[u64]^Curl_Transfer, // Owned, with the transfers.
	ctx:    runtime.Context, // The thread's, for libcurl's callbacks.
}

// The transfers, in temp memory: ending one takes it out of `active`.
@(private = "file", require_results)
curl_transfers_all :: proc(self: ^Curl_Transfers) -> []^Curl_Transfer {
	transfers, _ := slice.map_values(self.active, context.temp_allocator)
	return transfers
}

// Ends the transfer; its request ends without a response, if it still has it.
@(private = "file")
curl_transfer_free :: proc(self: ^Curl_Transfers, transfer: ^Curl_Transfer) {
	allocator := support.process_allocator()
	delete_key(&self.active, transfer.id)
	if transfer.easy != nil {
		self.api.multi_remove_handle(self.multi, transfer.easy)
		self.api.easy_cleanup(transfer.easy)
	}
	self.api.slist_free_all(transfer.header_list)
	delete(transfer.url, allocator)
	http_headers_destroy(&transfer.headers, allocator)
	delete(transfer.body)
	resource_error_destroy(&transfer.rejected, allocator)
	transfer_request_destroy(&transfer.request)
	free(transfer, allocator)
}

// The thread: runs the requests of `shared` until its transport is destroyed.
@(private = "file")
transfers_run :: proc(shared: ^Transfer_Queue) {
	// A connection that its server closed must not end the process. With
	// `NOSIGNAL`, libcurl leaves the signal to its caller.
	signals: posix.sigset_t
	posix.sigemptyset(&signals)
	posix.sigaddset(&signals, .SIGPIPE)
	posix.pthread_sigmask(.BLOCK, &signals, nil)

	self := Curl_Transfers {
		shared = shared,
		active = make(map[u64]^Curl_Transfer),
		ctx    = context,
	}
	problem: string
	self.api, problem = curl.load()
	if self.api != nil {
		self.multi = self.api.multi_init()
		if self.multi == nil {
			problem = "curl_multi_init failed"
		}
	}
	if self.multi == nil {
		problem = fmt.tprintf("HTTP requests need libcurl, which can't be used: %s", problem)
		support.log_event(.Error, LOG_TARGET_HTTP_REQUEST, "HTTP requests need libcurl", {"error", problem})
	} else {
		limit := c.long(MAXIMUM_CONNECTIONS)
		self.api.multi_setopt(self.multi, .MAXCONNECTS, limit)
		self.api.multi_setopt(self.multi, .MAX_TOTAL_CONNECTIONS, limit)
		transfer_queue_set_waker(shared, proc(waker: rawptr) {
				self := (^Curl_Transfers)(waker)
				self.api.multi_wakeup(self.multi)
			}, &self)
		for curl_transfers_step(&self) {
			free_all(context.temp_allocator)
		}
	}

	transfer_queue_refuse(shared, problem)
	for transfer in curl_transfers_all(&self) {
		curl_transfer_free(&self, transfer)
	}
	delete(self.active)
	if self.multi != nil {
		self.api.multi_cleanup(self.multi)
	}
	transfer_queue_end(shared)
}

// Takes what changed, runs the transfers as far as they get and waits for more.
// Returns false once the transport is destroyed.
@(private = "file", require_results)
curl_transfers_step :: proc(self: ^Curl_Transfers) -> (more: bool) {
	requests: []Queued_Transfer
	cancelled: []u64
	{
		sync.guard(&self.shared.mutex)
		if self.shared.stopping {
			return false
		}
		requests, cancelled = transfer_queue_take(self.shared)
	}
	for &queued in requests {
		if transfer_request_is_cancelled(&queued.request) {
			transfer_request_destroy(&queued.request)
		} else {
			curl_transfers_add(self, queued.id, queued.request)
		}
	}
	for id in cancelled {
		if transfer, found := self.active[id]; found {
			curl_transfer_free(self, transfer)
		}
	}

	running: c.int
	code := self.api.multi_perform(self.multi, &running)
	for {
		left: c.int
		message := self.api.multi_info_read(self.multi, &left)
		if message == nil {
			break
		}
		transfer: ^Curl_Transfer
		self.api.easy_getinfo(message.easy, .PRIVATE, &transfer)
		if message.kind == .DONE && transfer != nil {
			curl_transfer_done(self, transfer, message.data.result)
		}
	}
	if code == .OK {
		code = self.api.multi_poll(self.multi, nil, 0, POLL_TIMEOUT_MS, nil)
	}
	if code != .OK {
		// Out of memory, or a bug: no transfer goes on.
		message := string(self.api.multi_strerror(code))
		for transfer in curl_transfers_all(self) {
			curl_transfer_fail(self, transfer, resource_error_make(.Other, message))
		}
	}
	return true
}

// Starts the transfer of `request`, which it takes ownership of.
@(private = "file")
curl_transfers_add :: proc(self: ^Curl_Transfers, id: u64, request: Transfer_Request) {
	transfer := new(Curl_Transfer)
	transfer^ = {
		transfers = self,
		id        = id,
		request   = request,
		easy      = self.api.easy_init(),
		url       = strings.clone(request.resource.url),
		headers   = make(Http_Headers),
		body      = make([dynamic]u8),
	}
	self.active[id] = transfer
	easy, api := transfer.easy, self.api
	if easy == nil {
		curl_transfer_fail(self, transfer, resource_error_make(.Other, "Out of memory starting an HTTP request"))
		return
	}
	yes, idle := c.long(1), c.long(IDLE_TIMEOUT_SECONDS)
	api.easy_setopt(easy, .PRIVATE, rawptr(transfer))
	api.easy_setopt(easy, .ERRORBUFFER, &transfer.error_buffer[0])
	api.easy_setopt(easy, .NOSIGNAL, yes)
	api.easy_setopt(easy, .PROTOCOLS, c.long(curl.PROTOCOL_HTTP | curl.PROTOCOL_HTTPS))
	api.easy_setopt(easy, .CONNECTTIMEOUT, idle)
	api.easy_setopt(easy, .LOW_SPEED_TIME, idle)
	api.easy_setopt(easy, .LOW_SPEED_LIMIT, yes)
	// Ending a transfer doesn't wait for its name lookup.
	api.easy_setopt(easy, .QUICK_EXIT, yes)
	api.easy_setopt(easy, .SUPPRESS_CONNECT_HEADERS, yes)
	api.easy_setopt(easy, .HEADERFUNCTION, curl.Write_Function(curl_transfer_take_header))
	api.easy_setopt(easy, .HEADERDATA, rawptr(transfer))
	api.easy_setopt(easy, .WRITEFUNCTION, curl.Write_Function(curl_transfer_take_body))
	api.easy_setopt(easy, .WRITEDATA, rawptr(transfer))
	if transfer.request.resource.data_range == nil {
		// Decodes it, too. A range asks for the identity encoding.
		api.easy_setopt(easy, .ACCEPT_ENCODING, cstring("gzip"))
	}
	curl_transfer_send(self, transfer)
}

// Sends the request for `transfer.url`.
@(private = "file")
curl_transfer_send :: proc(self: ^Curl_Transfers, transfer: ^Curl_Transfer) {
	api := self.api
	host_headers := transfer.request.headers[:] if !transfer.cross_origin else {}
	headers := build_request_headers(
		&transfer.request.resource,
		host_headers,
		self.shared.user_agent,
		context.temp_allocator,
	)
	api.slist_free_all(transfer.header_list)
	transfer.header_list = nil
	for header in headers {
		if !header_is_sendable(header) {
			curl_transfer_fail(self, transfer, resource_error_make(.Other, "Invalid HTTP request header"))
			return
		}
		// `Name:` would leave the header out, and `Name;` sends it empty.
		line :=
			fmt.ctprintf("%s: %s", header.name, header.value) if header.value != "" else fmt.ctprintf("%s;", header.name)
		list := api.slist_append(transfer.header_list, line)
		if list == nil {
			curl_transfer_fail(self, transfer, resource_error_make(.Other, "Out of memory starting an HTTP request"))
			return
		}
		transfer.header_list = list
	}
	api.easy_setopt(transfer.easy, .HTTPHEADER, transfer.header_list)
	api.easy_setopt(transfer.easy, .URL, sendable_url(transfer.url))
	if code := api.multi_add_handle(self.multi, transfer.easy); code != .OK {
		message := string(api.multi_strerror(code))
		curl_transfer_fail(self, transfer, resource_error_make(.Other, message))
	}
}

// Takes one line of a response's head: its status line, a header or its end.
@(private = "file")
curl_transfer_take_header :: proc "c" (data: [^]u8, size, nmemb: c.size_t, user: rawptr) -> c.size_t {
	self := (^Curl_Transfer)(user)
	context = self.transfers.ctx
	length := size * nmemb
	line := strings.trim_right(string(data[:length]), "\r\n")
	if strings.has_prefix(line, "HTTP/") {
		// The head of the response, or of one before it, such as a 100.
		http_headers_clear(&self.headers)
		self.headers_done = false
		_, rest, _ := support.split_once(line, " ")
		code, _, _ := support.split_once(support.trim(rest), " ")
		self.status = support.parse_int(i64, code) or_else 0
	} else if line == "" {
		self.headers_done = true
	} else if name, value, ok := support.split_once(line, ":"); ok && !self.headers_done {
		allocator := support.process_allocator()
		append(
			&self.headers,
			Http_Headers_Header{strings.clone(name, allocator), strings.clone(strings.trim(value, " \t"), allocator)},
		)
	}
	return length
}

@(private = "file")
http_headers_clear :: proc(headers: ^Http_Headers) {
	allocator := support.process_allocator()
	http_headers_destroy(headers, allocator)
	headers^ = make(Http_Headers, allocator)
}

// Takes a part of the body, which only a 200 or a 206 keeps.
@(private = "file")
curl_transfer_take_body :: proc "c" (data: [^]u8, size, nmemb: c.size_t, user: rawptr) -> c.size_t {
	self := (^Curl_Transfer)(user)
	context = self.transfers.ctx
	length := size * nmemb
	if range_ignored(&self.request.resource, self.status) {
		self.rejected = resource_error_clone(range_not_supported_error(), support.process_allocator())
		return 0
	}
	if self.status != 200 && self.status != 206 {
		return length
	}
	if !body_try_reserve(&self.body, int(length)) {
		err := resource_error_make(.Other, "Out of memory reading HTTP response")
		self.rejected = resource_error_clone(err, support.process_allocator())
		return 0
	}
	append(&self.body, ..data[:length])
	return length
}

// Ends the transfer with an error, which is borrowed.
@(private = "file")
curl_transfer_fail :: proc(self: ^Curl_Transfers, transfer: ^Curl_Transfer, err: Resource_Error) {
	request := transfer.request
	transfer.request = {}
	curl_transfer_free(self, transfer)
	transfer_request_finish(request, {err = err})
}

// libcurl is done with the transfer: follows its redirect, or finishes its
// request.
@(private = "file")
curl_transfer_done :: proc(self: ^Curl_Transfers, transfer: ^Curl_Transfer, code: curl.Code) {
	if transfer.rejected != nil {
		err := resource_error_clone(transfer.rejected, context.temp_allocator)
		curl_transfer_fail(self, transfer, err)
		return
	}
	reads_body := transfer.status == 200 || transfer.status == 206
	// Only a body that is read has to arrive.
	if code != .OK && (reads_body || !transfer.headers_done) {
		curl_transfer_fail(self, transfer, transfer_error(self.api, transfer, code))
		return
	}
	if next, ok := redirect_target(transfer.url, transfer.status, transfer.headers[:]); ok {
		if transfer.redirects == MAXIMUM_REDIRECTS {
			curl_transfer_fail(self, transfer, resource_error_make(.Other, "Too many redirects"))
			return
		}
		transfer.redirects += 1
		// It stays so when a later redirect goes back.
		transfer.cross_origin ||= !same_origin(transfer.url, next)
		delete(transfer.url)
		transfer.url = strings.clone(next)
		transfer.status = 0
		http_headers_clear(&transfer.headers)
		transfer.headers_done = false
		self.api.multi_remove_handle(self.multi, transfer.easy)
		curl_transfer_send(self, transfer)
		return
	}
	response := Raw_Response {
		status = transfer.status,
		headers = transfer.headers,
		body = {value = transfer.body},
		allocator = support.process_allocator(),
	}
	request := transfer.request
	transfer.headers, transfer.body, transfer.request = {}, {}, {}
	curl_transfer_free(self, transfer)
	transfer_request_finish(request, {value = response})
}

// The error of a transfer that ended with `code`, in temp memory.
@(private = "file", require_results)
transfer_error :: proc(api: ^curl.Api, transfer: ^Curl_Transfer, code: curl.Code) -> Resource_Error {
	#partial switch code {
	case .URL_MALFORMAT:
		return resource_error_make(.Other, "Invalid URL")
	}
	message := string(cstring(&transfer.error_buffer[0]))
	if message == "" {
		message = string(api.easy_strerror(code))
	}
	return resource_error_make(reason(code), strings.clone(message, context.temp_allocator))
}

// Connection failures: the host wasn't found, or the connection failed, timed
// out or broke.
@(private = "file", require_results)
reason :: proc(code: curl.Code) -> Reason {
	#partial switch code {
	case .COULDNT_RESOLVE_PROXY,
	     .COULDNT_RESOLVE_HOST,
	     .COULDNT_CONNECT,
	     .HTTP2,
	     .PARTIAL_FILE,
	     .OPERATION_TIMEDOUT,
	     .SSL_CONNECT_ERROR,
	     .GOT_NOTHING,
	     .SEND_ERROR,
	     .RECV_ERROR,
	     .HTTP2_STREAM,
	     .HTTP3,
	     .QUIC_CONNECT_ERROR:
		return .Connection
	}
	return .Other
}
