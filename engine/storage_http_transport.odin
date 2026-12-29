package mln_engine

import "core:fmt"
import "core:strings"
import mln_wire "mln:wire"

import "base:intrinsics"
import "base:runtime"
import mln_style "mln:style"
import "mln:support"

// HTTP transport abstraction, request header construction and response
// building.
//
// Each platform uses its native HTTP stack, which `default_transport` in a file of
// its own makes: `NSURLSession` on Apple platforms
// (storage_nsurlsession_transport_darwin.odin), libcurl on Linux
// (storage_curl_transport_linux.odin), `HttpURLConnection` on Android
// (storage_http_url_connection_transport_android.odin), WinHTTP on Windows
// (storage_winhttp_transport_windows.odin) and `fetch` in the browser
// (storage_fetch_transport_js.odin).
//
// Request headers: `Range` for byte ranges (paired with
// `Accept-Encoding: identity`, since a range of a compressed body isn't a
// range of the resource; a 200 response that ignores `Range` is rejected
// before its body is read), `If-None-Match` from the prior `ETag` else
// `If-Modified-Since` from the prior modification date, `Accept` for tile and
// image resources (`accept_header`), default `User-Agent`, and host-supplied
// headers from the resource transform (which a cross-origin redirect drops; a
// host's `Accept` or `User-Agent` replaces the default).
//
// Response headers are matched ASCII-case-insensitively: `Last-Modified`,
// `ETag`, `Retry-After`, `X-Rate-Limit-Reset`, `Content-Type`, and the caching
// headers (`Cache-Control`, `Expires`, `Date`, `Age`), which determine
// freshness together regardless of header order.

// The default `User-Agent` of network requests outside the browser: `mln-rs/`
// and the version of the workspace's packages (Cargo.toml).
@(private)
USER_AGENT :: "mln-rs/0.0.28"

// Checks that `value` is a non-empty HTTP `User-Agent` header value made of
// printable ASCII or horizontal tabs (RFC 9110 §5.5, and accepted without
// error by every platform transport). nil is success.
@(private, require_results)
validate_user_agent :: proc(value: string) -> mln_style.Error {
	if support.trim(value) == "" {
		return mln_style.error_invalid_argument("HTTP User-Agent must not be empty")
	}
	for byte_ in transmute([]u8)value {
		if byte_ != '\t' && (byte_ < 0x20 || byte_ > 0x7E) {
			return mln_style.error_invalid_argument("HTTP User-Agent must contain only printable ASCII characters")
		}
	}
	return nil
}

// The default `User-Agent` header for a request that sends the host's
// `headers`, or none when the host's headers set their own `User-Agent`. It
// borrows `default`.
@(private, require_results)
user_agent_header :: proc(default: string, headers: []Http_Headers_Header) -> (value: string, ok: bool) {
	for header in headers {
		if support.eq_ignore_ascii_case(header.name, "user-agent") {
			return "", false
		}
	}
	return default, true
}

// The URL without its query string, for logging without leaking tokens. It
// borrows `url`.
@(private, require_results)
sanitize_url :: proc(url: string) -> string {
	prefix, _, _ := support.split_once(url, "?")
	return prefix
}

// The body of a `Raw_Response`, or why it failed to arrive.
@(private)
Raw_Response_Body :: struct {
	value: [dynamic]u8, // Owned.
	// nil when the body arrived. It lives in temp memory, until the transfer it
	// goes to finishes.
	err:   Resource_Error,
}

// What a transport hands back: the status code, the response headers in
// order, and the body, which only a 200 (for an unranged request) or 206
// reads. Free one with `raw_response_destroy`.
@(private)
Raw_Response :: struct {
	status:    i64,
	headers:   Http_Headers, // Owned.
	body:      Raw_Response_Body, // Owned.
	// Whether the response is a stored copy of unknown age, which the
	// transport fell back on because the server couldn't be reached. It
	// counts as expired, so the requester checks it with the server again.
	stale:     bool,
	// What the headers' strings are from; whoever sets them sets it.
	allocator: runtime.Allocator,
}

@(private)
raw_response_destroy :: proc(self: ^Raw_Response) {
	http_headers_destroy(&self.headers, self.allocator)
	delete(self.body.value)
	self^ = {}
}

// How a transfer ended: `{value = response}`, or `{err =
// resource_error_make(.Other, "text")}`.
@(private)
Raw_Response_Result :: struct {
	value: Raw_Response, // Owned; the zero value when `err` isn't nil.
	err:   Resource_Error, // nil when the transfer got a response. Borrowed: valid for the call it is passed to.
}

