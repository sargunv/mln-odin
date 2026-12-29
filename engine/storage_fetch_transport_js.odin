package mln_engine

import "base:runtime"
import "core:strings"

import "mln:support"

// The browser's `fetch` as the `Http_Transport`. The browser's HTTP cache does the
// caching. A page can hand it responses that it fetched ahead (`engineImports`
// of web.js).
//
// A request for a resource that the requester already has a copy of (one with
// prior validators or an expiry) revalidates it: it asks the server, in fetch's
// `no-cache` mode, rather than take the browser's copy, which may be the same
// stale one under `stale-while-revalidate`.
//
// When the server can't be reached, a resource that the requester has no copy of
// comes from the browser's stored copy, however old, unless the server requires
// checking it first (`must-revalidate`, `no-cache`): the native cache, too, shows
// a stale copy rather than none, where the browser's cache would fail the request.
//
// A tile or image request sends its `Accept` (`accept_header`), which is
// CORS-safelisted, so it needs no preflight, and follows redirects.
//
// The host's headers (`Transfer_Request.headers`) go with the request, which makes
// a cross-origin request one that the server must allow in its CORS preflight.
// fetch follows a redirect with every header it was given, and can't drop them
// when the redirect leaves the origin, so a request with the host's headers
// doesn't follow redirects: a redirect fails it.
//
// Dropping a request aborts its fetch, which would otherwise keep loading beside
// the fetches that are still wanted.

// Whether the library makes HTTP requests with this system's own transport.
HAS_HTTP_TRANSPORT :: true

foreign import mln_web_fetch "mln_web"

// How a fetch treats the browser's HTTP cache. web_services.js knows them by these
// numbers.
@(private = "file")
Fetch_Cache :: enum i32 {
	Default,
	No_Cache, // Asks the server whether a copy is current.
	Force_Cache, // Takes a copy of any age.
}

@(private = "file", default_calling_convention = "contextless")
foreign mln_web_fetch {
	// Fetches `url`. `headers` has a name and a value after another, each ended by
	// a zero byte. With `follow` it follows redirects. With `preloads` it first
	// asks the page for a response that it fetched ahead.
	//
	// It answers `fetch` later, once, with `mln_js_fetch_responded` or
	// `mln_js_fetch_failed`. Another start of the same `fetch` replaces the one
	// before.
	fetch_start :: proc(fetch: ^Fetch, url, headers: string, cache: Fetch_Cache, follow, preloads: b32) ---
	// Reads the body of the response that `fetch` got, and answers later, once,
	// with `mln_js_fetch_body` or `mln_js_fetch_failed`.
	fetch_read :: proc(fetch: ^Fetch) ---
	// Stops the transfer, so that the answer that is due comes soon. Nothing when
	// `fetch` isn't one that was started.
	fetch_abort :: proc(fetch: ^Fetch) ---
	// Forgets the fetch, and stops what is left of its transfer.
	fetch_end :: proc(fetch: ^Fetch) ---
}

// What JavaScript's next answer to a `Fetch` is about.
@(private = "file")
Fetch_Stage :: enum {
	Server,
	Stored_Copy,
	Body,
}

// A transfer in flight, from `support.process_allocator()`. JavaScript has its
// address until its last answer, and always owes it one, which frees it once the
// request was dropped. Free it with `fetch_destroy`.
@(private = "file")
Fetch :: struct {
	request:  Transfer_Request, // Owned.
	stage:    Fetch_Stage,
	// Why the server couldn't be reached, while the stored copy is asked for.
	error:    string, // Owned.
	// The response without its body, in the stage `Body`.
	response: Raw_Response, // Owned.
}

// Ends the request without a response, unless it was finished.
@(private = "file")
fetch_destroy :: proc(self: ^Fetch) {
	allocator := support.process_allocator()
	fetch_end(self)
	if self.request.responder.shared != nil {
		transfer_request_destroy(&self.request)
	}
	delete(self.error, allocator)
	raw_response_destroy(&self.response)
	free(self, allocator)
}

// The transport has no state: the fetches in flight go on when its last reference
// goes, until their requests are dropped.
@(private = "file")
Fetch_Transport :: struct {
	using arc:      support.Arc,
	http_transport: Http_Transport,
}

@(private = "file", rodata)
fetch_transport_vtable := Http_Transport_VTable {
	start = fetch_transport_start,
}

// The platform's transport, a strong reference, to release with
// `http_transport_release`. The browser sends its own `User-Agent`, and keeps a
// page from setting it.
@(private, require_results)
default_transport :: proc(_user_agent: string) -> ^Http_Transport {
	self := support.arc_create(Fetch_Transport{}, support.process_allocator())
	self.http_transport = {
		owner  = &self.arc,
		vtable = &fetch_transport_vtable,
	}
	return &self.http_transport
}

// `Http_Transport_VTable.start`.
@(private = "file")
fetch_transport_start :: proc(_self: ^Http_Transport, request: Transfer_Request) {
	request := request
	if transfer_request_is_cancelled(&request) {
		transfer_request_destroy(&request)
		return
	}
	allocator := support.process_allocator()
	self := new(Fetch, allocator)
	self.request = request
	revalidate := request.resource.prior != nil
	fetch_send(
		self,
		.No_Cache if revalidate else .Default,
		preloads = !revalidate && request.resource.data_range == nil,
	)
	// The fetch answers the abort, and that frees `self`.
	transfer_request_set_cancel_handler(
		&self.request,
		support.job_make(self, proc(self: ^^Fetch) {fetch_abort(self^)}, allocator),
	)
}

