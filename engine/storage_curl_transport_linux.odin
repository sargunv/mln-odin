#+build !linux:android
package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:c"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:time"

import "mln:support"
import "mln:sys/curl"
import "mln:sys/platform"

// The system's libcurl as the `Http_Transport` on Linux: its TLS library with
// the system's certificates, a proxy from the environment (`HTTPS_PROXY`,
// `ALL_PROXY`, `NO_PROXY`, ...), HTTP/2, and connections that race a host's
// addresses (Happy Eyeballs).
//
// One thread runs all transfers of a transport, through libcurl's multi
// interface, and calls `transfer_request_finish`. The first request starts it,
// and it loads libcurl: without one, each request fails with what is missing.
// `curl_multi_wakeup` tells it of a new request, of one that was dropped, whose
// transfer it ends at once, and of its own end.
//
// It follows redirects itself, building each request anew
// (`build_request_headers`), and without the host's headers
// (`Transfer_Request.headers`) once a redirect leaves their origin.

// Whether the library makes HTTP requests with this system's own transport.
HAS_HTTP_TRANSPORT :: true

// How long a transfer may go without receiving data, or a connection may take,
// before it fails with a timeout: bounds a stalled connection or handshake
// without capping a slow download that still progresses.
@(private = "file")
IDLE_TIMEOUT_SECONDS :: 30

// The most connections at once, and the most that stay open for later requests:
// as many as the online file source's default maximum of concurrent requests, so
// that a burst of requests finds the connections that the last one opened.
@(private = "file")
MAXIMUM_CONNECTIONS :: DEFAULT_MAXIMUM_CONCURRENT_REQUESTS

@(private = "file")
MAXIMUM_REDIRECTS :: 10

// How long destroying the transport waits for its thread, which only a
// callback, or a name lookup in an older libcurl, can hold up.
@(private = "file")
STOP_TIMEOUT :: 1 * time.Second

// How long the thread sleeps when libcurl has nothing to wait for.
@(private = "file")
POLL_TIMEOUT_MS :: 60 * 60 * 1000

// A request for the thread to start.
@(private = "file")
Queued :: struct {
	id:      u64,
	request: Transfer_Request, // Owned.
}

// What the transport, its thread and the cancel handlers of its requests share.
// Crosses threads.
@(private = "file")
Curl_Shared :: struct {
	using arc:  support.Arc,
	user_agent: string, // Owned.
	mutex:      sync.Mutex,
	changed:    sync.Cond, // Signalled when `ended` is set.
	queue:      [dynamic]Queued, // guarded by mutex. Owned.
	// The ids of the dropped requests, whose transfers may have ended.
	cancelled:  [dynamic]u64, // guarded by mutex. Owned.
	next_id:    u64, // guarded by mutex
	// The thread's, to wake it with; nil before it has one and after it ended.
	multi:      ^curl.Multi, // guarded by mutex
	api:        ^curl.Api, // guarded by mutex; set with `multi`
	started:    bool, // guarded by mutex
	stopping:   bool, // guarded by mutex
	ended:      bool, // guarded by mutex. The thread takes no more requests.
	// Why no request can be made, "" while they can. Owned.
	problem:    string, // guarded by mutex
}

@(private = "file")
curl_shared_destroy :: proc(self: ^Curl_Shared) {
	delete(self.user_agent, self.allocator)
	delete(self.problem, self.allocator)
	for &queued in self.queue {
		transfer_request_destroy(&queued.request)
	}
	delete(self.queue)
	delete(self.cancelled)
}

// Wakes the thread. The caller holds `self.mutex`.
@(private = "file")
curl_shared_wake :: proc(self: ^Curl_Shared) {
	if self.multi != nil {
		self.api.multi_wakeup(self.multi)
	}
}

// The transport. Destroying it ends its transfers, whose requests get no
// response, and waits up to `STOP_TIMEOUT` for its thread.
//
// Always behind an Arc, whose one count its interface,
// `&transport.http_transport`, shares. Crosses threads.
@(private = "file")
Curl_Transport :: struct {
	using arc:      support.Arc,
	http_transport: Http_Transport,
	shared:         ^Curl_Shared, // Strong.
	thread:         Join_Handle(struct {}), // guarded by shared.mutex. Owned.
}

