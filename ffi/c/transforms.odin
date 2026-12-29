package mln_ffi_c

import "base:runtime"
import "core:slice"
import "core:strings"
import "core:sync"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import "mln:support"

// `runtime.h`'s resource transform: the host's callback that rewrites a
// network request's URL, adds HTTP headers to it, or fails it, and the
// request handles it answers through.

// A transform's request that waits for the host's answer.
//
// Always behind a reference. Crosses threads.
@(private)
Transform_Request :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	// nil: it was answered.
	finished:  Maybe(mln_engine.Finished_Callback), // guarded by mutex. Owned.
}

// Fails a request that no answer reached.
@(private)
transform_request_destroy :: proc(self: ^Transform_Request) {
	if finished, waits := &self.finished.?; waits {
		error := mln_engine.resource_error_make(
			.Other,
			"the resource transform released the request without an answer",
		)
		support.task_run(finished, mln_engine.Transform_Result{err = error})
	}
}

@(private)
transform_requests := Handle_Table(Transform_Request) {
	kind = .Resource_Transform_Request,
}

// Ends `request`, which fails it if no answer came first, as
// `mln_handle_dispose()` does.
@(private, require_results)
transforms_dispose :: proc(request: mln_resource_transform_request) -> Error {
	support.arc_release(handle_table_retire(&transform_requests, u64(request)) or_return)
	return nil
}

// A handle that a queued call carries: discarding the call before it runs
// releases the request, so that a released queue fails it.
@(private = "file")
Pending_Request :: distinct mln_resource_transform_request // Owned. `NULL`: handed over.

// The handle, which the host owns from here on. Leaves the zero value, whose
// destroy releases nothing.
@(private = "file", require_results)
pending_request_hand_over :: proc(self: ^Pending_Request) -> mln_resource_transform_request {
	request := mln_resource_transform_request(self^)
	self^ = {}
	return request
}

// Releases the request unless the host has it.
@(private = "file")
pending_request_destroy :: proc(self: ^Pending_Request) {
	if self^ == NULL {
		return
	}
	request := mln_resource_transform_request(self^)
	self^ = {}
	_ = transforms_dispose(request)
}

@(private)
Transform_Callback :: mln_resource_transform_callback

