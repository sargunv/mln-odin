package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:slice"
import "core:strings"
import "core:sync"
import NS "core:sys/darwin/Foundation"
import "mln:support"

// `NSURLSession` as the `Http_Transport` on Apple platforms: the system's
// TLS, trust store, proxy settings and HTTP/2.
//
// The session follows redirects itself and has no URL cache (the ambient
// cache is the file source's own). It sends the request headers of
// `build_request_headers` (`Range`, `If-None-Match` or `If-Modified-Since`,
// `Accept`, `User-Agent`, plus `Accept-Encoding: identity` with a `Range`,
// since a range of a compressed body can't be decompressed). The response
// headers the file source reads go to the `Raw_Response`; `NSHTTPURLResponse`
// joins a header's lines with commas. Errors map to `Reason`s by their
// `NSURLErrorDomain` code, with the `NSError`'s localized description as the
// message.
//
// The host's headers (`Transfer_Request.headers`) go with the request too.
// The session's delegate drops them from a redirect that leaves the origin,
// rebuilding the transport's own headers (including default `Accept` and
// `User-Agent`) from the resource.
//
// The transport, its delegate and the responses they build are from
// `support.process_allocator()`: the session releases its delegate, and
// finishes the transfers still in flight, on its own threads after the
// transport's last reference has gone.

// Whether the library makes HTTP requests with this system's own transport.
HAS_HTTP_TRANSPORT :: true

// How long a transfer may go without receiving data before it fails with
// a timeout: bounds a stalled connection or handshake without capping a
// slow download that still progresses (`NSURLSession`'s default is 60 s).
@(private = "file")
IDLE_TIMEOUT_SECONDS :: NS.TimeInterval(30.0)

// `MLNNetworkConfiguration`'s limit (`NSURLSession`'s default is 6).
@(private = "file")
MAXIMUM_CONNECTIONS_PER_HOST :: NS.Integer(8)

// The response headers a `Response` reads.
@(private = "file")
RESPONSE_HEADERS :: [10]string {
	"Last-Modified",
	"ETag",
	"Cache-Control",
	"Expires",
	"Date",
	"Age",
	"Retry-After",
	"X-Rate-Limit-Reset",
	"Content-Type",
	"Content-Range",
}

// State for one in-flight `NSURLSessionDataTask`, tracked by its
// `taskIdentifier` across the delegate's callbacks. What the delegate adds to
// it is from `support.process_allocator()`.
@(private = "file")
Active_Task :: struct {
	request:  Transfer_Request, // Owned.
	status:   Maybe(i64),
	headers:  Http_Headers, // Owned.
	body:     [dynamic]u8, // Owned.
	// Set when `didReceiveResponse` cancels the task; `didCompleteWithError`
	// delivers this error instead of the resulting `NSURLErrorCancelled`.
	rejected: Resource_Error, // Owned: a clone; nil for none.
}

// Takes ownership of `request`.
@(private = "file", require_results)
active_task_make :: proc(request: Transfer_Request) -> Active_Task {
	allocator := support.process_allocator()
	return {request = request, headers = make(Http_Headers, allocator), body = make([dynamic]u8, allocator)}
}

// Ends the request without a response.
@(private = "file")
active_task_destroy :: proc(self: ^Active_Task) {
	allocator := support.process_allocator()
	transfer_request_destroy(&self.request)
	http_headers_destroy(&self.headers, allocator)
	delete(self.body)
	resource_error_destroy(&self.rejected, allocator)
	self^ = {}
}

// The tasks in flight, by their `taskIdentifier`, which the transport and its
// delegate share. Crosses threads.
@(private = "file")
Task_Map :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	tasks:     map[NS.UInteger]Active_Task, // guarded by mutex. Owned.
}

// Ends the requests of the tasks left, without a response.
@(private = "file")
task_map_destroy :: proc(self: ^Task_Map) {
	for _, &active in self.tasks {
		active_task_destroy(&active)
	}
	delete(self.tasks)
}

