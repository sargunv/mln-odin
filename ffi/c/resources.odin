package mln_ffi_c

import "base:runtime"
import "core:slice"
import "core:strings"
import "core:sync"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// `runtime.h`'s resource providers: the host's callback that serves a
// runtime's network requests, the routes that say which requests it serves,
// and the request handles it answers through.
//
// A request's handle lives until an answer or a release ends it. Answering
// a request ends its handle whether the answer is taken or refused, and a
// request that ends without an answer fails.

// The header's value for a resource kind.
@(private, require_results)
abi_kind :: proc(kind: mln_engine.Kind) -> mln_resource_kind {
	switch kind {
	case .Unknown:
		return .UNKNOWN
	case .Style:
		return .STYLE
	case .Source:
		return .SOURCE
	case .Tile:
		return .TILE
	case .Glyphs:
		return .GLYPHS
	case .Sprite_Image:
		return .SPRITE_IMAGE
	case .Sprite_JSON:
		return .SPRITE_JSON
	case .Image:
		return .IMAGE
	case .Plugin:
		return .PLUGIN
	}
	return {}
}

// The requests that a route covers: kinds, and the start of their URLs.
//
// `route_destroy` takes the allocator of its URL.
@(private)
Route :: struct {
	kinds:      mln_resource_kind_flags,
	url_prefix: string, // Owned.
}

// The URL is from `allocator`.
@(private)
route_destroy :: proc(self: ^Route, allocator := context.allocator) {
	delete(self.url_prefix, allocator)
	self^ = {}
}

// A resource provider's routes. Without routes, the zero value, it serves every
// request.
@(private)
Routes :: distinct [dynamic]Route // Owned: each route's URL is from the array's allocator.

@(private)
routes_destroy :: proc(self: ^Routes) {
	support.destroy_all(self[:], route_destroy, self.allocator)
	delete(self^)
	self^ = {}
}

#assert(offset_of(mln_resource_route, size) == 0)

// Checks and copies a caller's `count` routes, stepping by each one's
// declared size, which a caller built against later headers may make
// larger. A route smaller than this library's struct, or whose size
// would misalign the next, is rejected.
//
// `routes` is null, or points to `count` readable routes, each of the
// size it declares, whose `url_prefix` is a valid view.
//
// Returns memory from `allocator`; free it with `routes_destroy`.
@(private)
routes_copy :: proc(
	routes: ^mln_resource_route,
	count: uint,
	allocator := context.allocator,
) -> (
	value: Routes,
	err: Error,
) {
	if count == 0 {
		return {}, nil
	}
	if routes == nil {
		return {}, error_invalid_argument("routes must not be null with a nonzero route_count")
	}
	reject :: proc(index: uint, reason: string) -> Error {
		return error_invalid_argumentf("route %d %s", index, reason)
	}
	copied := Routes(make([dynamic]Route, 0, min(count, 1024), allocator))
	defer if err != nil {
		routes_destroy(&copied)
	}
	cursor := routes
	for index in 0 ..< count {
		// The caller's contract makes the route readable, the checks on the
		// sizes before keep it aligned, and it starts with its `size: u32`.
		size := uint((^u32)(cursor)^)
		if size < size_of(mln_resource_route) || size % align_of(mln_resource_route) != 0 {
			return {}, reject(index, "has an invalid size")
		}
		// The route holds at least this struct.
		route := cursor^
		url_prefix, text_err := buffer_text(route.url_prefix, "url_prefix")
		if text_err != nil {
			return {}, reject(index, "has an invalid url_prefix")
		}
		// Bits of the caller's: compared as the integer, unnamed ones included.
		if transmute(u32)route.kinds & ~transmute(u32)KNOWN_RESOURCE_KIND_FLAGS != 0 {
			return {}, reject(index, "has unknown kind bits")
		}
		// Zero kinds cover every kind.
		kinds := MLN_RESOURCE_KIND_FLAG_ALL if route.kinds == {} else route.kinds
		append(&copied, Route{kinds = kinds, url_prefix = strings.clone(url_prefix, allocator)})
		// The next route starts `size` bytes on, within the caller's array, or
		// just past its end after the last.
		cursor = (^mln_resource_route)(uintptr(cursor) + uintptr(size))
	}
	return copied, nil
}

