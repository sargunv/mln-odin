#+build linux:android
package mln_engine

import "core:fmt"
import "core:strings"
import "core:sys/android"

import "mln:support"
import "mln:sys/jni"

// `HttpURLConnection` as the `Http_Transport` on Android, so that requests use
// Android's TLS, trust store, proxy settings and network security
// configuration. Blocking transfers, each on one of the transport's worker
// threads, which attach to the app's Java VM (`android_init`) and stay
// attached. Without a Java VM, every request fails.
//
// A request sends the headers of `build_request_headers`. Without a `Range`,
// `HttpURLConnection` asks for gzip and decodes it. The connection has no cache
// (the ambient cache is the file source's own), and connecting or a read that
// waits longer than `TIMEOUT_MILLISECONDS` fails.
//
// The transport follows redirects itself, also from `http` to `https`, which
// `HttpURLConnection` wouldn't, and drops the host's headers
// (`Transfer_Request.headers`) once a redirect leaves their origin. The network
// security configuration applies to each URL of the chain: a plain HTTP URL that
// it refuses fails with `.Other`, since no retry changes the app's policy.
//
// A Java exception fails the transfer with its message. Dropping a request
// disconnects its connection, which ends a transfer in flight.

// Whether the library makes HTTP requests with this system's own transport.
HAS_HTTP_TRANSPORT :: true

// How long connecting, and each read, may wait before the transfer fails:
// bounds a stalled connection without capping a slow download that still
// progresses.
@(private = "file")
TIMEOUT_MILLISECONDS :: 30_000

@(private = "file")
MAXIMUM_REDIRECTS :: 10

// The size of the Java array that a body is read through.
@(private = "file")
BUFFER_SIZE :: 64 * 1024

// The transport: requests run on a demand-grown `Blocking_Http_Pool`.
//
// Destroying it ends the workers once their current transfers return: a dropped
// request disconnects its connection, which ends its transfer.
//
// Always behind an Arc, whose one count its interface,
// `&transport.http_transport`, shares. Crosses threads.
@(private = "file")
Url_Connection_Transport :: struct {
	using arc:      support.Arc,
	http_transport: Http_Transport,
	pool:           Blocking_Http_Pool, // Owned.
}

@(private = "file", rodata)
url_connection_transport_vtable := Http_Transport_VTable {
	start = proc(http_transport: ^Http_Transport, request: Transfer_Request) {
		self := container_of(http_transport, Url_Connection_Transport, "http_transport")
		blocking_http_pool_start(&self.pool, request)
	},
}

// The platform's transport, whose worker pool grows on demand up to the online
// file source's default maximum of concurrent requests, and whose requests send
// `user_agent`, which it copies, by default: a strong reference to memory from
// `support.process_allocator()`, to release with `http_transport_release`.
@(private, require_results)
default_transport :: proc(user_agent: string) -> ^Http_Transport {
	allocator := support.process_allocator()
	handler := support.arc_closure_create(
		strings.clone(user_agent, allocator),
		proc(env: rawptr, request: Transfer_Request) {
			request := request
			result := transfer(&request, (^string)(env)^)
			transfer_request_finish(request, result, support.process_allocator())
		},
		proc(user_agent: ^string) {delete(user_agent^, support.process_allocator())},
		allocator,
	)
	self := support.arc_create(
		Url_Connection_Transport{pool = blocking_http_pool_make(int(DEFAULT_MAXIMUM_CONCURRENT_REQUESTS), handler)},
		proc(self: ^Url_Connection_Transport) {blocking_http_pool_destroy(&self.pool)},
		allocator,
	)
	self.http_transport = {
		owner  = &self.arc,
		vtable = &url_connection_transport_vtable,
	}
	return &self.http_transport
}

// Fetches `request`'s resource, following its redirects. The error is in temp
// memory.
@(private = "file", require_results)
transfer :: proc(request: ^Transfer_Request, user_agent: string) -> Raw_Response_Result {
	if jni.java_vm() == nil {
		return {err = resource_error_make(.Other, "HTTP requests need Android initialization")}
	}
	url := request.resource.url
	headers := request.headers[:]
	for _ in 0 ..= MAXIMUM_REDIRECTS {
		response, next, err := exchange(request, url, user_agent, headers)
		if err != nil {
			return {err = err}
		}
		if next == "" {
			return {value = response}
		}
		if !same_origin(url, next) {
			headers = nil
		}
		url = next
	}
	return {err = resource_error_make(.Other, "Too many redirects")}
}