// A request handed to an HTTP transport: the resource to fetch, the host's
// headers, and where its response goes. Finish it with
// `transfer_request_finish`, or give it up with `transfer_request_destroy`.
// Crosses threads.
@(private)
Transfer_Request :: struct {
	resource:  Resource, // Owned.
	headers:   Http_Headers, // Owned.
	responder: Responder, // Owned.
	// What the headers' strings are from.
	allocator: runtime.Allocator,
}

// Takes ownership of `resource`, `headers`, whose strings are from `allocator`,
// and `responder`.
@(private, require_results)
transfer_request_make :: proc(
	resource: Resource,
	headers: Http_Headers,
	responder: Responder,
	allocator := context.allocator,
) -> Transfer_Request {
	return {resource = resource, headers = headers, responder = responder, allocator = allocator}
}

// Ends the request without a response, unless another responder of it is left.
@(private)
transfer_request_destroy :: proc(self: ^Transfer_Request) {
	resource_destroy(&self.resource)
	http_headers_destroy(&self.headers, self.allocator)
	responder_destroy(&self.responder)
	self^ = {}
}

// Whether the request was dropped, so that nobody waits for the
// transfer any more: a transport can skip it.
@(private, require_results)
transfer_request_is_cancelled :: proc(self: ^Transfer_Request) -> bool {
	return responder_is_cancelled(&self.responder)
}

// Sets what stops the transfer when the request is dropped before it
// finishes, such as cancelling the HTTP stack's task. It runs once, on
// the thread that drops the request, or right away if the request is
// already dropped; `transfer_request_finish` discards it. Takes ownership of
// `handler`.
@(private)
transfer_request_set_cancel_handler :: proc(self: ^Transfer_Request, handler: support.Job) {
	responder_on_cancel(&self.responder, handler)
}

// Finishes the request with the transfer's result (a transfer that
// failed before a response, such as a connection error, is an `err`):
// builds the response (`build_response`) and sends it to the request's
// callback, unless the request was dropped. Any thread may call it.
//
// Takes ownership of `self` and `transfer.value`; `transfer.err` is borrowed
// for the call. The response is from `allocator`, which must outlive it: the
// callback owns the response, and may free it on another thread.
@(private)
transfer_request_finish :: proc(
	self: Transfer_Request,
	transfer: Raw_Response_Result,
	allocator := context.allocator,
) {
	self, value := self, transfer.value
	defer transfer_request_destroy(&self)
	responder_on_cancel(&self.responder, {})
	if !responder_is_cancelled(&self.responder) {
		response := build_response(&self.resource, {value = value, err = transfer.err}, allocator)
		responder_send(&self.responder, response)
	} else {
		raw_response_destroy(&value)
	}
}

when ODIN_TEST {
	// A request for `resource` whose response goes to `callback`, until the
	// returned request is destroyed. Takes ownership of `resource` and
	// `callback`. Free the two with `transfer_request_destroy`, unless it is
	// finished, and `request_destroy`.
	@(private, require_results)
	transfer_request_answered :: proc(
		resource: Resource,
		callback: Callback,
		allocator := context.allocator,
	) -> (
		transfer: Transfer_Request,
		request: Request,
	) {
		responder: Responder
		request, responder = request_make(callback, allocator)
		transfer = {
			resource  = resource,
			headers   = make(Http_Headers, allocator),
			responder = responder,
			allocator = allocator,
		}
		return transfer, request
	}
}

// How `Online_File_Source` performs its transfers.
//
// The implementation embeds it; let go of it with `http_transport_release`.
// Crosses threads.
@(private)
Http_Transport :: struct {
	owner:  ^support.Arc, // the implementation's header
	vtable: ^Http_Transport_VTable,
}

// The methods of `Http_Transport`.
@(private)
Http_Transport_VTable :: struct {
	// Takes ownership of `request`.
	start: proc(self: ^Http_Transport, request: Transfer_Request),
}

// Nil is allowed.
@(private)
http_transport_release :: proc(self: ^Http_Transport) {
	if self != nil {
		support.arc_release(self.owner)
	}
}

