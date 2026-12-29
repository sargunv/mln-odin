package mln_engine

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:sync"
import mln_style "mln:style"
import "mln:support"

// How a runtime loads resources: a host's resource provider in front of the
// network, and the headers that its resource transform may add.

// Serves a runtime's network requests in place of the library.
//
// A closure over a `Resource_Request` is a provider that serves every request
// (`resource_provider_from_closure`). The library loads only `http` and
// `https`, so without a resource transform, a request for another scheme that
// no provider serves fails at once.
//
// Held as an owned `^Resource_Provider`: the implementation embeds this
// interface and finds itself with `container_of`. Crosses threads.
Resource_Provider :: struct {
	vtable: ^Resource_Provider_VTable,
}

// The methods of `Resource_Provider`.
Resource_Provider_VTable :: struct {
	// nil: true.
	serves:  proc(self: ^Resource_Provider, kind: Kind, url: string) -> bool,
	// Takes ownership of `request`.
	request: proc(self: ^Resource_Provider, request: Resource_Request),
	// Frees the implementation.
	destroy: proc(self: ^Resource_Provider),
}

// Whether the provider serves a request for a resource of `kind` at
// `url`. The library loads the requests that the provider doesn't
// serve. True for a provider without the slot.
@(require_results)
resource_provider_serves :: proc(self: ^Resource_Provider, kind: Kind, url: string) -> bool {
	if self.vtable.serves == nil {
		return true
	}
	return self.vtable.serves(self, kind, url)
}

// Serves `request`: answer it with `resource_request_respond`, or hand
// it back with `resource_request_pass_through`, now or later and on
// any thread. It runs on a thread of the library's, which waits for it,
// and so does a replacement of the provider, so it should hand slow
// work elsewhere. Takes ownership of `request`.
resource_provider_request :: proc(self: ^Resource_Provider, request: Resource_Request) {
	self.vtable.request(self, request)
}

// Nil is allowed.
resource_provider_destroy :: proc(self: ^Resource_Provider) {
	if self != nil && self.vtable.destroy != nil {
		self.vtable.destroy(self)
	}
}

// A closure as a provider of every request.
@(private = "file")
Resource_Provider_Closure :: struct {
	resource_provider: Resource_Provider,
	closure:           support.Closure(proc(env: rawptr, request: Resource_Request)), // Owned.
	allocator:         runtime.Allocator,
}

// A provider that serves every request by calling `closure`. Takes ownership of
// `closure`, whose `call` takes ownership of `request` and may run on any
// thread, and on several at once. Returns memory from `allocator`; free it with
// `resource_provider_destroy`.
@(require_results)
resource_provider_from_closure :: proc(
	closure: support.Closure(proc(env: rawptr, request: Resource_Request)),
	allocator := context.allocator,
) -> ^Resource_Provider {
	self := new(Resource_Provider_Closure, allocator)
	self^ = {
		resource_provider = {vtable = resource_provider_vtable()},
		closure = closure,
		allocator = allocator,
	}
	return &self.resource_provider
}

// The vtable of `Resource_Provider_Closure`.
@(private = "file")
resource_provider_vtable :: proc() -> ^Resource_Provider_VTable {
	@(static, rodata)
	vtable := Resource_Provider_VTable {
		request = proc(self: ^Resource_Provider, request: Resource_Request) {
			boxed := container_of(self, Resource_Provider_Closure, "resource_provider")
			boxed.closure.call(boxed.closure.env, request)
		},
		destroy = proc(self: ^Resource_Provider) {
			boxed := container_of(self, Resource_Provider_Closure, "resource_provider")
			support.closure_destroy(&boxed.closure)
			free(boxed, boxed.allocator)
		},
	}
	return &vtable
}

// A maintenance action on a runtime's cache database.
Cache_Database_Operation :: enum {
	// Deletes the ambient cache's resources and frees their space. Offline
	// regions keep theirs.
	Clear,
	// Keeps the ambient cache's resources, but makes them stale: maps check
	// each with its server when they next use it, and show it meanwhile
	// unless the server requires checking it first. Offline regions are
	// unaffected.
	Invalidate,
	// Compacts the database file to free the space it no longer uses.
	Pack,
	// Deletes the whole database, offline regions included, and starts an
	// empty one.
	Reset,
}