@(private = "file", require_results)
routes_matches :: proc(self: ^Routes, kind: mln_engine.Kind, url: string) -> bool {
	kind_ := u32(abi_kind(kind))
	if len(self) == 0 {
		return true
	}
	for route in self {
		if kind_ < 32 && (transmute(u32)route.kinds >> kind_) & 1 != 0 && strings.has_prefix(url, route.url_prefix) {
			return true
		}
	}
	return false
}

// A request that the host holds a handle to, until it answers or releases
// it.
//
// Always behind a reference. Crosses threads.
@(private = "file")
Request_Object :: struct {
	using arc:         support.Arc,
	request_mutex:     sync.Mutex,
	// nil: it was answered.
	request:           Maybe(mln_engine.Resource_Request), // guarded by request_mutex. Owned.
	// Whether the request took a cancel callback, which it takes once.
	cancel_registered: bool, // atomic
}

// Destroying the request fails it unless it was answered.
@(private = "file")
request_object_destroy :: proc(self: ^Request_Object) {
	if request, ok := &self.request.?; ok {
		mln_engine.resource_request_destroy(request)
	}
}

@(private = "file")
resource_requests := Handle_Table(Request_Object) {
	kind = .Resource_Request,
}

// Ends `handle`, which fails its request if no answer came first, as
// `mln_handle_dispose()` does.
@(private, require_results)
resources_dispose :: proc(handle: mln_resource_request) -> Error {
	object := handle_table_retire(&resource_requests, u64(handle)) or_return
	if object == nil {
		return nil
	}
	defer support.arc_release(object)
	sync.mutex_lock(&object.request_mutex)
	request := object.request
	object.request = nil
	sync.mutex_unlock(&object.request_mutex)
	if request_, ok := &request.?; ok {
		mln_engine.resource_request_destroy(request_)
	}
	return nil
}

// A handle that a queued call carries: discarding the call before it runs
// releases the request, so that a released queue fails it.
@(private = "file")
Pending_Handle :: distinct mln_resource_request // Owned. `NULL`: handed over.

// The handle, which the host owns from here on. Leaves the zero value, whose
// destroy releases nothing.
@(private = "file", require_results)
pending_handle_hand_over :: proc(self: ^Pending_Handle) -> mln_resource_request {
	handle := mln_resource_request(self^)
	self^ = {}
	return handle
}

// Releases the request unless the host has it.
@(private = "file")
pending_handle_destroy :: proc(self: ^Pending_Handle) {
	if self^ == NULL {
		return
	}
	handle := mln_resource_request(self^)
	self^ = {}
	_ = resources_dispose(handle)
}

@(private = "file", require_results)
unix_ms :: proc(timestamp_: mln_engine.Timestamp) -> i64 {
	return support.saturating_mul(i64(timestamp_), 1000)
}

// The timestamp that `unix_ms_` names, to the second, as the cache stores
// them.
@(private = "file", require_results)
timestamp :: proc(unix_ms_: i64) -> mln_engine.Timestamp {
	return mln_engine.Timestamp(unix_ms_ / 1000)
}

// What a provider's callback learns of a request, owned so that a queued
// call can lend it later.
@(private = "file")
Request_Info :: struct {
	fields:                 mln_resource_request_fields,
	requested_url:          Lent_Text, // Owned.
	kind:                   mln_resource_kind,
	loading_method:         mln_resource_loading_method,
	priority:               mln_resource_priority,
	usage:                  mln_resource_usage,
	storage_policy:         mln_resource_storage_policy,
	range:                  mln_resource_range,
	prior_modified_unix_ms: i64,
	prior_expires_unix_ms:  i64,
	prior_etag:             Lent_Text, // Owned.
	prior_data:             mln_engine.Data, // Strong. nil: none.
}