// Starts the transfer of `request` without blocking the caller, and
// calls `transfer_request_finish` once it is done, from any thread
// (`NSURLSession`: its delegate queue). A request dropped without
// `transfer_request_finish` answers with a transport error unless it was
// already cancelled. Takes ownership of `request`.
@(private)
http_transport_start :: proc(self: ^Http_Transport, request: Transfer_Request) {
	self.vtable.start(self, request)
}

// Builds the outgoing HTTP request headers for `resource`, combining engine
// defaults (`Range`, `Accept-Encoding: identity` for ranged requests,
// conditional validators, `Accept`, and optional `default_user_agent`) with
// host-supplied `extra_headers`.
//
// A host-supplied `Accept` or `User-Agent` replaces the engine default.
//
// Returns memory from `allocator`; free it with `http_headers_destroy`.
@(private, require_results)
build_request_headers :: proc(
	resource: ^Resource,
	extra_headers: []Http_Headers_Header,
	default_user_agent: Maybe(string),
	allocator := context.allocator,
) -> Http_Headers {
	headers := make(Http_Headers, 0, len(extra_headers) + 4, allocator)
	// Takes ownership of `value`.
	push :: proc(headers: ^Http_Headers, name, value: string) {
		append(headers, Http_Headers_Header{strings.clone(name, headers.allocator), value})
	}
	if range, ok := range_header(resource, allocator); ok {
		// A range of a compressed body isn't a range of the resource.
		push(&headers, "Range", range)
		push(&headers, "Accept-Encoding", strings.clone("identity", allocator))
	}
	// If there's already a response, set the correct etags/modified headers to
	// make sure we are getting a 304 response if possible. This avoids
	// redownloading unchanged data.
	if prior, has_prior := resource.prior.?; has_prior {
		if etag, has_etag := prior.etag.?; has_etag {
			push(&headers, "If-None-Match", strings.clone(etag, allocator))
		} else if modified, has_modified := prior.modified.?; has_modified {
			push(&headers, "If-Modified-Since", rfc1123(modified, allocator))
		}
	}
	if accept, ok := accept_header(resource, extra_headers); ok {
		push(&headers, "Accept", strings.clone(accept, allocator))
	}
	if default, has_default := default_user_agent.?; has_default {
		if user_agent, ok := user_agent_header(default, extra_headers); ok {
			push(&headers, "User-Agent", strings.clone(user_agent, allocator))
		}
	}
	for header in extra_headers {
		push(&headers, header.name, strings.clone(header.value, allocator))
	}
	return headers
}

// Parsed response headers relevant to caching, validation, retries and format
// diagnostics. Built on the stack; free one with `parsed_headers_destroy`.
@(private = "file")
Parsed_Headers :: struct {
	modified:           Maybe(Timestamp),
	etag:               Maybe(string), // Owned.
	cache_control:      Maybe(string), // Owned.
	expires:            Maybe(string), // Borrowed: valid while the parsed headers are.
	date:               Maybe(Timestamp),
	age:                Maybe(u64),
	retry_after:        Maybe(string), // Owned.
	x_rate_limit_reset: Maybe(string), // Owned.
	content_type:       Maybe(string), // Borrowed: valid while the parsed headers are.
	total_size:         Maybe(u64),
	allocator:          runtime.Allocator,
}

@(private = "file")
parsed_headers_destroy :: proc(self: ^Parsed_Headers) {
	delete(self.etag.? or_else "", self.allocator)
	delete(self.cache_control.? or_else "", self.allocator)
	delete(self.retry_after.? or_else "", self.allocator)
	delete(self.x_rate_limit_reset.? or_else "", self.allocator)
	self^ = {}
}