// What a `Session_Delegate` holds.
@(private = "file")
Delegate_State :: struct {
	user_agent: ^support.Shared_String, // Strong.
	tasks:      ^Task_Map, // Strong.
}

@(private = "file")
delegate_state_destroy :: proc(self: ^Delegate_State) {
	support.arc_release(self.user_agent)
	support.arc_release(self.tasks)
	self^ = {}
}

// The session's delegate: drops the host's headers on a cross-origin
// redirect (restoring the default `User-Agent`), cancels a ranged
// request whose response is 200 before the body transfers, and buffers
// the body of allowed responses.
//
// The session retains it until it is invalidated and its last task is done.
@(private = "file", objc_class = "MLNOdinSessionDelegate", objc_superclass = NS.Object, objc_implement, objc_ivar = Delegate_State, objc_context_provider = session_delegate_context_provider)
Session_Delegate :: struct {
	using _: NS.Object,
	using _: NS.URLSessionDataDelegate,
}

// The delegate's methods run on the session's serial delegate queue, whose
// threads aren't the library's: nothing frees such a thread's own temp
// allocator, which keeps 4 MiB once it is used, when the thread ends. So each
// method has temp memory of its own (`method_arena`) for what it calls.
@(private = "file")
session_delegate_context_provider :: proc "c" (self: ^Session_Delegate) -> runtime.Context {
	return support.thread_context(support.process_allocator())
}

// The temp memory of one call of a delegate's method, which allocates nothing
// until it is used. Free it with `runtime.arena_destroy`.
@(private = "file", require_results)
method_arena :: proc() -> runtime.Arena {
	return {backing_allocator = support.process_allocator(), minimum_block_size = 4096}
}

// The layout that every Objective-C block starts with (Clang's block ABI).
@(private = "file")
Block_Literal :: struct {
	isa:        rawptr,
	flags:      i32,
	reserved:   i32,
	invoke:     rawptr,
	descriptor: rawptr,
}

// Calls a redirect's completion handler, a block, which Odin has no call syntax
// for. A nil `request` stops the redirect.
@(private = "file")
redirect_handler_call :: proc "contextless" (
	completion_handler: ^Objc_Block(proc "c" (request: ^NS.URLRequest)),
	request: ^NS.URLRequest,
) {
	invoke := (proc "c" (block: rawptr, request: ^NS.URLRequest))((^Block_Literal)(completion_handler).invoke)
	invoke(completion_handler, request)
}

// Calls a response's completion handler, a block.
@(private = "file")
response_handler_call :: proc "contextless" (
	completion_handler: ^Objc_Block(proc "c" (disposition: NS.URLSessionResponseDisposition)),
	disposition: NS.URLSessionResponseDisposition,
) {
	invoke := (proc "c" (block: rawptr, disposition: NS.URLSessionResponseDisposition))(
		(^Block_Literal)(completion_handler).invoke,
	)
	invoke(completion_handler, disposition)
}

@(private = "file", objc_type = Session_Delegate, objc_name = "willPerformHTTPRedirection", objc_selector = "URLSession:task:willPerformHTTPRedirection:newRequest:completionHandler:", objc_implement)
session_delegate_will_perform_http_redirection :: proc(
	self: ^Session_Delegate,
	_session: ^NS.URLSession,
	task: ^NS.URLSessionTask,
	response: ^NS.HTTPURLResponse,
	request: ^NS.URLRequest,
	completion_handler: ^Objc_Block(proc "c" (request: ^NS.URLRequest)),
) {
	support.autorelease_scope()
	temp := method_arena()
	defer runtime.arena_destroy(&temp)
	context.temp_allocator = runtime.arena_allocator(&temp)
	redirect := session_delegate_redirect(self, task, response, request)
	redirect_handler_call(completion_handler, redirect)
}

