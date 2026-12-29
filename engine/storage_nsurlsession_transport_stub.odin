#+build !darwin
package mln_engine

// The transport for a platform without NSURLSession.

import "mln:support"

// Whether the library makes HTTP requests with this system's own transport.
HAS_HTTP_TRANSPORT :: false

// A transport that fails each request. It has the shape that the transport has
// on Apple platforms.
@(private)
NSURL_Session_Transport :: struct {
	using arc:      support.Arc,
	http_transport: Http_Transport,
}

@(private = "file", rodata)
nsurl_session_transport_vtable := Http_Transport_VTable {
	start = nsurl_session_transport_start,
}

// Returns a strong reference to memory from `support.process_allocator()`;
// release it with `support.arc_release`.
@(private, require_results)
nsurl_session_transport_create :: proc(user_agent: string) -> ^NSURL_Session_Transport {
	self := support.arc_create(NSURL_Session_Transport{}, support.process_allocator())
	self.http_transport = {
		owner  = &self.arc,
		vtable = &nsurl_session_transport_vtable,
	}
	return self
}

// `Http_Transport_VTable.start` of an `NSURL_Session_Transport`: finishes
// `request`, which it takes ownership of, with an error.
@(private = "file")
nsurl_session_transport_start :: proc(http_transport: ^Http_Transport, request: Transfer_Request) {
	transfer_request_finish(
		request,
		{err = resource_error_make(.Other, "HTTP requests are not supported on this platform")},
		support.process_allocator(),
	)
}