// Returns memory from `allocator`; free it with `parsed_headers_destroy`.
@(private = "file", require_results)
parse_headers :: proc(headers: []Http_Headers_Header, allocator := context.allocator) -> Parsed_Headers {
	parsed := Parsed_Headers {
		allocator = allocator,
	}
	// Sets `field` to a copy of `value`, and frees the one before.
	replace :: proc(field: ^Maybe(string), value: string, allocator: runtime.Allocator) {
		delete(field.? or_else "", allocator)
		field^ = strings.clone(value, allocator)
	}
	for header in headers {
		name, value := header.name, header.value
		switch {
		case support.eq_ignore_ascii_case(name, "last-modified"):
			parsed.modified = parse_http_date(value)
		case support.eq_ignore_ascii_case(name, "etag"):
			replace(&parsed.etag, value, allocator)
		case support.eq_ignore_ascii_case(name, "cache-control"):
			// A field's lines are one comma-separated list (RFC 9110 §5.3).
			if list, ok := parsed.cache_control.?; ok {
				parsed.cache_control = strings.concatenate({list, ",", value}, allocator)
				delete(list, allocator)
			} else {
				parsed.cache_control = strings.clone(value, allocator)
			}
		case support.eq_ignore_ascii_case(name, "expires"):
			parsed.expires = value
		case support.eq_ignore_ascii_case(name, "date"):
			parsed.date = parse_http_date(value)
		case support.eq_ignore_ascii_case(name, "age"):
			// Delta-seconds too large to hold are as old as can be.
			age := support.trim(value)
			digits := age != ""
			for b in transmute([]u8)age {
				digits &&= support.is_ascii_digit(b)
			}
			if digits {
				seconds, ok := support.parse_int(u64, age)
				parsed.age = seconds if ok else max(u64)
			} else {
				parsed.age = nil
			}
		case support.eq_ignore_ascii_case(name, "retry-after"):
			replace(&parsed.retry_after, value, allocator)
		case support.eq_ignore_ascii_case(name, "x-rate-limit-reset"):
			replace(&parsed.x_rate_limit_reset, value, allocator)
		case support.eq_ignore_ascii_case(name, "content-type"):
			parsed.content_type = value
		case support.eq_ignore_ascii_case(name, "content-range"):
			parsed.total_size = content_range_total(value)
		}
	}
	return parsed
}

// Computes caching rules and `no_store` from HTTP response headers.
@(private = "file", require_results)
parse_caching :: proc(
	resource: ^Resource,
	status: i64,
	stale: bool,
	headers: ^Parsed_Headers,
) -> (
	caching: Caching,
	no_store: bool,
) {
	not_modified := status == 304
	prior, has_prior := resource.prior.?
	prior_must_revalidate := has_prior && prior.caching.must_revalidate
	if not_modified && headers.cache_control == nil && headers.expires == nil && prior_must_revalidate {
		// A 304 carries the caching headers its 200 would (RFC 9110
		// §15.4.5), so without them the 200 had none either, and the
		// heuristic below applies. A copy that must revalidate, though, came
		// with `Cache-Control`: it stays one, stale at once.
		caching = Caching {
			expires         = now(),
			must_revalidate = true,
		}
	} else if status == 200 ||
	   status == 204 ||
	   status == 206 ||
	   status == 304 ||
	   (status == 404 && resource.kind == .Tile) {
		// The zero value without the header, as of an empty one.
		cache_control := cache_control_parse(headers.cache_control.? or_else "")
		// A 304's heuristic counts from when the copy it renews changed.
		last_modified := headers.modified
		if not_modified && last_modified == nil && has_prior {
			last_modified = prior.modified
		}
		caching_headers := Caching_Headers {
			cache_control = &cache_control,
			expires       = headers.expires,
			date          = headers.date,
			age           = headers.age,
			last_modified = last_modified,
		}
		freshness := caching_headers_freshness(&caching_headers, now())
		caching = Caching {
			expires         = freshness.expires,
			must_revalidate = freshness.must_revalidate,
		}
		no_store = freshness.no_store
	}
	if stale {
		now_ := now()
		caching.expires = min(caching.expires.? or_else now_, now_)
	}
	return caching, no_store
}