// One GET of `url` for `request`, with the host's `headers`, which doesn't follow
// a redirect: `next` is where one goes, in temp memory, or "" for a response,
// which the caller owns.
@(private = "file", require_results)
exchange :: proc(
	request: ^Transfer_Request,
	url: string,
	user_agent: string,
	headers: []Http_Headers_Header,
) -> (
	response: Raw_Response,
	next: string,
	err: Resource_Error,
) {
	if !has_http_scheme(url) {
		return {}, "", resource_error_make(.Other, fmt.tprintf("Unsupported URL %s", url))
	}
	env, attach_err := jni.begin()
	if attach_err != nil {
		return {}, "", failure(env, attach_err)
	}
	defer jni.end(env)
	connection, open_err := open(env, request, url, user_agent, headers)
	if open_err != nil {
		return {}, "", failure(env, open_err)
	}
	global, retain_err := jni.retain(env, connection)
	if retain_err != nil {
		return {}, "", failure(env, retain_err)
	}
	transfer_request_set_cancel_handler(request, support.job_make(global, proc(connection: ^jni.Object) {
				disconnect_from_any_thread(connection^)
			}, proc(connection: ^jni.Object) {
				jni.release(connection^)
			}, support.process_allocator()))
	// A connection that hasn't connected yet ignores `disconnect`.
	if transfer_request_is_cancelled(request) {
		return {}, "", resource_error_make(.Other, "Cancelled")
	}
	return respond(env, connection, &request.resource, url)
}

// A connection for `url`, with the request headers, that hasn't connected.
@(private = "file", require_results)
open :: proc(
	env: jni.Env,
	request: ^Transfer_Request,
	url: string,
	user_agent: string,
	headers: []Http_Headers_Header,
) -> (
	connection: jni.Object,
	err: jni.Error,
) {
	text := jni.new_string(env, url) or_return
	java_url := jni.new_object(env, "java/net/URL", "(Ljava/lang/String;)V", {l = text}) or_return
	connection = jni.call_object(env, java_url, "openConnection", "()Ljava/net/URLConnection;") or_return
	jni.call_void(env, connection, "setInstanceFollowRedirects", "(Z)V", {z = android.JNI_FALSE}) or_return
	jni.call_void(env, connection, "setUseCaches", "(Z)V", {z = android.JNI_FALSE}) or_return
	jni.call_void(env, connection, "setConnectTimeout", "(I)V", {i = TIMEOUT_MILLISECONDS}) or_return
	jni.call_void(env, connection, "setReadTimeout", "(I)V", {i = TIMEOUT_MILLISECONDS}) or_return
	for header in build_request_headers(&request.resource, headers, user_agent, context.temp_allocator) {
		name := jni.new_string(env, header.name) or_return
		value := jni.new_string(env, header.value) or_return
		jni.call_void(
			env,
			connection,
			"setRequestProperty",
			"(Ljava/lang/String;Ljava/lang/String;)V",
			{l = name},
			{l = value},
		) or_return
		env->DeleteLocalRef(name)
		env->DeleteLocalRef(value)
	}
	return connection, nil
}

// Connects, and reads the response of `url`'s `connection`, as `exchange` returns
// it.
@(private = "file", require_results)
respond :: proc(
	env: jni.Env,
	connection: jni.Object,
	resource: ^Resource,
	url: string,
) -> (
	response: Raw_Response,
	next: string,
	err: Resource_Error,
) {
	status, status_err := jni.call_int(env, connection, "getResponseCode", "()I")
	if status_err != nil {
		return {}, "", failure(env, status_err)
	}
	if range_ignored(resource, i64(status)) {
		// Disconnect instead of closing the stream so the stack doesn't drain a
		// large unread body to reuse the connection.
		disconnect(env, connection)
		return {}, "", range_not_supported_error()
	}
	allocator := support.process_allocator()
	response = {
		status    = i64(status),
		headers   = make(Http_Headers, allocator),
		allocator = allocator,
	}
	if headers_err := read_headers(env, connection, &response.headers); headers_err != nil {
		raw_response_destroy(&response)
		return {}, "", failure(env, headers_err)
	}
	switch status {
	case 301, 302, 303, 307, 308:
		for header in response.headers {
			if !support.eq_ignore_ascii_case(header.name, "location") {
				continue
			}
			if target, ok := redirect_url(url, header.value, context.temp_allocator); ok {
				discard_body(env, connection, status)
				raw_response_destroy(&response)
				return {}, target, nil
			}
			break
		}
	}
	if status == 200 || status == 206 {
		response.body.value = make([dynamic]u8, allocator)
		body_err := read_body(env, connection, &response.body.value)
		if body_err != nil {
			response.body.err = failure(env, body_err)
		}
	} else {
		discard_body(env, connection, status)
	}
	return response, "", nil
}