// The runtime's hooks that its network file source reads on each request.
//
// Shared as a strong `^Resource_Hooks`: `support.arc_create(Resource_Hooks{},
// resource_hooks_destroy)`. Crosses threads. Not part of the documented API.
Resource_Hooks :: struct {
	using arc:       support.Arc,
	// A request reads the provider for as long as it routes to it and calls it,
	// so that a replacement, which writes it, comes after any call to the
	// provider it replaces, and destroys that provider itself.
	provider_mutex:  sync.RW_Mutex,
	provider:        ^Resource_Provider, // guarded by provider_mutex. Owned; may be nil.
	// Also used by players that load their own URLs. Only this package reads or
	// sets it.
	transform_mutex: sync.RW_Mutex,
	transform:       Resource_Transform, // guarded by transform_mutex. Strong; may be nil.
}

resource_hooks_destroy :: proc(self: ^Resource_Hooks) {
	resource_provider_destroy(self.provider)
	support.arc_release(self.transform)
}

// Replaces the provider, once no request is calling the one before, and gives
// that one back. Not part of the documented API.
//
// Takes ownership of `provider`. The caller owns the one it returns, and frees
// it with `resource_provider_destroy`. Either can be nil.
resource_hooks_set_provider :: proc(
	self: ^Resource_Hooks,
	provider: ^Resource_Provider,
) -> (
	previous: ^Resource_Provider,
) {
	sync.rw_mutex_guard(&self.provider_mutex)
	previous = self.provider
	self.provider = provider
	return previous
}

// The runtime's network file source: the library's online file source,
// behind the host's resource provider.
//
// Always reference counted, as `provider_file_source_create` returns it; its
// interface, `&source.file_source`, shares the one count. Crosses threads. Not
// part of the documented API.
Provider_File_Source :: struct {
	using arc:   support.Arc,
	file_source: File_Source,
	online:      ^Online_File_Source, // Strong.
	hooks:       ^Resource_Hooks, // Strong.
}

// Who loads a request.
@(private = "file")
Route :: union #no_nil {
	// The provider. Borrowed: valid while the hooks' `provider_mutex` is held.
	^Resource_Provider,
	// The library.
	Route_Native,
}

@(private = "file")
Route_Native :: struct {
	// Whether a provider is set, which the message of a request that the
	// library can't load names.
	declined: bool,
}

@(private = "file", rodata)
provider_file_source_vtable := File_Source_VTable {
	load                = provider_file_source_load,
	can_request         = provider_file_source_can_request,
	supports_cache_only = provider_file_source_supports_cache_only,
}

// Takes ownership of `online` and `hooks`, a strong reference each. Returns a
// strong reference to memory from `allocator`, which its requests also use, on
// any thread; release it with `support.arc_release`. Not part of the documented
// API.
@(require_results)
provider_file_source_create :: proc(
	online: ^Online_File_Source,
	hooks: ^Resource_Hooks,
	allocator := context.allocator,
) -> ^Provider_File_Source {
	self := support.arc_create(
		Provider_File_Source{online = online, hooks = hooks},
		provider_file_source_destroy,
		allocator,
	)
	self.file_source = {
		owner  = &self.arc,
		vtable = &provider_file_source_vtable,
	}
	return self
}

provider_file_source_destroy :: proc(self: ^Provider_File_Source) {
	support.arc_release(self.online)
	support.arc_release(self.hooks)
}

// Who loads `resource`, when `provider`, which can be nil, is the runtime's
// provider.
@(private = "file", require_results)
provider_file_source_route :: proc(resource: ^Resource, provider: ^Resource_Provider) -> Route {
	if !loading_method_allows_network(resource.loading_method) {
		return Route_Native{}
	}
	if provider == nil {
		return Route_Native{}
	}
	if resource_provider_serves(provider, resource.kind, resource.url) {
		return provider
	}
	return Route_Native{declined = true}
}

// Free it with `native_destroy`.
@(private = "file", require_results)
provider_file_source_native :: proc(self: ^Provider_File_Source) -> Native {
	return {online = support.arc_clone(self.online), hooks = support.arc_clone(self.hooks)}
}