// The response to `resource` from a finished transfer: its status, headers
// and body, or the transfer's error.
//
// Takes ownership of `transfer.value`; `transfer.err` is borrowed. Returns
// memory from `allocator`; free it with `response_destroy`.
@(private, require_results)
build_response :: proc(
	resource: ^Resource,
	transfer: Raw_Response_Result,
	allocator := context.allocator,
) -> Response {
	if transfer.err != nil {
		return response_error(transfer.err, allocator)
	}
	raw := transfer.value
	defer raw_response_destroy(&raw)
	if range_ignored(resource, raw.status) {
		return response_error(range_not_supported_error(), allocator)
	}

	parsed := parse_headers(raw.headers[:], allocator)
	defer parsed_headers_destroy(&parsed)
	if raw.status == 200 || raw.status == 206 {
		if content_type, ok := parsed.content_type.?; ok {
			warn_of_other_vector_format(resource, content_type)
		}
	}

	response_code := raw.status
	body: Response_Body
	error: Resource_Error // nil unless the body is an error
	if response_code == 200 || response_code == 206 {
		if raw.body.err == nil {
			body = Response_Body_Data(mln_wire.shared_bytes_create(raw.body.value, allocator))
			raw.body.value = {}
		} else {
			// A body that failed to arrive after a success status is the
			// transfer's error, not a status.
			error = raw.body.err
		}
	} else if response_code == 204 {
		body = Response_Body_No_Content{}
	} else if response_code == 404 && resource.kind == .Tile {
		body = Response_Body_Absent_Tile{}
	} else if response_code == 304 {
		body = Response_Body_Not_Modified{}
	} else if response_code == 404 {
		error = resource_error_make(.Not_Found, "HTTP status code 404")
	} else if response_code == 429 {
		error = resource_error_with_retry_after(
			.Rate_Limit,
			"HTTP status code 429",
			parse_retry_headers(parsed.retry_after, parsed.x_rate_limit_reset),
		)
	} else if response_code == 408 {
		// The server timed out waiting for the request, which may be sent again.
		error = resource_error_make(.Connection, "HTTP status code 408")
	} else if 500 <= response_code && response_code < 600 {
		// A 503's `Retry-After` says how long the server expects to be unavailable.
		error = resource_error_with_retry_after(
			.Server,
			fmt.tprintf("HTTP status code %d", response_code),
			parse_retry_headers(parsed.retry_after, nil),
		)
	} else {
		error = resource_error_make(.Other, fmt.tprintf("HTTP status code %d", response_code))
	}

	// A response the cache may keep, and a 304 that renews the cached copy,
	// carry caching rules; an error doesn't.
	caching: Caching
	no_store := false
	if error != nil {
		body = resource_error_clone(error, allocator)
	} else {
		caching, no_store = parse_caching(resource, response_code, raw.stale, &parsed)
	}

	etag := parsed.etag
	parsed.etag = nil
	return {
		total_size = parsed.total_size,
		body = body,
		modified = parsed.modified,
		etag = etag,
		caching = caching,
		no_store = no_store,
		allocator = allocator,
	}
}

// Makes room for `additional` more bytes in a response's `body`; false when there is
// no memory for them.
@(private, require_results)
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

// Whether a response with `status` to `resource` ignored its `Range`
// header (a 200 to a ranged request), so the transport must stop before
// reading the body.
@(private, require_results)
range_ignored :: proc(resource: ^Resource, status: i64) -> bool {
	return resource.data_range != nil && status == 200
}

// The error for a server that answered 200 to a ranged request, ignoring
// its `Range` header. Transports return this before reading the body so a
// large archive isn't downloaded to discover the server doesn't support
// range requests; `build_response` rejects the same case for any
// transport that hands a 200 through. The error lives in temp memory.
@(private, require_results)
range_not_supported_error :: proc() -> Resource_Error {
	return resource_error_make(
		.Other,
		"HTTP server responded with 200 OK to a ranged request; HTTP Range requests must be supported",
	)
}

// The `Range` request header for a resource's data range, for transports
// (`Transfer_Request.resource`). `ok` is false without a data range. Returns memory from
// `allocator`.
@(private, require_results)
range_header :: proc(resource: ^Resource, allocator := context.allocator) -> (value: string, ok: bool) {
	data_range := resource.data_range.? or_return
	return fmt.aprintf("bytes=%d-%d", data_range[0], data_range[1], allocator = allocator), true
}

// The `Accept` request header of a request for `resource` that sends the
// host's `headers`: the media types of what the resource decodes as, then,
// less wanted, any other, so that a server that offers none of them doesn't
// refuse the request. `ok` is false for a resource that decodes whatever comes, or
// when the host's headers set their own `Accept`. Each value is a constant
// that a browser's fetch sends without a CORS preflight.
@(private, require_results)
accept_header :: proc(resource: ^Resource, headers: []Http_Headers_Header) -> (value: string, ok: bool) {
	for header in headers {
		if support.eq_ignore_ascii_case(header.name, "accept") {
			return "", false
		}
	}
	format: Tile_Format
	switch resource.kind {
	case .Tile:
		tile_data := resource.tile_data.? or_return
		format = tile_data.format
	case .Image, .Sprite_Image:
		format = .Image
	case .Unknown, .Style, .Source, .Glyphs, .Sprite_JSON, .Plugin:
		return "", false
	}
	switch format {
	case .Mvt:
		return "application/vnd.mapbox-vector-tile, application/x-protobuf, */*;q=0.1", true
	case .Mlt:
		return "application/vnd.maplibre-tile, */*;q=0.1", true
	case .Image:
		return "image/png, image/webp, image/jpeg, */*;q=0.1", true
	}
	return "", true
}