@(private = "file", objc_type = Session_Delegate, objc_name = "didCompleteWithError", objc_selector = "URLSession:task:didCompleteWithError:", objc_implement)
session_delegate_did_complete_with_error :: proc(
	self: ^Session_Delegate,
	_session: ^NS.URLSession,
	task: ^NS.URLSessionTask,
	error: ^NS.Error,
) {
	support.autorelease_scope()
	temp := method_arena()
	defer runtime.arena_destroy(&temp)
	context.temp_allocator = runtime.arena_allocator(&temp)
	allocator := support.process_allocator()
	active, found := task_map_remove(intrinsics.objc_ivar_get(self).tasks, task->taskIdentifier())
	if !found {
		return
	}
	defer active_task_destroy(&active)
	result: Raw_Response_Result
	if active.rejected != nil {
		result.err = active.rejected
	} else if error != nil {
		result.err = resource_error_make(reason(error->code()), error->localizedDescription()->odinString())
	} else if status, ok := active.status.?; ok {
		result.value = Raw_Response {
			status = status,
			headers = active.headers,
			body = {value = active.body},
			stale = false,
			allocator = allocator,
		}
		active.headers = {}
		active.body = {}
	} else {
		result.err = resource_error_make(.Other, "Response class is not NSHTTPURLResponse")
	}
	// After a caller cancel (NSURLErrorCancelled), `transfer_request_finish`
	// drops the result.
	request := active.request
	active.request = {}
	transfer_request_finish(request, result, allocator)
}

@(private = "file", objc_type = Session_Delegate, objc_name = "didReceiveResponse", objc_selector = "URLSession:dataTask:didReceiveResponse:completionHandler:", objc_implement)
session_delegate_did_receive_response :: proc(
	self: ^Session_Delegate,
	_session: ^NS.URLSession,
	data_task: ^NS.URLSessionDataTask,
	response: ^NS.URLResponse,
	completion_handler: ^Objc_Block(proc "c" (disposition: NS.URLSessionResponseDisposition)),
) {
	support.autorelease_scope()
	temp := method_arena()
	defer runtime.arena_destroy(&temp)
	context.temp_allocator = runtime.arena_allocator(&temp)
	allocator := support.process_allocator()
	disposition := NS.URLSessionResponseDisposition.Cancel
	{
		tasks := intrinsics.objc_ivar_get(self).tasks
		sync.guard(&tasks.mutex)
		if active, found := &tasks.tasks[data_task->taskIdentifier()]; found {
			if response->isKindOfClass(intrinsics.objc_find_class("NSHTTPURLResponse")) {
				http := (^NS.HTTPURLResponse)(response)
				status := i64(http->statusCode())
				if range_ignored(&active.request.resource, status) {
					active_task_reject(active, range_not_supported_error())
				} else {
					active.status = status
					http_headers_destroy(&active.headers, allocator)
					active.headers = response_headers(http, allocator)
					clear(&active.body)
					disposition = .Allow
				}
			} else {
				active_task_reject(active, resource_error_make(.Other, "Response class is not NSHTTPURLResponse"))
			}
		}
	}
	response_handler_call(completion_handler, disposition)
}

@(private = "file", objc_type = Session_Delegate, objc_name = "didReceiveData", objc_selector = "URLSession:dataTask:didReceiveData:", objc_implement)
session_delegate_did_receive_data :: proc(
	self: ^Session_Delegate,
	_session: ^NS.URLSession,
	data_task: ^NS.URLSessionDataTask,
	data: ^NS.Data,
) {
	support.autorelease_scope()
	temp := method_arena()
	defer runtime.arena_destroy(&temp)
	context.temp_allocator = runtime.arena_allocator(&temp)
	out_of_memory := false
	{
		tasks := intrinsics.objc_ivar_get(self).tasks
		sync.guard(&tasks.mutex)
		active, found := &tasks.tasks[data_task->taskIdentifier()]
		if !found {
			return
		}
		status := active.status.? or_else 0
		if status != 200 && status != 206 {
			return
		}
		length := int(data->length())
		if !body_try_reserve(&active.body, length) {
			active_task_reject(active, resource_error_make(.Other, "Out of memory reading HTTP response"))
			out_of_memory = true
		} else {
			// `NSURLSession` doesn't change `data` during this callback.
			append(&active.body, ..slice.from_ptr((^u8)(data->bytes()), length))
		}
	}
	if out_of_memory {
		data_task->cancel()
	}
}