// A host's transform callback, which answers through a request handle: what
// `mln_runtime.runtime_set_resource_transform` takes over.
//
// Takes ownership of the strong reference `registration`. Its memory, and the
// requests', is from `allocator`, which any thread may free to.
@(private, require_results)
host_transform :: proc(
	registration: ^Shared_Registration,
	callback: Transform_Callback,
	allocator := context.allocator,
) -> support.Closure(proc(env: rawptr, kind: mln_engine.Kind, url: string, finished: mln_engine.Finished_Callback)) {
	Env :: struct {
		registration: ^Shared_Registration, // Strong.
		callback:     Transform_Callback,
		allocator:    runtime.Allocator,
	}
	Captures :: struct {
		pending:  Pending_Request, // Owned.
		kind:     mln_resource_kind,
		url:      Lent_Text, // Owned.
		callback: Transform_Callback,
	}
	return support.closure_create(
		Env{registration, callback, allocator},
		proc(env: rawptr, kind: mln_engine.Kind, url: string, finished: mln_engine.Finished_Callback) {
			host := (^Env)(env)
			object := support.arc_create(
				Transform_Request{finished = finished},
				transform_request_destroy,
				host.allocator,
			)
			// A full table destroys the request, which fails it.
			request, err := handle_table_insert(&transform_requests, object)
			if err != nil {
				return
			}
			captures := Captures {
				Pending_Request(request),
				abi_kind(kind),
				lent_text_make(url, host.allocator),
				host.callback,
			}
			call := support.task_make(
				captures,
				proc(c_: ^Captures, user_data: User_Data) {
					request := pending_request_hand_over(&c_.pending)
					// The host's transform callback, with its user data, a URL
					// that outlives the call, and the request it owns.
					c_.callback(rawptr(user_data), c_.kind, lent_text_view(&c_.url), request)
				},
				proc(c_: ^Captures) {
					pending_request_destroy(&c_.pending)
					lent_text_destroy(&c_.url)
				},
				host.allocator,
			)
			registration_deliver(&host.registration.registration, call)
		},
		proc(self: ^Env) {support.arc_release(self.registration)},
		allocator,
	)
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_runtime_set_resource_transform :: proc(
	runtime_: mln_runtime_,
	transform: ^mln_resource_transform,
	completion: ^mln_completion,
) -> Error {
	object := runtime_resolve(runtime_) or_return
	defer support.arc_release(object)
	if transform == nil {
		pending := pending_completion_optional(completion) or_return
		return error_from_error(mln_runtime.runtime_clear_resource_transform(&object.runtime, command_reply(pending)))
	}
	given := read_sized(transform) or_return
	callback, checked := registration_make(
		"transform",
		given.callback,
		given.user_data,
		given.release_user_data,
		given.queue,
	) or_return
	registration := shared_registration_create(checked)
	defer support.arc_release(registration)
	pending := pending_completion_optional(completion) or_return
	// As for a resource provider, the runtime owns the user data from
	// before the command goes out.
	claim := registration_claim(&registration.registration)
	defer claim_destroy(&claim)
	host := host_transform(support.arc_clone(registration), callback)
	error_from_error(
		mln_runtime.runtime_set_resource_transform(&object.runtime, host, command_reply(pending)),
	) or_return
	claim_commit(&claim)
	return nil
}

// Ends `request` with `result`, whose `value` it takes ownership of and whose
// `err` it borrows.
@(private = "file", require_results)
answer :: proc(request: mln_resource_transform_request, result: mln_engine.Transform_Result) -> Error {
	result := result
	// Zeroed once the callback has it.
	defer mln_engine.transformed_destroy(&result.value)
	object := handle_table_remove(&transform_requests, u64(request)) or_return
	defer support.arc_release(object)
	sync.mutex_lock(&object.mutex)
	taken := object.finished
	object.finished = nil
	sync.mutex_unlock(&object.mutex)
	finished, waits := taken.?
	if !waits {
		return error_invalid_state("the resource transform request was answered")
	}
	given := result
	result = {}
	support.task_run(&finished, given)
	return nil
}

// An HTTP header's name and value: a field name that neither the library
// nor the platform manages, and a field value. A failure's message names
// the header but never its value.
//
// As for `bytes_` on both views. Returns two copies from `allocator`.
@(private)
http_header :: proc(
	name: mln_buffer_view,
	value: mln_buffer_view,
	allocator := context.allocator,
) -> (
	header_name: string,
	header_value: string,
	err: Error,
) {
	name_ := bytes_(name, "HTTP header name") or_return
	value_ := bytes_(value, "HTTP header value") or_return
	is_field_name :: proc(name: []u8) -> bool {
		for byte_ in name {
			if !support.is_ascii_alphanumeric(byte_) && strings.index_byte("!#$%&'*+-.^_`|~", byte_) < 0 {
				return false
			}
		}
		return len(name) > 0
	}
	if !is_field_name(name_) {
		return "", "", error_invalid_argument("HTTP header name is not a valid field name")
	}
	for byte_ in value_ {
		if byte_ != '\t' && (byte_ < 0x20 || byte_ == 0x7F) {
			return "", "", error_invalid_argument("HTTP header value contains a disallowed control byte")
		}
	}
	if _, valid := support.utf8_validate(value_); !valid {
		return "", "", error_invalid_argument("HTTP header value must be valid UTF-8")
	}
	// A field name is ASCII.
	if mln_engine.is_managed_http_header(string(name_)) {
		return "", "", error_invalid_argumentf(
			"HTTP header \"%s\" is managed by the library or the platform transport",
			string(name_),
		)
	}
	return strings.clone(string(name_), allocator), strings.clone(string(value_), allocator), nil
}

// The changes to a request that a host's answer describes: none for a null
// one.
//
// `response` is null or points to a readable `mln_resource_transform_response`
// of the `size` it declares, whose views and headers are valid.
//
// Returns memory from `allocator`; free it with
// `mln_engine.transformed_destroy`.
@(private)
host_response :: proc(
	response: ^mln_resource_transform_response,
	allocator := context.allocator,
) -> (
	value: mln_engine.Transformed,
	err: Error,
) {
	if response == nil {
		return {allocator = allocator}, nil
	}
	given := read_sized(response) or_return
	url := buffer_text(given.url, "url") or_return
	headers: []mln_http_header
	if given.header_count != 0 {
		if given.headers == nil {
			return {}, error_invalid_argument("headers must not be null with a nonzero header_count")
		}
		headers = slice.from_ptr(given.headers, int(given.header_count))
	}
	transformed := mln_engine.Transformed {
		headers   = make(mln_engine.Http_Headers, 0, len(headers), allocator),
		allocator = allocator,
	}
	defer if err != nil {
		mln_engine.transformed_destroy(&transformed)
	}
	for header, index in headers {
		header_name, header_value, header_err := http_header(header.name, header.value, allocator)
		if header_err != nil {
			return {}, error_invalid_argumentf("header %d: %s", index, header_err.message)
		}
		append(&transformed.headers, mln_engine.Http_Headers_Header{name = header_name, value = header_value})
	}
	if url != "" {
		transformed.url = strings.clone(url, allocator)
	}
	return transformed, nil
}

// A failure ends `request` too.
//
// Each pointer is null or valid for the header's use of it.
@(private)
mln_resource_transform_request_complete :: proc(
	request: mln_resource_transform_request,
	response: ^mln_resource_transform_response,
) -> Error {
	complete :: proc(request: mln_resource_transform_request, response: ^mln_resource_transform_response) -> Error {
		transformed := host_response(response) or_return
		return answer(request, {value = transformed})
	}
	err := complete(request, response)
	if err != nil {
		_ = transforms_dispose(request)
	}
	return err
}

// A failure ends `request` too.
//
// Each pointer is null or valid for the header's use of it.
@(private)
mln_resource_transform_request_fail :: proc(
	request: mln_resource_transform_request,
	error: ^mln_resource_transform_error,
) -> Error {
	fail :: proc(request: mln_resource_transform_request, error: ^mln_resource_transform_error) -> Error {
		given := read_sized(error) or_return
		fields := check_fields(
			given.fields,
			KNOWN_RESOURCE_TRANSFORM_ERROR_FIELDS,
			"mln_resource_transform_error.fields",
		) or_return
		if !is_error_reason(given.reason) {
			return error_invalid_argumentf("mln_resource_transform_error.reason %d is out of range", u32(given.reason))
		}
		message := buffer_text(given.message, "message") or_return
		if message == "" {
			message = "resource transform failed"
		}
		retry_after: Maybe(mln_engine.Timestamp)
		if .RETRY_AFTER in fields {
			retry_after = mln_engine.Timestamp(given.retry_after_unix_ms / 1000)
		}
		return answer(request, {err = resource_error(given.reason, message, retry_after)})
	}
	err := fail(request, error)
	if err != nil {
		_ = transforms_dispose(request)
	}
	return err
}