// The library's own loading, which fails a request for a URL scheme that
// it can't load at once, rather than sending it to the network.
@(private = "file")
Native :: struct {
	online: ^Online_File_Source, // Strong.
	hooks:  ^Resource_Hooks, // Strong.
}

@(private = "file")
native_destroy :: proc(self: ^Native) {
	support.arc_release(self.online)
	support.arc_release(self.hooks)
	self^ = {}
}

// Takes ownership of `responder`. A response that it sends itself is from
// `allocator`.
@(private = "file")
native_load :: proc(
	self: ^Native,
	resource: ^Resource,
	responder: Responder,
	declined: bool,
	allocator := context.allocator,
) {
	if scheme, ok := native_unsupported_scheme(self, resource.url); ok {
		responder := responder
		responder_send(&responder, unsupported_scheme(scheme, resource.url, declined, allocator))
		responder_destroy(&responder)
	} else {
		file_source_load(&self.online.file_source, resource, responder)
	}
}

// The scheme of `url`, a slice of it, when the online file source can't load
// it.
@(private = "file", require_results)
native_unsupported_scheme :: proc(self: ^Native, url: string) -> (scheme: string, ok: bool) {
	scheme = url_scheme(url) or_return
	if support.eq_ignore_ascii_case("http", scheme) || support.eq_ignore_ascii_case("https", scheme) {
		return "", false
	}
	// A transform may rewrite an otherwise unsupported URL.
	sync.rw_mutex_shared_guard(&self.hooks.transform_mutex)
	if self.hooks.transform != nil {
		return "", false
	}
	return scheme, true
}

// The scheme of `url`, a slice of it, as RFC 3986 spells one: a letter, then
// letters, digits, `+`, `-` and `.`, before a colon.
@(private = "file", require_results)
url_scheme :: proc(url: string) -> (scheme: string, ok: bool) {
	scheme, _ = support.split_once(url, ":") or_return
	if len(scheme) == 0 || !support.is_ascii_alphabetic(scheme[0]) {
		return "", false
	}
	for i in 1 ..< len(scheme) {
		switch byte_ := scheme[i]; byte_ {
		case '+', '-', '.':
		case:
			if !support.is_ascii_alphanumeric(byte_) {
				return "", false
			}
		}
	}
	return scheme, true
}

// `url` without its query, fragment and user information, so that a
// message never carries credentials. Returns memory from `allocator`.
@(private = "file", require_results)
redacted_url :: proc(url: string, allocator := context.allocator) -> string {
	end := strings.index_any(url, "?#")
	bare := url[:end] if end >= 0 else url
	if separator := strings.index(bare, "://"); separator >= 0 {
		authority := separator + 3
		authority_len := strings.index_byte(bare[authority:], '/')
		authority_end := authority + authority_len if authority_len >= 0 else len(bare)
		if at := strings.last_index_byte(bare[authority:authority_end], '@'); at >= 0 {
			return strings.concatenate({bare[:authority], bare[authority + at + 1:]}, allocator)
		}
	}
	return strings.clone(bare, allocator)
}

// Returns memory from `allocator`; free it with `response_destroy`.
@(private = "file", require_results)
unsupported_scheme :: proc(scheme, url: string, declined: bool, allocator := context.allocator) -> Response {
	advice :=
		"register a resource provider with mln_runtime_set_resource_provider() or Runtime::set_resource_provider to " +
		"serve this scheme"
	if declined {
		advice = "the registered resource provider declined this request; update it to serve this scheme"
	}
	message := fmt.tprintf(
		"unsupported URL scheme \"%s\" for network request \"%s\"; %s",
		scheme,
		redacted_url(url, context.temp_allocator),
		advice,
	)
	// A reason that the library doesn't retry, since no retry can succeed.
	return response_error(resource_error_make(.Other, message), allocator)
}