@(private = "file", objc_type = Session_Delegate, objc_name = "dealloc", objc_selector = "dealloc", objc_implement)
session_delegate_dealloc :: proc(self: ^Session_Delegate) {
	delegate_state_destroy(intrinsics.objc_ivar_get(self))
	intrinsics.objc_super(self)->dealloc()
}

// Takes ownership of both arguments, one strong reference each. Returns a +1
// delegate: the caller releases it.
@(private = "file", require_results)
session_delegate_create :: proc(user_agent: ^support.Shared_String, tasks: ^Task_Map) -> ^Session_Delegate {
	self := Session_Delegate.alloc()->init()
	intrinsics.objc_ivar_get(self)^ = {
		user_agent = user_agent,
		tasks      = tasks,
	}
	return self
}

// One `NSURLSession` for the file source's transfers, which run on the
// session's own threads. Destroying the transport lets the transfers in flight
// finish, then releases the session.
//
// Always behind an Arc, whose one count its interface,
// `&transport.http_transport`, shares. Crosses threads.
@(private)
NSURL_Session_Transport :: struct {
	using arc:      support.Arc,
	http_transport: Http_Transport,
	session:        ^NS.URLSession, // Strong (+1).
	tasks:          ^Task_Map, // Strong.
	user_agent:     ^support.Shared_String, // Strong.
}

// Copies `user_agent`. Returns a strong reference to memory from
// `support.process_allocator()`; release it with `support.arc_release`.
@(private = "file", require_results)
nsurl_session_transport_create :: proc(user_agent: string) -> ^NSURL_Session_Transport {
	support.autorelease_scope()
	allocator := support.process_allocator()
	user_agent_ := support.shared_string_create(user_agent, allocator)
	configuration := NS.URLSessionConfiguration.defaultSessionConfiguration()
	configuration->setURLCache(nil)
	configuration->setRequestCachePolicy(.ReloadIgnoringLocalCacheData)
	configuration->setTimeoutIntervalForRequest(IDLE_TIMEOUT_SECONDS)
	configuration->setHTTPMaximumConnectionsPerHost(MAXIMUM_CONNECTIONS_PER_HOST)
	tasks := support.arc_create(
		Task_Map{tasks = make(map[NS.UInteger]Active_Task, allocator)},
		task_map_destroy,
		allocator,
	)
	delegate := session_delegate_create(support.arc_clone(user_agent_), support.arc_clone(tasks))
	// The session makes its own serial delegate queue, on which every delegate
	// callback runs, and retains the delegate until it is invalidated.
	session := NS.URLSession.sessionWithConfiguration(configuration, delegate, nil)
	session->retain()
	delegate->release()
	self := support.arc_create(
		NSURL_Session_Transport{session = session, tasks = tasks, user_agent = user_agent_},
		nsurl_session_transport_destroy,
		allocator,
	)
	self.http_transport = {
		owner  = &self.arc,
		vtable = &nsurl_session_transport_vtable,
	}
	return self
}

// The platform's transport, whose requests send `user_agent`, which it copies,
// by default: a strong reference, to release with `http_transport_release`.
//
// It takes no allocator, and lives in `support.process_allocator()`: the
// transfers in flight when its last reference goes finish after that, on the
// session's threads.
@(private, require_results)
default_transport :: proc(user_agent: string) -> ^Http_Transport {
	return &nsurl_session_transport_create(user_agent).http_transport
}