@(private = "file", rodata)
curl_transport_vtable := Http_Transport_VTable {
	start = curl_transport_start,
}

// The platform's transport, whose requests send `user_agent`, which it copies,
// by default: a strong reference to memory from `support.process_allocator()`, to
// release with `http_transport_release`.
@(private, require_results)
default_transport :: proc(user_agent: string) -> ^Http_Transport {
	allocator := support.process_allocator()
	self := support.arc_create(
		Curl_Transport {
			shared = support.arc_create(
				Curl_Shared {
					user_agent = strings.clone(user_agent, allocator),
					queue = make([dynamic]Queued, allocator),
					cancelled = make([dynamic]u64, allocator),
				},
				curl_shared_destroy,
				allocator,
			),
		},
		curl_transport_destroy,
		allocator,
	)
	self.http_transport = {
		owner  = &self.arc,
		vtable = &curl_transport_vtable,
	}
	return &self.http_transport
}

@(private = "file")
curl_transport_destroy :: proc(self: ^Curl_Transport) {
	shared := self.shared
	sync.mutex_lock(&shared.mutex)
	shared.stopping = true
	curl_shared_wake(shared)
	// A callback of a response can release the last reference, on the thread
	// itself.
	own := join_handle_thread_id(&self.thread) == platform.thread_current_id()
	deadline := time.Duration(STOP_TIMEOUT)
	for shared.started && !shared.ended && !own {
		sync.cond_wait_with_timeout(&shared.changed, &shared.mutex, deadline) or_break
	}
	ended := shared.ended
	sync.mutex_unlock(&shared.mutex)
	if ended && !own {
		join_handle_join(self.thread)
	} else {
		join_handle_destroy(&self.thread)
	}
	support.arc_release(shared)
}

// `Http_Transport_VTable.start` of a `Curl_Transport`. Takes ownership of
// `request`.
@(private = "file")
curl_transport_start :: proc(http_transport: ^Http_Transport, request: Transfer_Request) {
	self := container_of(http_transport, Curl_Transport, "http_transport")
	request := request
	if transfer_request_is_cancelled(&request) {
		transfer_request_destroy(&request)
		return
	}
	allocator := support.process_allocator()
	shared := self.shared

	Dropped :: struct {
		shared: ^Curl_Shared, // Strong.
		id:     u64,
	}
	dropped := Dropped {
		shared = support.arc_clone(shared),
	}
	{
		sync.guard(&shared.mutex)
		dropped.id = shared.next_id
		shared.next_id += 1
	}
	// Set before the thread can finish the request. It can run at once.
	transfer_request_set_cancel_handler(&request, support.job_make(dropped, proc(dropped: ^Dropped) {
				shared := dropped.shared
				{
					sync.guard(&shared.mutex)
					if !shared.ended {
						append(&shared.cancelled, dropped.id)
						curl_shared_wake(shared)
					}
				}
			}, proc(dropped: ^Dropped) {
				support.arc_release(dropped.shared)
			}, allocator))

	// The error of a request that no thread takes, in temp memory.
	problem: string
	{
		sync.guard(&shared.mutex)
		if !shared.started && shared.problem == "" {
			thread, err := spawn(
				"HTTPTransport",
				support.job_make(support.arc_clone(shared), proc(shared: ^^Curl_Shared) {
						transfers_run(shared^)
					}, proc(shared: ^^Curl_Shared) {
						support.arc_release(shared^)
					}, allocator),
				allocator,
			)
			if err == platform.NO_ERROR {
				self.thread = thread
				shared.started = true
			} else {
				text := strings.builder_make(context.temp_allocator)
				strings.write_string(&text, "HTTP transport thread failed to start: ")
				support.write_rust_os_error(&text, i32(err))
				problem = strings.to_string(text)
			}
		}
		if problem == "" {
			problem = strings.clone(shared.problem, context.temp_allocator)
		}
		if problem == "" {
			append(&shared.queue, Queued{dropped.id, request})
			request = {}
			curl_shared_wake(shared)
		}
	}
	if problem != "" {
		transfer_request_finish(request, {err = resource_error_make(.Other, problem)}, allocator)
	}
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
	shared: ^Curl_Shared, // Borrowed: valid while the thread runs.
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
transfers_run :: proc(shared: ^Curl_Shared) {
	context.allocator = support.process_allocator()
	// Of its own, as `curl_transfers_step` frees it: what a callback runs gets it.
	temp: runtime.Arena
	defer runtime.arena_destroy(&temp)
	context.temp_allocator = runtime.arena_allocator(&temp)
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
		{
			sync.guard(&shared.mutex)
			shared.api, shared.multi = self.api, self.multi
		}
		for curl_transfers_step(&self) {
			free_all(context.temp_allocator)
		}
	}

	// What is left of the requests. They end without the lock: a callback that is
	// dropped can use the transport.
	queue: [dynamic]Queued
	{
		sync.guard(&shared.mutex)
		shared.multi, shared.api = nil, nil
		shared.problem = strings.clone(problem if problem != "" else "The HTTP transport is stopping")
		queue = shared.queue
		shared.queue = {}
	}
	for &queued in queue {
		if problem != "" {
			transfer_request_finish(queued.request, {err = resource_error_make(.Other, problem)})
		} else {
			transfer_request_destroy(&queued.request)
		}
	}
	delete(queue)
	for transfer in curl_transfers_all(&self) {
		curl_transfer_free(&self, transfer)
	}
	delete(self.active)
	if self.multi != nil {
		self.api.multi_cleanup(self.multi)
	}
	sync.mutex_lock(&shared.mutex)
	shared.ended = true
	sync.mutex_unlock(&shared.mutex)
	sync.cond_broadcast(&shared.changed)
}