// Fetches the request's resource, its range of it if any.
@(private = "file")
fetch_send :: proc(self: ^Fetch, cache: Fetch_Cache, preloads := false) {
	resource, extra := &self.request.resource, self.request.headers[:]
	headers := strings.builder_make(context.temp_allocator)
	push :: proc(headers: ^strings.Builder, name, value: string) {
		strings.write_string(headers, name)
		strings.write_byte(headers, 0)
		strings.write_string(headers, value)
		strings.write_byte(headers, 0)
	}
	if range, ok := range_header(resource, context.temp_allocator); ok {
		push(&headers, "Range", range)
	}
	if accept, ok := accept_header(resource, extra); ok {
		push(&headers, "Accept", accept)
	}
	for header in extra {
		push(&headers, header.name, header.value)
	}
	fetch_start(self, resource.url, strings.to_string(headers), cache, len(extra) == 0, b32(preloads))
}

// Finishes the request with `transfer`, of which it takes ownership, and frees the
// fetch.
@(private = "file")
fetch_finish :: proc(self: ^Fetch, transfer: Raw_Response_Result) {
	request := self.request
	self.request = {}
	fetch_destroy(self)
	transfer_request_finish(request, transfer, support.process_allocator())
}

// Finishes the request with the error of a server that couldn't be reached.
@(private = "file")
fetch_fail :: proc(self: ^Fetch, message: string) {
	fetch_finish(self, {err = resource_error_make(.Connection, message)})
}

// The headers of `fetch_start`'s form at `text`. Returns memory from `allocator`;
// free it with `http_headers_destroy`.
@(private = "file", require_results)
fetch_headers :: proc(text: string, allocator := context.allocator) -> Http_Headers {
	headers := make(Http_Headers, allocator)
	rest := text
	for {
		name := strings.split_iterator(&rest, "\x00") or_break
		value := strings.split_iterator(&rest, "\x00") or_break
		append(&headers, Http_Headers_Header{strings.clone(name, allocator), strings.clone(value, allocator)})
	}
	return headers
}

// A response came for `self`, whose body `fetch_read` reads. A status of 0 is a
// redirect that the fetch didn't follow. Takes ownership of `headers`, memory from
// `mln_js_allocate`.
@(export, private = "file")
mln_js_fetch_responded :: proc "c" (self: ^Fetch, status: i32, headers: [^]u8, headers_size: i32) {
	allocator := support.process_allocator()
	context = support.thread_context(allocator)
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	defer support.mln_js_free(headers)
	if transfer_request_is_cancelled(&self.request) {
		fetch_destroy(self)
		return
	}
	if status == 0 {
		fetch_finish(
			self,
			{
				err = resource_error_make(
					.Other,
					"A request with the host's HTTP headers can't follow a redirect in the browser",
				),
			},
		)
		return
	}
	stored := self.stage == .Stored_Copy
	response := Raw_Response {
		status    = i64(status),
		headers   = fetch_headers(string(headers[:headers_size]), allocator),
		stale     = stored,
		allocator = allocator,
	}
	if stored && !fetch_stored_copy_serves(self, &response) {
		raw_response_destroy(&response)
		fetch_fail(self, self.error)
		return
	}
	if range_ignored(&self.request.resource, i64(status)) {
		raw_response_destroy(&response)
		fetch_finish(self, {err = range_not_supported_error()})
		return
	}
	self.stage = .Body
	self.response = response
	fetch_read(self)
}

// Whether the browser's stored copy, of any age, answers a request that couldn't
// reach the server: not where the server requires checking the copy before each
// use, and a copy of the whole resource isn't the range that the request asked
// for.
@(private = "file", require_results)
fetch_stored_copy_serves :: proc(self: ^Fetch, response: ^Raw_Response) -> bool {
	if self.request.resource.data_range != nil && response.status != 206 {
		return false
	}
	for header in response.headers {
		if support.eq_ignore_ascii_case(header.name, "cache-control") {
			cache_control := cache_control_parse(header.value)
			return !cache_control.must_revalidate && !cache_control.no_cache
		}
	}
	return true
}

// The body of the response came. Takes ownership of `body`, memory from
// `mln_js_allocate`.
@(export, private = "file")
mln_js_fetch_body :: proc "c" (self: ^Fetch, body: [^]u8, size: i32) {
	context = support.thread_context(support.process_allocator())
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	response := self.response
	self.response = {}
	response.body.value = support.js_bytes_take(body, size)
	// Drops the response once the request was dropped.
	fetch_finish(self, {value = response})
}

// The fetch of `self`, or its body's, failed. Takes ownership of `message`, text
// from `mln_js_allocate`.
@(export, private = "file")
mln_js_fetch_failed :: proc "c" (self: ^Fetch, message: cstring) {
	allocator := support.process_allocator()
	context = support.thread_context(allocator)
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	message := support.js_text_take(message, context.temp_allocator) or_else ""
	if transfer_request_is_cancelled(&self.request) {
		fetch_destroy(self)
		return
	}
	switch self.stage {
	case .Server:
		if self.request.resource.prior != nil {
			// A requester with a copy keeps showing it.
			fetch_fail(self, message)
			return
		}
		self.stage = .Stored_Copy
		self.error = strings.clone(message, allocator)
		fetch_send(self, .Force_Cache)
	case .Stored_Copy:
		fetch_fail(self, self.error)
	case .Body:
		response := self.response
		self.response = {}
		response.body.err = resource_error_make(.Connection, message)
		fetch_finish(self, {value = response})
	}
}