// Lets the session's tasks finish.
@(private = "file")
nsurl_session_transport_destroy :: proc(self: ^NSURL_Session_Transport) {
	if self.session != nil {
		// A session stays alive until it is invalidated.
		self.session->finishTasksAndInvalidate()
		self.session->release()
	}
	support.arc_release(self.tasks)
	support.arc_release(self.user_agent)
}

@(private = "file", rodata)
nsurl_session_transport_vtable := Http_Transport_VTable {
	start = nsurl_session_transport_start,
}

// `Http_Transport_VTable.start` of an `NSURL_Session_Transport`. Takes
// ownership of `request`.
@(private = "file")
nsurl_session_transport_start :: proc(http_transport: ^Http_Transport, request: Transfer_Request) {
	self := container_of(http_transport, NSURL_Session_Transport, "http_transport")
	request := request
	if transfer_request_is_cancelled(&request) {
		transfer_request_destroy(&request)
		return
	}
	support.autorelease_scope()
	allocator := support.process_allocator()
	url_request_ := url_request(&request, support.shared_string_text(self.user_agent))
	if url_request_ == nil {
		transfer_request_finish(request, {err = resource_error_make(.Other, "Invalid URL")}, allocator)
		return
	}

	// The task, for the cancel handler, which has to be set before
	// `tasks` takes `request`.
	slot := support.arc_create(Task_Slot{}, task_slot_destroy, allocator)
	defer support.arc_release(slot)
	cancel_handler := support.job_make(support.arc_clone(slot), task_slot_cancel, proc(captured: ^^Task_Slot) {
			support.arc_release(captured^)
		}, allocator)
	transfer_request_set_cancel_handler(&request, cancel_handler)

	task := self.session->dataTaskWithRequest(url_request_)
	task_id := task->taskIdentifier()
	{
		sync.guard(&self.tasks.mutex)
		self.tasks.tasks[task_id] = active_task_make(request)
	}
	// A transfer cancelled meanwhile, which ends once the locks are released.
	cancelled: Active_Task
	defer active_task_destroy(&cancelled)
	{
		sync.guard(&slot.mutex)
		if slot.cancelled {
			cancelled, _ = task_map_remove(self.tasks, task_id)
			task->cancel()
			return
		}
		task->retain()
		slot.task = task
	}
	task->resume()
}

// A transfer's task, until its request ends. The transfer's start and its
// cancel handler share it. Crosses threads.
@(private = "file")
Task_Slot :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	task:      ^NS.URLSessionDataTask, // guarded by mutex. Strong (+1); nil for none.
	cancelled: bool, // guarded by mutex
}

@(private = "file")
task_slot_destroy :: proc(self: ^Task_Slot) {
	if self.task != nil {
		self.task->release()
	}
}

// The request for `request`'s resource, with the headers it sends. nil
// when NSURL can't parse the URL. Autoreleased.
@(private = "file", require_results)
url_request :: proc(request: ^Transfer_Request, user_agent: string) -> ^NS.MutableURLRequest {
	text := NS.to_ns_string(request.resource.url)
	if text == nil {
		return nil
	}
	defer text->release()
	url := NS.URL.URLWithString(text)
	if url == nil {
		return nil
	}
	url_request_ := NS.MutableURLRequest.requestWithURL(url)
	headers := build_request_headers(&request.resource, request.headers[:], user_agent)
	defer http_headers_destroy(&headers)
	set_headers(url_request_, headers[:])
	return url_request_
}

// The response headers a `Response` reads, from `response`. Returns memory
// from `allocator`; free it with `http_headers_destroy`.
@(private = "file", require_results)
response_headers :: proc(response: ^NS.HTTPURLResponse, allocator := context.allocator) -> Http_Headers {
	headers := make(Http_Headers, 0, len(RESPONSE_HEADERS), allocator)
	for name in RESPONSE_HEADERS {
		ns_name := NS.to_ns_string(name)
		defer ns_name->release()
		value := response->valueForHTTPHeaderField(ns_name)
		if value != nil {
			append(
				&headers,
				Http_Headers_Header{strings.clone(name, allocator), strings.clone(value->odinString(), allocator)},
			)
		}
	}
	return headers
}