@(private = "file")
provider_file_source_load :: proc(file_source: ^File_Source, resource: ^Resource, responder: Responder) {
	self := container_of(file_source, Provider_File_Source, "file_source")
	responder := responder
	hooks := self.hooks
	sync.rw_mutex_shared_lock(&hooks.provider_mutex)
	provider: ^Resource_Provider
	switch route in provider_file_source_route(resource, hooks.provider) {
	case ^Resource_Provider:
		provider = route
	case Route_Native:
		sync.rw_mutex_shared_unlock(&hooks.provider_mutex)
		native := provider_file_source_native(self)
		native_load(&native, resource, responder, route.declined, self.arc.allocator)
		native_destroy(&native)
		return
	}
	allocator := self.arc.allocator
	shared := support.arc_create(
		Request_Shared {
			native = provider_file_source_native(self),
			resource = resource_clone(resource, allocator),
			responder = responder_clone(&responder),
		},
		request_shared_destroy,
		allocator,
	)
	responder_on_cancel(
		&responder,
		support.job_make(support.arc_downgrade(shared), proc(cancelled: ^support.Weak(Request_Shared)) {
				if shared := support.weak_upgrade(cancelled^); shared != nil {
					request_shared_cancel(shared)
					support.arc_release(shared)
				}
			}, proc(cancelled: ^support.Weak(Request_Shared)) {support.weak_release(cancelled)}, allocator),
	)
	request := Resource_Request {
		resource = resource_clone(resource, allocator),
		shared   = support.arc_clone(shared),
	}
	sync.mutex_lock(&shared.state_mutex)
	shared.state.in_call = true
	sync.mutex_unlock(&shared.state_mutex)
	resource_provider_request(provider, request)
	sync.rw_mutex_shared_unlock(&hooks.provider_mutex)
	// An answer that came during the call goes out now, so that the
	// requester never sees it before the provider's call has returned.
	sync.mutex_lock(&shared.state_mutex)
	shared.state.in_call = false
	deferred := shared.state.deferred
	shared.state.deferred = {}
	sync.mutex_unlock(&shared.state_mutex)
	support.task_run(&deferred, shared)
	support.arc_release(shared)
	responder_destroy(&responder)
}

@(private = "file")
provider_file_source_supports_cache_only :: proc(file_source: ^File_Source) -> bool {
	self := container_of(file_source, Provider_File_Source, "file_source")
	return file_source_supports_cache_only(&self.online.file_source)
}

@(private = "file")
provider_file_source_can_request :: proc(file_source: ^File_Source, resource: ^Resource) -> bool {
	self := container_of(file_source, Provider_File_Source, "file_source")
	sync.rw_mutex_shared_guard(&self.hooks.provider_mutex)
	if _, ok := provider_file_source_route(resource, self.hooks.provider).(^Resource_Provider); ok {
		return true
	}
	return file_source_can_request(&self.online.file_source, resource)
}

@(private = "file")
Request_State :: struct {
	// The requester cancelled the request.
	cancelled: bool,
	// The provider answered or passed through.
	answered:  bool,
	on_cancel: support.Job, // Owned; may be empty.
	// The provider's `request` call is running.
	in_call:   bool,
	// The answer given during that call, which goes out once it returns.
	deferred:  Answer, // Owned; may be empty.
}

// Discards the cancel callback and the deferred answer unrun.
@(private = "file")
request_state_destroy :: proc(self: ^Request_State) {
	support.job_discard(&self.on_cancel)
	support.task_discard(&self.deferred)
	self^ = {}
}

// What a provider's answer does with the request, which it borrows.
@(private = "file")
Answer :: support.Task(^Request_Shared)

// A provider's request, which its `Resource_Request` and the requester's
// cancellation share. Always reference counted; what it makes later is from
// `arc.allocator`. Crosses threads.
@(private = "file")
Request_Shared :: struct {
	using arc:   support.Arc,
	state_mutex: sync.Mutex,
	state:       Request_State, // guarded by state_mutex. Owned.
	native:      Native, // Owned.
	resource:    Resource, // Owned.
	responder:   Responder, // Owned.
}

@(private = "file")
request_shared_destroy :: proc(self: ^Request_Shared) {
	request_state_destroy(&self.state)
	native_destroy(&self.native)
	resource_destroy(&self.resource)
	responder_destroy(&self.responder)
}