// Copies what it takes from `resource`. Returns memory from `allocator`; free it
// with `request_info_destroy`.
@(private = "file", require_results)
request_info_make :: proc(resource: ^mln_engine.Resource, allocator := context.allocator) -> Request_Info {
	fields: mln_resource_request_fields
	prior, _ := &resource.prior.?
	prior_modified := prior.modified if prior != nil else nil
	prior_expires := prior.caching.expires if prior != nil else nil
	prior_etag := (prior.etag.? or_else "") if prior != nil else ""
	prior_data := support.arc_clone(prior.withheld) if prior != nil else nil
	range, has_range := resource.data_range.?
	if has_range {
		fields += {.RANGE}
	}
	modified, has_modified := prior_modified.?
	if has_modified {
		fields += {.PRIOR_MODIFIED}
	}
	expires, has_expires := prior_expires.?
	if has_expires {
		fields += {.PRIOR_EXPIRES}
	}
	loading_method: mln_resource_loading_method
	switch resource.loading_method {
	case .Cache_Only:
		loading_method = .CACHE_ONLY
	case .Network_Only:
		loading_method = .NETWORK_ONLY
	case .All:
		loading_method = .ALL
	}
	return {
		fields = fields,
		requested_url = lent_text_make(resource.url, allocator),
		kind = abi_kind(resource.kind),
		loading_method = loading_method,
		priority = .REGULAR if resource.priority == .Regular else .LOW,
		usage = .ONLINE if resource.usage == .Online else .OFFLINE,
		storage_policy = .PERMANENT if resource.storage_policy == .Permanent else .VOLATILE,
		range = {start = range[0], end = range[1]},
		prior_modified_unix_ms = unix_ms(modified) if has_modified else 0,
		prior_expires_unix_ms = unix_ms(expires) if has_expires else 0,
		prior_etag = lent_text_make(prior_etag, allocator),
		prior_data = prior_data,
	}
}

// The header's view, valid while `self` is.
@(private = "file", require_results)
request_info_view :: proc(self: ^Request_Info) -> mln_resource_request_info {
	prior_data := self.prior_data.bytes[:] if self.prior_data != nil else nil
	return {
		size = size_of(mln_resource_request_info),
		fields = self.fields,
		requested_url = lent_text_view(&self.requested_url),
		kind = self.kind,
		loading_method = self.loading_method,
		priority = self.priority,
		usage = self.usage,
		storage_policy = self.storage_policy,
		range = self.range,
		prior_modified_unix_ms = self.prior_modified_unix_ms,
		prior_expires_unix_ms = self.prior_expires_unix_ms,
		prior_etag = lent_text_view(&self.prior_etag),
		prior_data = nil if len(prior_data) == 0 else raw_data(prior_data),
		prior_data_size = uint(len(prior_data)),
	}
}

@(private = "file")
request_info_destroy :: proc(self: ^Request_Info) {
	lent_text_destroy(&self.requested_url)
	lent_text_destroy(&self.prior_etag)
	support.arc_release(self.prior_data)
	self^ = {}
}

// Never nil in a `Host_Provider`.
@(private)
Provider_Callback :: mln_resource_provider_callback

// A host's `mln_resource_provider`. Crosses threads.
@(private = "file")
Host_Provider :: struct {
	resource_provider: mln_engine.Resource_Provider,
	registration:      ^Shared_Registration, // Strong.
	callback:          Provider_Callback,
	routes:            Routes, // Owned.
	allocator:         runtime.Allocator, // the box's
}

@(private = "file", rodata)
host_provider_vtable := mln_engine.Resource_Provider_VTable {
	serves  = host_provider_serves,
	request = host_provider_request,
	destroy = host_provider_destroy,
}

// Takes ownership of the strong reference `registration` and of `routes`.
// Returns a box from `allocator`, which any thread may free to; its vtable's
// `destroy` frees it.
@(private, require_results)
host_provider_create :: proc(
	registration: ^Shared_Registration,
	callback: Provider_Callback,
	routes: Routes,
	allocator := context.allocator,
) -> ^mln_engine.Resource_Provider {
	self := new(Host_Provider, allocator)
	self^ = {
		resource_provider = {vtable = &host_provider_vtable},
		registration = registration,
		callback = callback,
		routes = routes,
		allocator = allocator,
	}
	return &self.resource_provider
}

@(private = "file")
host_provider_serves :: proc(self: ^mln_engine.Resource_Provider, kind: mln_engine.Kind, url: string) -> bool {
	provider := container_of(self, Host_Provider, "resource_provider")
	return routes_matches(&provider.routes, kind, url)
}

