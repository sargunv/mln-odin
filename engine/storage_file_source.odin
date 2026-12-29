package mln_engine

import "mln:support"

// A source of resources. File sources are shared between threads. Each takes
// its configuration when it's made, or through procs of its own type.
//
// Network file sources return raw network responses (including
// `Response_Body_Not_Modified` on HTTP 304) and do not resolve
// `Prior.withheld`; `Loader` resolves withheld copies once on 304 after
// updating the cache.
//
// The implementation embeds it; share it with `file_source_retain` and
// `file_source_release`. Crosses threads.
File_Source :: struct {
	owner:  ^support.Arc, // the implementation's header
	vtable: ^File_Source_VTable,
}

// The methods of `File_Source`.
File_Source_VTable :: struct {
	// Takes ownership of `responder`.
	load:                proc(self: ^File_Source, resource: ^Resource, responder: Responder),
	can_request:         proc(self: ^File_Source, resource: ^Resource) -> bool,
	// nil answers false.
	supports_cache_only: proc(self: ^File_Source) -> bool,
}

// Another strong reference to `self`, which can be nil.
file_source_retain :: proc(self: ^File_Source) -> ^File_Source {
	return support.arc_clone(self)
}

// Nil is allowed.
file_source_release :: proc(self: ^File_Source) {
	if self != nil {
		support.arc_release(self.owner)
	}
}

// Starts loading `resource`, and sends its responses to `responder`
// from any thread. It returns at once. Takes ownership of `responder`.
file_source_load :: proc(self: ^File_Source, resource: ^Resource, responder: Responder) {
	self.vtable.load(self, resource, responder)
}

// Whether this file source loads `resource`.
@(require_results)
file_source_can_request :: proc(self: ^File_Source, resource: ^Resource) -> bool {
	return self.vtable.can_request(self, resource)
}

// Whether this file source answers cache-only requests: ones that are
// worth answering only cheaply, from a local cache, to cover part of
// the map while it loads. False for a file source without the slot.
@(require_results)
file_source_supports_cache_only :: proc(self: ^File_Source) -> bool {
	return self.vtable.supports_cache_only != nil && self.vtable.supports_cache_only(self)
}

when HAS_AMBIENT_CACHE {
	// The cache a `Loader` checks before the network and fills with network
	// responses: the SQLite database, or a `Memory_Cache` with `memory-cache`
	// and without `sqlite-cache`.
	//
	// It has `File_Source`'s layout, and its vtable starts with
	// `File_Source`'s, so `(^File_Source)(cache)` is the same object as a file
	// source, sharing its reference count. An implementation embeds this
	// interface alone, and its `File_Source` slots cast their pointer back.
	// Crosses threads.
	Cache :: struct {
		owner:  ^support.Arc, // the implementation's header
		vtable: ^Cache_VTable,
	}
	#assert(size_of(Cache) == size_of(File_Source))
	#assert(offset_of(Cache, owner) == offset_of(File_Source, owner))
	#assert(offset_of(Cache, vtable) == offset_of(File_Source, vtable))

	// The methods of `Cache`, after those of `File_Source`.
	Cache_VTable :: struct {
		using file_source: File_Source_VTable,
		put:               proc(self: ^Cache, resource: ^Resource, response: ^Response),
	}
	#assert(offset_of(Cache_VTable, file_source) == 0)

	// Another strong reference to `self`, which can be nil.
	cache_retain :: proc(self: ^Cache) -> ^Cache {
		return support.arc_clone(self)
	}

	// Nil is allowed.
	cache_release :: proc(self: ^Cache) {
		if self != nil {
			support.arc_release(self.owner)
		}
	}

	// Stores a response to `resource`, unless the resource is volatile.
	cache_put :: proc(self: ^Cache, resource: ^Resource, response: ^Response) {
		self.vtable.put(self, resource, response)
	}
}

// Requests `resource` through `self`. `callback` receives the responses on the
// threads that send them (see `Request`), until the request is destroyed.
//
// Takes ownership of `callback`. The request is from `allocator`; free it with
// `request_destroy`.
@(require_results)
file_source_ext_request :: proc(
	self: ^File_Source,
	resource: ^Resource,
	callback: Callback,
	allocator := context.allocator,
) -> Request {
	request, responder := request_make(callback, allocator)
	file_source_load(self, resource, responder)
	return request
}