// The requester cancelled the request: the host's cancel callback runs unless
// the provider answered.
@(private = "file")
request_shared_cancel :: proc(self: ^Request_Shared) {
	sync.mutex_lock(&self.state_mutex)
	self.state.cancelled = true
	on_cancel: support.Job
	if !self.state.answered {
		on_cancel = self.state.on_cancel
		self.state.on_cancel = {}
	}
	sync.mutex_unlock(&self.state_mutex)
	support.job_run(&on_cancel)
}

// Takes ownership of `response`.
@(private = "file")
request_shared_respond :: proc(self: ^Request_Shared, response: Response) {
	// Fill in missing validators on a 304 without resolving any withheld
	// copy, so `Loader` can store the raw 304 before delivering to the
	// requester.
	prior, _ := &self.resource.prior.?
	responder_send(&self.responder, merge_not_modified_validators(prior, response, self.arc.allocator))
}

@(private = "file")
request_shared_pass_through :: proc(self: ^Request_Shared) {
	native_load(&self.native, &self.resource, responder_clone(&self.responder), true, self.arc.allocator)
}

// A network request that a `Resource_Provider` serves.
//
// Answer it once, with `resource_request_respond` or
// `resource_request_pass_through`, which use it up. Destroying it unanswered
// (`resource_request_destroy`) fails the request. Crosses threads.
Resource_Request :: struct {
	// The resource as the style names it, with the cache's earlier copy in
	// its `prior` field. Not written once the request is made.
	resource: Resource, // Owned.
	shared:   ^Request_Shared, // Strong; nil once it is answered. Private to this file.
}

// Whether the library no longer needs the request.
@(require_results)
resource_request_is_cancelled :: proc(self: ^Resource_Request) -> bool {
	if self.shared == nil {
		return true
	}
	sync.mutex_guard(&self.shared.state_mutex)
	return self.shared.state.cancelled
}

// Calls `on_cancel`, on the requesting thread, if the library cancels
// the request before it is answered. Fails with
// `mln_style.Error_Kind.Cancelled` when the library already cancelled it, and
// `mln_style.Error_Kind.Invalid_State` when the request has a cancel callback
// already.
//
// Takes ownership of `on_cancel` on every path: it is discarded when this
// fails, and when the request is answered.
resource_request_on_cancel :: proc(self: ^Resource_Request, on_cancel: support.Job) -> (err: mln_style.Error) {
	on_cancel := on_cancel
	// A callback that is refused is discarded after the unlock.
	defer support.job_discard(&on_cancel)
	shared := self.shared
	if shared == nil {
		return mln_style.error_invalid_state("the request was answered")
	}
	sync.mutex_guard(&shared.state_mutex)
	if shared.state.cancelled {
		return mln_style.error_cancelled("the library cancelled the request")
	}
	if shared.state.on_cancel.run != nil {
		return mln_style.error_invalid_state("the request has a cancel callback already")
	}
	shared.state.on_cancel = on_cancel
	on_cancel = {}
	return nil
}

// Answers the request with `response`. Fails with
// `mln_style.Error_Kind.Invalid_State` when the library cancelled the request.
//
// Takes ownership of `self` and `response` on every path.
resource_request_respond :: proc(self: Resource_Request, response: Response) -> (err: mln_style.Error) {
	self := self
	err = resource_request_answer(&self, answer_responding(&self, response))
	resource_request_destroy(&self)
	return err
}

// Hands the request back to the library, which loads it from the
// network as it would without a provider. Fails with
// `mln_style.Error_Kind.Invalid_State` when the library cancelled the request.
//
// Takes ownership of `self` on every path.
resource_request_pass_through :: proc(self: Resource_Request) -> (err: mln_style.Error) {
	self := self
	answer := support.task_from_proc(proc(target: ^Request_Shared) {
		request_shared_pass_through(target)
	})
	err = resource_request_answer(&self, answer)
	resource_request_destroy(&self)
	return err
}

// What `self`'s answers are from, on any thread: its shared state's allocator,
// or the caller's once it is answered.
@(private = "file", require_results)
resource_request_allocator :: proc(self: ^Resource_Request) -> runtime.Allocator {
	return self.shared.arc.allocator if self.shared != nil else context.allocator
}