// Takes what changed, runs the transfers as far as they get and waits for more.
// Returns false once the transport is destroyed.
@(private = "file", require_results)
curl_transfers_step :: proc(self: ^Curl_Transfers) -> (more: bool) {
	queue: []Queued
	cancelled: []u64
	{
		shared := self.shared
		sync.guard(&shared.mutex)
		if shared.stopping {
			return false
		}
		queue = slice.clone(shared.queue[:], context.temp_allocator)
		clear(&shared.queue)
		cancelled = slice.clone(shared.cancelled[:], context.temp_allocator)
		clear(&shared.cancelled)
	}
	for &queued in queue {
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

// Whether libcurl sends the header as it is: it writes any bytes, and a line
// break would start another header.
@(private = "file", require_results)
header_is_sendable :: proc(header: Http_Headers_Header) -> bool {
	for byte_ in transmute([]u8)header.name {
		if byte_ <= ' ' || byte_ >= 0x7F || byte_ == ':' || byte_ == ';' {
			return false
		}
	}
	for byte_ in transmute([]u8)header.value {
		if byte_ < ' ' && byte_ != '\t' || byte_ == 0x7F {
			return false
		}
	}
	return header.name != ""
}

// `url` with the bytes that a URL can't hold, spaces and what isn't ASCII,
// percent-encoded, in temp memory.
@(private, require_results)
sendable_url :: proc(url: string) -> cstring {
	encoded := strings.builder_make(0, len(url) + 1, context.temp_allocator)
	for byte_ in transmute([]u8)url {
		if byte_ <= ' ' || byte_ >= 0x7F {
			fmt.sbprintf(&encoded, "%%%2X", byte_)
		} else {
			strings.write_byte(&encoded, byte_)
		}
	}
	text, _ := strings.to_cstring(&encoded)
	return text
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

// Makes room for `additional` more bytes; false when there is no memory for
// them.
@(private = "file", require_results)
body_try_reserve :: proc(body: ^[dynamic]u8, additional: int) -> bool {
	needed, overflow := intrinsics.overflow_add(len(body), additional)
	if overflow {
		return false
	}
	if needed <= cap(body) {
		return true
	}
	support.fallible_scope()
	return reserve(body, max(needed, intrinsics.saturating_add(cap(body), cap(body)))) == nil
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
	if next, ok := redirect_target(transfer); ok {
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

// Where the response redirects to, in temp memory; not ok when it doesn't.
@(private = "file", require_results)
redirect_target :: proc(transfer: ^Curl_Transfer) -> (url: string, ok: bool) {
	switch transfer.status {
	case 301, 302, 303, 307, 308:
		for header in transfer.headers {
			if support.eq_ignore_ascii_case(header.name, "location") {
				return redirect_url(transfer.url, header.value, context.temp_allocator)
			}
		}
	}
	return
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