// Takes ownership of `request`.
@(private = "file")
host_provider_request :: proc(self: ^mln_engine.Resource_Provider, request: mln_engine.Resource_Request) {
	provider := container_of(self, Host_Provider, "resource_provider")
	allocator := provider.allocator
	request := request
	info := request_info_make(&request.resource, allocator)
	object := support.arc_create(Request_Object{request = request}, request_object_destroy, allocator)
	// A full table destroys the request, which fails it.
	handle, err := handle_table_insert(&resource_requests, object)
	if err != nil {
		request_info_destroy(&info)
		return
	}
	Captures :: struct {
		pending:  Pending_Handle, // Owned.
		info:     Request_Info, // Owned.
		callback: Provider_Callback,
	}
	captures := Captures{Pending_Handle(handle), info, provider.callback}
	call := support.task_make(
		captures,
		proc(c_: ^Captures, user_data: User_Data) {
			handle := pending_handle_hand_over(&c_.pending)
			info := request_info_view(&c_.info)
			// The host's provider callback, with its user data, a request view
			// that outlives the call, and the handle it owns.
			c_.callback(rawptr(user_data), &info, handle)
		},
		proc(c_: ^Captures) {
			pending_handle_destroy(&c_.pending)
			request_info_destroy(&c_.info)
		},
		allocator,
	)
	registration_deliver(&provider.registration.registration, call)
}

// Lets go of the registration, destroys the routes, and frees the box.
@(private = "file")
host_provider_destroy :: proc(self: ^mln_engine.Resource_Provider) {
	provider := container_of(self, Host_Provider, "resource_provider")
	support.arc_release(provider.registration)
	routes_destroy(&provider.routes)
	free(provider, provider.allocator)
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_runtime_set_resource_provider :: proc(
	runtime_: mln_runtime_,
	provider: ^mln_resource_provider,
	completion: ^mln_completion,
) -> Error {
	object := runtime_resolve(runtime_) or_return
	defer support.arc_release(object)
	if provider == nil {
		pending := pending_completion_optional(completion) or_return
		return error_from_error(mln_runtime.runtime_clear_resource_provider(&object.runtime, command_reply(pending)))
	}
	given := read_sized(provider) or_return
	callback, checked := registration_make(
		"provider",
		given.callback,
		given.user_data,
		given.release_user_data,
		given.queue,
	) or_return
	registration := shared_registration_create(checked)
	defer support.arc_release(registration)
	routes := routes_copy(given.routes, given.route_count) or_return
	defer routes_destroy(&routes)
	pending := pending_completion_optional(completion) or_return
	// The runtime owns the user data from before the command goes out,
	// since it may replace the provider, and drop it, before this call
	// returns.
	claim := registration_claim(&registration.registration)
	defer claim_destroy(&claim)
	host := host_provider_create(support.arc_clone(registration), callback, routes)
	routes = {}
	error_from_error(
		mln_runtime.runtime_set_resource_provider(&object.runtime, host, command_reply(pending)),
	) or_return
	claim_commit(&claim)
	return nil
}

// `ok` is false for a value of the host's that the headers don't name.
@(private = "file", require_results)
resources_error_reason :: proc(reason: mln_resource_error_reason) -> (value: mln_engine.Reason, ok: bool) {
	#partial switch reason {
	case .OTHER:
		return .Other, true
	case .NOT_FOUND:
		return .Not_Found, true
	case .SERVER:
		return .Server, true
	case .CONNECTION:
		return .Connection, true
	case .RATE_LIMIT:
		return .Rate_Limit, true
	}
	return
}

// The library's error for a reason the headers name, `.Other` for any other.
// Copies `message`; the error lives in temp memory.
@(private, require_results)
resource_error :: proc(
	reason: mln_resource_error_reason,
	message: string,
	retry_after: Maybe(mln_engine.Timestamp),
) -> mln_engine.Resource_Error {
	return mln_engine.resource_error_with_retry_after(
		resources_error_reason(reason) or_else .Other,
		message,
		retry_after,
	)
}

// Whether the headers name `reason`.
@(private, require_results)
is_error_reason :: proc(reason: mln_resource_error_reason) -> bool {
	_, named := resources_error_reason(reason)
	return named
}

// Returns memory from `allocator`; free it with `mln_engine.response_destroy`.
@(private = "file", require_results)
failed :: proc(message: string, allocator := context.allocator) -> mln_engine.Response {
	return mln_engine.response_error(mln_engine.resource_error_make(.Other, message), allocator)
}

// What a host's answer to a resource request does.
@(private)
Host_Answer :: union #no_nil {
	Host_Answer_Respond,
	Host_Answer_Pass_Through,
}

