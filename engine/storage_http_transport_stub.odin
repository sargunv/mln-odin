#+build !darwin
#+build !js
#+build !windows
#+build !linux, linux:android
package mln_engine

// The transport for a platform without one of its own.

import "mln:support"

// Whether the library makes HTTP requests with this system's own transport.
HAS_HTTP_TRANSPORT :: false

// A transport that fails each request.
@(private = "file")
Stub_Transport :: struct {
	using arc:      support.Arc,
	http_transport: Http_Transport,
}

@(private = "file", rodata)
stub_transport_vtable := Http_Transport_VTable {
	start = stub_transport_start,
}

// The platform's transport: a strong reference to memory from
// `support.process_allocator()`, to release with `http_transport_release`.
@(private, require_results)
default_transport :: proc(_user_agent: string) -> ^Http_Transport {
	self := support.arc_create(Stub_Transport{}, support.process_allocator())
	self.http_transport = {
		owner  = &self.arc,
		vtable = &stub_transport_vtable,
	}
	return &self.http_transport
}

// `Http_Transport_VTable.start`: finishes `request`, which it takes ownership of,
// with an error.
@(private = "file")
stub_transport_start :: proc(_self: ^Http_Transport, request: Transfer_Request) {
	transfer_request_finish(
		request,
		{err = resource_error_make(.Other, "HTTP requests are not supported on this platform")},
		support.process_allocator(),
	)
}