// The `NSURLErrorDomain` codes that are `Reason.Connection`s.
@(private = "file")
@(rodata)
connection_errors := [9]NS.Integer {
	NS.URLErrorNetworkConnectionLost,
	NS.URLErrorCannotFindHost,
	NS.URLErrorCannotConnectToHost,
	NS.URLErrorDNSLookupFailed,
	NS.URLErrorNotConnectedToInternet,
	NS.URLErrorInternationalRoamingOff,
	NS.URLErrorCallIsActive,
	NS.URLErrorDataNotAllowed,
	NS.URLErrorTimedOut,
}

// The `Reason` for an `NSURLErrorDomain` code.
@(private = "file", require_results)
reason :: proc(code: NS.Integer) -> Reason {
	if code == NS.URLErrorBadServerResponse {
		// 5xx errors
		return .Server
	}
	return .Connection if slice.contains(connection_errors[:], code) else .Other
}

// Sets each of `headers` on `request`, which copies them.
@(private = "file")
set_headers :: proc(request: ^NS.MutableURLRequest, headers: []Http_Headers_Header) {
	for header in headers {
		value, name := NS.to_ns_string(header.value), NS.to_ns_string(header.name)
		request->setValue(value, name)
		value->release()
		name->release()
	}
}

// Keeps a clone of `err`, and frees the error before it.
@(private = "file")
active_task_reject :: proc(self: ^Active_Task, err: Resource_Error) {
	allocator := support.process_allocator()
	resource_error_destroy(&self.rejected, allocator)
	self.rejected = resource_error_clone(err, allocator)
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

// Takes the task out of the map. The caller owns it, and destroys it without
// the lock.
@(private = "file", require_results)
task_map_remove :: proc(self: ^Task_Map, task_id: NS.UInteger) -> (active: Active_Task, ok: bool) {
	sync.guard(&self.mutex)
	active = self.tasks[task_id] or_return
	delete_key(&self.tasks, task_id)
	return active, true
}

// The request that follows a redirect: `request` itself within the origin of
// `response`'s, else one without the host's headers (autoreleased). nil stops:
// the task finishes with the redirect itself.
@(private = "file", require_results)
session_delegate_redirect :: proc(
	self: ^Session_Delegate,
	task: ^NS.URLSessionTask,
	response: ^NS.HTTPURLResponse,
	request: ^NS.URLRequest,
) -> ^NS.URLRequest {
	// Messages to nil return nil, and nil's `odinString` is "", which has no
	// origin.
	from := response->URL()->absoluteString()->odinString()
	to := request->URL()->absoluteString()->odinString()
	if same_origin(from, to) {
		return request
	}
	url := request->URL()
	if url == nil {
		return nil
	}
	state := intrinsics.objc_ivar_get(self)
	headers: Http_Headers
	{
		sync.guard(&state.tasks.mutex)
		active, found := &state.tasks.tasks[task->taskIdentifier()]
		if !found {
			return nil
		}
		headers = build_request_headers(
			&active.request.resource,
			{},
			support.shared_string_text(state.user_agent),
			context.temp_allocator,
		)
	}
	redirect := NS.MutableURLRequest.requestWithURL(url)
	set_headers(redirect, headers[:])
	return redirect
}

// The cancel handler of the transfer whose task is in the captured slot, or
// will be.
@(private = "file")
task_slot_cancel :: proc(captured: ^^Task_Slot) {
	slot := captured^
	sync.guard(&slot.mutex)
	slot.cancelled = true
	if task := slot.task; task != nil {
		slot.task = nil
		task->cancel()
		task->release()
	}
}