// Owned: free it with `mln_engine.response_destroy`, or hand it on to
// `mln_engine.resource_request_respond`.
@(private)
Host_Answer_Respond :: distinct mln_engine.Response

@(private)
Host_Answer_Pass_Through :: struct {}

// What a host's answer does: hands the request back to the library, or
// responds with the response that it describes.
//
// A malformed view in it, or too small a `size`, refuses the answer. A
// response whose contents the library can't take, such as unknown `fields`
// bits or status, becomes a failure that names what is wrong.
//
// `response` is null or points to a readable `mln_resource_response` of the
// `size` it declares, whose views are valid.
//
// Returns memory from `allocator`.
@(private)
host_answer :: proc(
	response: ^mln_resource_response,
	allocator := context.allocator,
) -> (
	value: Host_Answer,
	err: Error,
) {
	if response == nil {
		return {}, error_invalid_argument("response must not be null")
	}
	if uint(response.size) < size_of(mln_resource_response) {
		return {}, error_invalid_argument("mln_resource_response.size is too small")
	}
	// The size covers every member.
	if response.status == .PASS_THROUGH {
		return Host_Answer_Pass_Through{}, nil
	}
	// The booleans are read as bytes, since a host may store any value in a C
	// `bool`.
	must_revalidate := (^u8)(&response.must_revalidate)^ != 0
	no_store := (^u8)(&response.no_store)^ != 0
	etag := buffer_text(response.etag, "etag") or_return
	error_message_ := buffer_text(response.error_message, "error_message") or_return

	// Compared as integers, since a host may store any value in an enum or
	// set any bit.
	if transmute(u32)response.fields & ~transmute(u32)KNOWN_RESOURCE_RESPONSE_FIELDS != 0 {
		return respond_failed("mln_resource_response.fields contains unknown bits", allocator), nil
	}
	if u32(response.status) > u32(mln_resource_response_status.NOT_MODIFIED) {
		return respond_failed("resource provider returned an unknown response status", allocator), nil
	}
	if response.byte_count != 0 && response.bytes == nil {
		return respond_failed("resource provider returned a null byte buffer", allocator), nil
	}
	set :: proc(
		response: ^mln_resource_response,
		bit: mln_resource_response_field,
		unix_ms_: i64,
	) -> Maybe(mln_engine.Timestamp) {
		return timestamp(unix_ms_) if bit in response.fields else nil
	}
	body: mln_engine.Response_Body
	#partial switch response.status {
	case .OK:
		// The caller's contract makes `byte_count` bytes readable.
		bytes := slice.clone_to_dynamic(slice.from_ptr(response.bytes, int(response.byte_count)), allocator)
		body = mln_engine.Response_Body_Data(mln_wire.shared_bytes_create(bytes, allocator))
	case .NO_CONTENT:
		body = mln_engine.Response_Body_No_Content{}
	case .NOT_MODIFIED:
		body = mln_engine.Response_Body_Not_Modified{}
	case .ERROR:
		message := "resource provider failed" if error_message_ == "" else error_message_
		retry_after := set(response, .RETRY_AFTER, response.retry_after_unix_ms)
		error := resource_error(response.error_reason, message, retry_after)
		body = mln_engine.resource_error_clone(error, allocator)
	case:
		return respond_failed("resource provider returned an unknown response status", allocator), nil
	}
	native := mln_engine.response_no_content(allocator)
	native.body = body
	native.modified = set(response, .MODIFIED, response.modified_unix_ms)
	if etag != "" {
		native.etag = strings.clone(etag, allocator)
	}
	native.caching = {
		expires         = set(response, .EXPIRES, response.expires_unix_ms),
		must_revalidate = must_revalidate,
	}
	native.no_store = no_store
	return Host_Answer_Respond(native), nil
}

// `failed(message)` as the host's answer. Returns memory from `allocator`.
@(private = "file", require_results)
respond_failed :: proc(message: string, allocator: runtime.Allocator) -> Host_Answer {
	return Host_Answer_Respond(failed(message, allocator))
}

// Ends `handle` and returns its request, which the caller answers.
@(private = "file")
request_take :: proc(handle: mln_resource_request) -> (request: mln_engine.Resource_Request, err: Error) {
	object := handle_table_remove(&resource_requests, u64(handle)) or_return
	defer support.arc_release(object)
	sync.mutex_lock(&object.request_mutex)
	taken := object.request
	object.request = nil
	sync.mutex_unlock(&object.request_mutex)
	if waiting, ok := taken.?; ok {
		return waiting, nil
	}
	return {}, error_invalid_state("the resource request was answered")
}