// The vector tile format that a `Content-Type` value names, if it names one.
@(private, require_results)
vector_tile_format :: proc(content_type: string) -> (format: Tile_Format, ok: bool) {
	essence, _, _ := support.split_once(content_type, ";")
	essence = support.trim(essence)
	if support.eq_ignore_ascii_case(essence, "application/vnd.maplibre-tile") ||
	   support.eq_ignore_ascii_case(essence, "application/vnd.maplibre-vector-tile") {
		return .Mlt, true
	}
	if support.eq_ignore_ascii_case(essence, "application/vnd.mapbox-vector-tile") ||
	   support.eq_ignore_ascii_case(essence, "application/x-protobuf") {
		return .Mvt, true
	}
	return {}, false
}

// Warns when `resource` is a vector tile and its response's `content_type`
// names the other vector format: the source's `encoding` is likely wrong,
// or the server ignored the `Accept` header. The tile still decodes as its
// tileset's format.
@(private = "file")
warn_of_other_vector_format :: proc(resource: ^Resource, content_type: string) {
	tile_data, has_tile_data := resource.tile_data.?
	if !has_tile_data {
		return
	}
	name: string
	switch tile_data.format {
	case .Mvt:
		name = "MVT"
	case .Mlt:
		name = "MLT"
	case .Image:
		return
	}
	if sent, ok := vector_tile_format(content_type); ok && sent != tile_data.format {
		support.log_event(
			.Warn,
			LOG_TARGET_HTTP_REQUEST,
			"The response's content type isn't the tileset's tile format",
			{"url", resource.url},
			{"expected", support.Str(name)},
			{"actual", support.Str(content_type)},
		)
	}
}

// Whether two absolute `http` or `https` URLs have the same origin: scheme,
// host and port, the scheme's default port when there's none, ignoring
// letter case. False when either isn't such a URL.
@(private, require_results)
same_origin :: proc(left, right: string) -> bool {
	left_scheme, left_host, left_port, left_ok := url_origin(left)
	right_scheme, right_host, right_port, right_ok := url_origin(right)
	return left_ok && right_ok && left_scheme == right_scheme && left_host == right_host && left_port == right_port
}

// The lowercased scheme and host, and the port, of an `http` or `https` URL.
// The strings are from `allocator`.
@(private, require_results)
url_origin :: proc(
	url: string,
	allocator := context.temp_allocator,
) -> (
	scheme: string,
	host: string,
	port: u16,
	ok: bool,
) {
	scheme_, rest := support.split_once(url, "://") or_return
	scheme_lower := support.to_ascii_lowercase(scheme_, allocator)
	default_port: u16
	switch scheme_lower {
	case "http":
		default_port = 80
	case "https":
		default_port = 443
	case:
		return "", "", 0, false
	}
	end := strings.index_any(rest, "/?#")
	authority := rest[:end] if end >= 0 else rest
	host_and_port := authority
	if _, after_user, has_user := support.rsplit_once(authority, "@"); has_user {
		host_and_port = after_user
	}
	// The port's text; empty: none.
	host_, port_text: string
	if bracketed, is_bracketed := support.strip_prefix(host_and_port, "["); is_bracketed {
		// An IPv6 address.
		after: string
		host_, after = support.split_once(bracketed, "]") or_return
		if text, has_port := support.strip_prefix(after, ":"); has_port {
			port_text = text
		}
	} else {
		host_, port_text, _ = support.rsplit_once(host_and_port, ":")
	}
	port_ := default_port
	if port_text != "" {
		port_ = support.parse_int(u16, port_text) or_return
	}
	if host_ == "" {
		return "", "", 0, false
	}
	return scheme_lower, support.to_ascii_lowercase(host_, allocator), port_, true
}

// The whole resource's size in a `Content-Range` value of the unit `bytes`; nil
// when it names none.
@(private = "file", require_results)
content_range_total :: proc(value: string) -> Maybe(u64) {
	unit, range, has_range := support.split_once(support.trim(value), " ")
	if !has_range || !support.eq_ignore_ascii_case(unit, "bytes") {
		return nil
	}
	_, total, has_total := support.rsplit_once(range, "/")
	if !has_total {
		return nil
	}
	size, ok := support.parse_int(u64, support.trim(total))
	return size if ok else nil
}