// Appends the response headers of `connection`, in order, to `headers`.
@(private = "file", require_results)
read_headers :: proc(env: jni.Env, connection: jni.Object, headers: ^Http_Headers) -> jni.Error {
	for index := i32(0);; index += 1 {
		jni.frame_begin(env) or_return
		defer jni.frame_end(env)
		value := jni.call_object(env, connection, "getHeaderField", "(I)Ljava/lang/String;", {i = index}) or_return
		if value == nil {
			return nil
		}
		name := jni.call_object(env, connection, "getHeaderFieldKey", "(I)Ljava/lang/String;", {i = index}) or_return
		if name == nil {
			// The status line is a field without a name.
			continue
		}
		name_text := jni.string_text(env, name, context.temp_allocator) or_return
		value_text := jni.string_text(env, value, context.temp_allocator) or_return
		append(
			headers,
			Http_Headers_Header {
				strings.clone(name_text, headers.allocator),
				strings.clone(value_text, headers.allocator),
			},
		)
	}
}

// Reads the body of `connection`'s response into `body`.
@(private = "file", require_results)
read_body :: proc(env: jni.Env, connection: jni.Object, body: ^[dynamic]u8) -> jni.Error {
	length := jni.call_int(env, connection, "getContentLength", "()I") or_return
	stream := jni.call_object(env, connection, "getInputStream", "()Ljava/io/InputStream;") or_return
	defer close(env, stream)
	buffer := env->NewByteArray(BUFFER_SIZE)
	if buffer == nil {
		return .Exception
	}
	// The length is only what the server says.
	body_reserve(body, int(max(length, 0)))
	for {
		read := jni.call_int(env, stream, "read", "([BII)I", {l = buffer}, {i = 0}, {i = BUFFER_SIZE}) or_return
		if read < 0 {
			return nil
		}
		start := len(body)
		resize(body, start + int(read))
		env->GetByteArrayRegion(buffer, 0, read, ([^]android.jbyte)(raw_data(body[start:])))
	}
}

// Makes room for `length` bytes, unless there is no memory for them.
@(private = "file")
body_reserve :: proc(body: ^[dynamic]u8, length: int) {
	support.fallible_scope()
	_ = reserve(body, length)
}

// Closes the body of `connection`'s response with `status` unread, so that the
// connection can serve another request. Leaves no Java exception pending.
@(private = "file")
discard_body :: proc(env: jni.Env, connection: jni.Object, status: i32) {
	// Java throws for `getInputStream` of an error status.
	method: cstring = "getErrorStream" if status >= 400 else "getInputStream"
	stream, err := jni.call_object(env, connection, method, "()Ljava/io/InputStream;")
	if err != nil {
		env->ExceptionClear()
	} else if stream != nil {
		close(env, stream)
	}
}

// Closes `stream`, ignoring any failure. Keeps the exception that is pending, if
// any.
@(private = "file")
close :: proc(env: jni.Env, stream: jni.Object) {
	exception := jni.take_exception(env)
	if jni.call_void(env, stream, "close", "()V") != nil {
		env->ExceptionClear()
	}
	if exception != nil {
		env->Throw(android.jthrowable(exception))
	}
}

// Disconnects `connection`. Leaves no Java exception pending.
@(private = "file")
disconnect :: proc(env: jni.Env, connection: jni.Object) {
	if jni.call_void(env, connection, "disconnect", "()V") != nil {
		env->ExceptionClear()
	}
}

// Disconnects `connection`, a global reference, from any thread, which ends a
// transfer in flight with an exception.
@(private = "file")
disconnect_from_any_thread :: proc(connection: jni.Object) {
	env, err := jni.begin()
	if err != nil {
		return
	}
	defer jni.end(env)
	disconnect(env, connection)
}

// The error for a failed call: the pending Java exception's, which it clears, or
// else `err`'s. In temp memory.
@(private = "file", require_results)
failure :: proc(env: jni.Env, err: jni.Error) -> Resource_Error {
	exception := jni.take_exception(env) if err == .Exception else nil
	if exception == nil {
		return resource_error_make(.Other, fmt.tprintf("JNI failed: %s", jni.error_text(env, err)))
	}
	reason := exception_reason(env, exception)
	message, ok := jni.exception_message(env, exception, context.temp_allocator)
	return resource_error_make(reason, message if ok else "Error processing the request")
}

// The `Reason` for a Java exception: `.Connection` for a host that isn't found, a
// connection that fails or breaks and a timeout, else `.Other`. Leaves no Java
// exception pending.
@(private = "file", require_results)
exception_reason :: proc(env: jni.Env, exception: jni.Object) -> Reason {
	connection_errors := [?]cstring {
		"java/net/UnknownHostException",
		// Also `ConnectException` and `NoRouteToHostException`.
		"java/net/SocketException",
		"java/net/ProtocolException",
		"javax/net/ssl/SSLException",
		// Also `SocketTimeoutException`.
		"java/io/InterruptedIOException",
	}
	for class in connection_errors {
		is_instance, err := jni.is_instance_of(env, exception, class)
		if err != nil {
			env->ExceptionClear()
		}
		if is_instance {
			return .Connection
		}
	}
	return .Other
}