// A failure ends `handle` too.
//
// Each pointer is null or valid for the header's use of it.
@(private)
mln_resource_request_complete :: proc(handle: mln_resource_request, response: ^mln_resource_response) -> Error {
	complete :: proc(handle: mln_resource_request, response: ^mln_resource_response) -> Error {
		answer_to_send := host_answer(response) or_return
		// Zeroed once the request has it.
		defer if respond, ok := &answer_to_send.(Host_Answer_Respond); ok {
			mln_engine.response_destroy((^mln_engine.Response)(respond))
		}
		request := request_take(handle) or_return
		// The request refuses an answer once the library cancelled it.
		switch given in answer_to_send {
		case Host_Answer_Respond:
			response := mln_engine.Response(given)
			answer_to_send = Host_Answer_Respond{}
			return error_from_error(mln_engine.resource_request_respond(request, response))
		case Host_Answer_Pass_Through:
			return error_from_error(mln_engine.resource_request_pass_through(request))
		}
		return nil
	}
	err := complete(handle, response)
	if err != nil {
		_ = resources_dispose(handle)
	}
	return err
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_resource_request_is_cancelled :: proc(handle: mln_resource_request, out_cancelled: ^bool) -> Error {
	require_non_null(out_cancelled, "out_cancelled") or_return
	object := handle_table_get(&resource_requests, u64(handle)) or_return
	defer support.arc_release(object)
	cancelled := true
	if sync.guard(&object.request_mutex) {
		if request, ok := &object.request.?; ok {
			cancelled = mln_engine.resource_request_is_cancelled(request)
		}
	}
	out_cancelled^ = cancelled
	return nil
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_resource_request_set_cancel_callback :: proc(
	handle: mln_resource_request,
	handler: ^mln_resource_request_cancel_handler,
	out_cancelled: ^bool,
) -> Error {
	given := read_sized(handler) or_return
	require_non_null(out_cancelled, "out_cancelled") or_return
	callback, checked := registration_make(
		"cancel handler",
		given.callback,
		given.user_data,
		given.release_user_data,
		given.queue,
	) or_return
	registration := shared_registration_create(checked)
	defer support.arc_release(registration)
	object := handle_table_get(&resource_requests, u64(handle)) or_return
	defer support.arc_release(object)
	if sync.atomic_exchange_explicit(&object.cancel_registered, true, .Acq_Rel) {
		return error_invalid_state("the resource request has a cancel callback already")
	}
	Cancel_Call :: struct {
		callback: mln_resource_request_cancel_callback,
		handle:   mln_resource_request, // Borrowed: valid until its owner ends it.
	}
	Captures :: struct {
		cancel:    ^Shared_Registration, // Strong.
		call:      Cancel_Call,
		allocator: runtime.Allocator,
	}
	captures := Captures{support.arc_clone(registration), {callback, handle}, context.allocator}
	on_cancel := support.job_make(
	captures,
	proc(c_: ^Captures) {
		call := support.task_make(
			c_.call,
			proc(c_: ^Cancel_Call, user_data: User_Data) {
				// The host's cancel callback, with its user data and the
				// handle it borrows.
				c_.callback(rawptr(user_data), c_.handle)
			},
			c_.allocator,
		)
		registration_deliver(&c_.cancel.registration, call)
		// The registration releases its user data as the callback
		// returns, or in the queue's dispatch after it.
	},
	proc(c_: ^Captures) {support.arc_release(c_.cancel)},
	)
	registered: mln_style.Error
	if sync.guard(&object.request_mutex) {
		if request, ok := &object.request.?; ok {
			registered = mln_engine.resource_request_on_cancel(request, on_cancel)
		} else {
			support.job_discard(&on_cancel)
			registered = mln_style.error_invalid_state("the resource request was answered")
		}
	}
	cancelled := false
	if registered == nil {
		// A cancel that already ran holds the registration until this
		// accepts it, and its release waits for that.
		registration_accept(&registration.registration)
	} else if registered.kind == .Cancelled {
		// The callback never runs, and the user data stays with the caller.
		cancelled = true
	} else {
		return error_from_error(registered)
	}
	out_cancelled^ = cancelled
	return nil
}