// The answer that responds with `response`. Takes ownership of `response`.
@(private = "file", require_results)
answer_responding :: proc(self: ^Resource_Request, response: Response) -> Answer {
	return support.task_make(response, proc(response: ^Response, target: ^Request_Shared) {
			moved := response^
			response^ = {}
			request_shared_respond(target, moved)
		}, response_destroy, resource_request_allocator(self))
}

// Takes ownership of `answer` on every path, and gives up `self.shared`.
@(private = "file")
resource_request_answer :: proc(self: ^Resource_Request, answer: Answer) -> (err: mln_style.Error) {
	answer := answer
	shared := self.shared
	self.shared = nil
	if shared == nil {
		support.task_discard(&answer)
		return mln_style.error_invalid_state("the request was answered")
	}
	sync.mutex_lock(&shared.state_mutex)
	if shared.state.cancelled {
		sync.mutex_unlock(&shared.state_mutex)
		support.arc_release(shared)
		support.task_discard(&answer)
		return mln_style.error_invalid_state("the library cancelled the request")
	}
	shared.state.answered = true
	if shared.state.in_call {
		shared.state.deferred = answer
		answer = {}
	}
	on_cancel := shared.state.on_cancel
	shared.state.on_cancel = {}
	sync.mutex_unlock(&shared.state_mutex)
	support.job_discard(&on_cancel)
	support.task_run(&answer, shared) // Empty when the answer was deferred.
	support.arc_release(shared)
	return nil
}

// Fails the request if nothing answered it.
resource_request_destroy :: proc(self: ^Resource_Request) {
	if self.shared != nil {
		response := response_error(
			resource_error_make(.Other, "resource request was released without a response"),
			self.shared.arc.allocator,
		)
		_ = resource_request_answer(self, answer_responding(self, response))
	}
	resource_destroy(&self.resource)
}

// Writes `ResourceRequest { kind: Style, url: "custom://style.json", .. }`.
resource_request_debug_format :: proc(b: ^strings.Builder, self: ^Resource_Request) {
	strings.write_string(b, "ResourceRequest { kind: ")
	strings.write_string(b, kind_debug_names[self.resource.kind])
	strings.write_string(b, ", url: ")
	support.write_rust_debug_str(b, self.resource.url)
	strings.write_string(b, ", .. }")
}

// The headers that the library or the platform manages, which a resource
// transform can't set.
@(private = "file")
MANAGED_HEADERS :: [14]string {
	"accept-encoding",
	"connection",
	"content-length",
	"host",
	"if-modified-since",
	"if-none-match",
	"keep-alive",
	"proxy-authorization",
	"proxy-connection",
	"range",
	"te",
	"trailer",
	"transfer-encoding",
	"upgrade",
}

// Whether the library or the platform manages the HTTP header `name`, in
// any letter case, so that a resource transform can't set it.
@(require_results)
is_managed_http_header :: proc(name: string) -> bool {
	for managed in MANAGED_HEADERS {
		if support.eq_ignore_ascii_case(managed, name) {
			return true
		}
	}
	return false
}

// `headers` without the ones the library manages, and with each name once: a
// later value replaces an earlier one, whatever the letter case. Not part of
// the documented API.
//
// Takes ownership of `headers`, whose strings are from `allocator`: they move
// to the result or are freed. Returns memory from `allocator`; free it with
// `http_headers_destroy`.
@(require_results)
sanitize_headers :: proc(headers: Http_Headers, allocator := context.allocator) -> Http_Headers {
	sanitized := make(Http_Headers, 0, len(headers), allocator)
	each: for header in headers {
		if is_managed_http_header(header.name) {
			support.log_event(
				.Warn,
				LOG_TARGET_HTTP_REQUEST,
				"A resource transform can't set a managed header",
				{"name", header.name},
			)
			delete(header.name, allocator)
			delete(header.value, allocator)
			continue
		}
		for &existing in sanitized {
			if support.eq_ignore_ascii_case(existing.name, header.name) {
				delete(existing.value, allocator)
				existing.value = header.value
				delete(header.name, allocator)
				continue each
			}
		}
		append(&sanitized, header)
	}
	delete(headers)
	return sanitized
}
