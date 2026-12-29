package mln_engine

import "base:runtime"
import "core:slice"
import "core:strings"
import "mln:support"

// The resource transform: a host's hook that rewrites a network request's
// URL, adds HTTP headers to it, or fails it, before the online file source
// sends it.

// A header's name and its value: an element of `Http_Headers`.
Http_Headers_Header :: struct {
	name:  string, // Owned.
	value: string, // Owned.
}

// Header names and values, in the order they are sent.
Http_Headers :: [dynamic]Http_Headers_Header

// Copies the headers and their strings. Returns memory from `allocator`; free
// it with `http_headers_destroy`.
@(require_results)
http_headers_clone :: proc(self: []Http_Headers_Header, allocator := context.allocator) -> Http_Headers {
	copied := make(Http_Headers, 0, len(self), allocator)
	for header in self {
		append(
			&copied,
			Http_Headers_Header {
				name = strings.clone(header.name, allocator),
				value = strings.clone(header.value, allocator),
			},
		)
	}
	return copied
}

// The headers' strings came from `allocator`.
http_headers_destroy :: proc(self: ^Http_Headers, allocator := context.allocator) {
	for header in self {
		delete(header.name, allocator)
		delete(header.value, allocator)
	}
	delete(self^)
	self^ = nil
}

// What a resource transform changes of a request.
//
// The zero value changes nothing and owns nothing. Free one with
// `transformed_destroy`. Crosses threads.
Transformed :: struct {
	// The URL to load instead, or nil to keep the request's.
	url:       Maybe(string), // Owned.
	// Headers to add to the HTTP request.
	//
	// The names are HTTP field names that neither the file source nor a
	// transport manages (not `Range`, `If-None-Match`, `If-Modified-Since`,
	// `Accept-Encoding`, `Host`, `Connection`, `Content-Length`,
	// `Transfer-Encoding`, ...), and the values are field values. `Accept`
	// and `User-Agent` replace the defaults the file source sends. A
	// redirect to another origin drops these headers.
	headers:   Http_Headers, // Owned.
	// What the URL and the headers' strings are from; whoever sets one sets
	// it. Not compared.
	allocator: runtime.Allocator,
}

// Returns memory from `allocator`; free it with `transformed_destroy`.
@(require_results)
transformed_clone :: proc(self: ^Transformed, allocator := context.allocator) -> Transformed {
	copied := Transformed {
		allocator = allocator,
	}
	if url, ok := self.url.?; ok {
		copied.url = strings.clone(url, allocator)
	}
	copied.headers = http_headers_clone(self.headers[:], allocator)
	return copied
}

transformed_destroy :: proc(self: ^Transformed) {
	if url, ok := self.url.?; ok {
		delete(url, self.allocator)
	}
	http_headers_destroy(&self.headers, self.allocator)
	self^ = {}
}

@(require_results)
transformed_equal :: proc(a, b: ^Transformed) -> bool {
	return a.url == b.url && slice.equal(a.headers[:], b.headers[:])
}

// What a resource transform answers: the changes to the request, or the
// error to fail it with. A failed request is never sent.
//
// `value` is the zero value when `err` isn't nil.
Transform_Result :: struct {
	value: Transformed,
	err:   Resource_Error, // nil: Ok.
}

// The callback a resource transform answers through, once: run it with
// `support.task_run`, or discard it with `support.task_discard`. It may run on
// any thread.
//
// The call takes ownership of the result's `value`. Its `err` is borrowed:
// valid until the call returns, as an error lives in temp memory, so a
// callback that keeps it clones it (`resource_error_clone`).
Finished_Callback :: support.Task(Transform_Result)

// Changes requests (asynchronously) before the online file source sends
// them, or fails them. It gets the resource's kind and the URL as
// requested, before every attempt of a request: the first, each retry, and
// each revalidation. It runs on the online file source's thread.
//
// It is the strong reference itself, made with `support.arc_closure_create`;
// nil is no transform. `url` is borrowed: valid until the call returns. The
// call takes ownership of `finished`. Crosses threads.
Resource_Transform :: ^support.Arc_Closure(proc(env: rawptr, kind: Kind, url: string, finished: Finished_Callback))
