package mln_engine

import "base:runtime"
import "core:slice"
import "core:strings"
import "mln:support"
import mln_wire "mln:wire"

// A shared response body, as bytes.
//
// It is the strong reference itself, made with `mln_wire.shared_bytes_create`;
// nil is no body. Crosses threads.
Data :: ^mln_wire.Shared_Bytes

// Whether both have the same bytes, or are both nil.
@(private, require_results)
data_equal :: proc(a, b: Data) -> bool {
	if a == b {
		return true
	}
	return a != nil && b != nil && slice.equal(a.bytes[:], b.bytes[:])
}

// What made a resource request fail. The default is `.Other`; no reason has
// the value 0.
Reason :: enum u8 {
	Not_Found  = 2,
	Server     = 3,
	Connection = 4,
	Rate_Limit = 5,
	Other      = 6,
}

// Whether the network requests the resource again after this failure,
// so that its requester may yet get an answer.
@(private, require_results)
reason_retries :: proc(self: Reason) -> bool {
	return self == .Server || self == .Connection || self == .Rate_Limit
}

// What a `Resource_Error` points at.
Resource_Error_Data :: struct {
	reason:      Reason,
	// An error message from the request handler, e.g. a server message or a
	// system message informing the user about the reason for the failure.
	// Owned by the memory the error lives in: temp memory, or the allocator of
	// `resource_error_clone`.
	message:     string,
	// Private to this package.
	retry_after: Maybe(Timestamp),
}

// Why a resource request failed; nil is success. The error and its message live
// in temp memory: a keeper clones it with `resource_error_clone`, as
// `response_error` does.
Resource_Error :: distinct ^Resource_Error_Data

// Copies `err` and its message; nil stays nil. Returns memory from `allocator`;
// free it with `resource_error_destroy`.
@(require_results)
resource_error_clone :: proc(err: Resource_Error, allocator := context.allocator) -> Resource_Error {
	if err == nil {
		return nil
	}
	copied := new(Resource_Error_Data, allocator)
	copied^ = {
		reason      = err.reason,
		message     = strings.clone(err.message, allocator),
		retry_after = err.retry_after,
	}
	return Resource_Error(copied)
}

// Frees an error that `resource_error_clone` made in `allocator`.
resource_error_destroy :: proc(err: ^Resource_Error, allocator := context.allocator) {
	if err^ == nil {
		return
	}
	delete(err^.message, allocator)
	free(err^, allocator)
	err^ = nil
}

// Whether the reasons, messages and retry times are equal; nil equals only nil.
@(require_results)
resource_error_equal :: proc(a, b: Resource_Error) -> bool {
	if a == nil || b == nil {
		return a == b
	}
	return a.reason == b.reason && a.message == b.message && a.retry_after == b.retry_after
}

// Writes the message, and nothing for nil.
resource_error_format :: proc(b: ^strings.Builder, err: Resource_Error) {
	if err != nil {
		strings.write_string(b, err.message)
	}
}

// Copies `message`; the error lives in temp memory.
@(require_results)
resource_error_make :: proc(reason: Reason, message: string) -> Resource_Error {
	return resource_error_with_retry_after(reason, message, nil)
}

// Copies `message`; the error lives in temp memory.
@(require_results)
resource_error_with_retry_after :: proc(
	reason: Reason,
	message: string,
	retry_after: Maybe(Timestamp),
) -> Resource_Error {
	err := new(Resource_Error_Data, context.temp_allocator)
	err^ = {
		reason      = reason,
		message     = strings.clone(message, context.temp_allocator),
		retry_after = retry_after,
	}
	return Resource_Error(err)
}

// What a resource request resolved to.
Response_Body :: union #no_nil {
	Response_Body_No_Content,
	Response_Body_Data,
	Response_Body_Absent_Tile,
	Response_Body_Not_Modified,
	// The request failed.
	Resource_Error, // Owned: a clone, never nil.
}

// A body of bytes.
Response_Body_Data :: distinct Data // Strong.

// A successful empty response (e.g., 204 No Content).
Response_Body_No_Content :: struct {}

// A tile that the tileset or archive does not contain (e.g., 404 on a tile).
Response_Body_Absent_Tile :: struct {}

// A 304 Not Modified confirming the requester's prior copy is still current.
Response_Body_Not_Modified :: struct {}

// Shares the body bytes and copies an error. Returns memory from `allocator`;
// free it with `response_body_destroy`.
@(require_results)
response_body_clone :: proc(self: ^Response_Body, allocator := context.allocator) -> Response_Body {
	switch body in self {
	case Response_Body_No_Content, Response_Body_Absent_Tile, Response_Body_Not_Modified:
	case Response_Body_Data:
		return Response_Body_Data(support.arc_clone(Data(body)))
	case Resource_Error:
		return resource_error_clone(body, allocator)
	}
	return self^
}

// An error came from `allocator`.
response_body_destroy :: proc(self: ^Response_Body, allocator := context.allocator) {
	switch &body in self {
	case Response_Body_No_Content, Response_Body_Absent_Tile, Response_Body_Not_Modified:
	case Response_Body_Data:
		support.arc_release(Data(body))
	case Resource_Error:
		resource_error_destroy(&body, allocator)
	}
	self^ = {}
}

// Whether both are of one kind, with the same bytes or an equal error.
@(require_results)
response_body_equal :: proc(a, b: ^Response_Body) -> bool {
	switch a_body in a {
	case Response_Body_No_Content:
		_, ok := b.(Response_Body_No_Content)
		return ok
	case Response_Body_Data:
		b_body, ok := b.(Response_Body_Data)
		return ok && data_equal(Data(a_body), Data(b_body))
	case Response_Body_Absent_Tile:
		_, ok := b.(Response_Body_Absent_Tile)
		return ok
	case Response_Body_Not_Modified:
		_, ok := b.(Response_Body_Not_Modified)
		return ok
	case Resource_Error:
		b_body, ok := b.(Resource_Error)
		return ok && resource_error_equal(a_body, b_body)
	}
	return false
}

// The answer to a request. A clone copies metadata and shares the body bytes.
//
// The zero value is an empty successful response that owns nothing. Free one
// with `response_destroy`. Crosses threads.
Response :: struct {
	body:       Response_Body, // Owned.
	modified:   Maybe(Timestamp),
	etag:       Maybe(string), // Owned.
	// How the data may be cached and reused. A response that never expires,
	// as a local file's, has the default rules.
	caching:    Caching,
	// The response must not be stored in caches.
	no_store:   bool,

	// The size in bytes of the whole resource on a ranged read, when the
	// source knows it: the total of a ranged response's `Content-Range`, or a
	// local file or asset's size. Cached and unranged responses leave it
	// unset.
	total_size: Maybe(u64),
	// What `etag` and the body's error are from; whoever sets one sets it. Not
	// compared.
	allocator:  runtime.Allocator,
}

// Returns memory from `allocator`; free it with `response_destroy`.
@(require_results)
response_clone :: proc(self: ^Response, allocator := context.allocator) -> Response {
	copied := Response {
		body       = response_body_clone(&self.body, allocator),
		modified   = self.modified,
		caching    = self.caching,
		no_store   = self.no_store,
		total_size = self.total_size,
		allocator  = allocator,
	}
	if etag, ok := self.etag.?; ok {
		copied.etag = strings.clone(etag, allocator)
	}
	return copied
}

response_destroy :: proc(self: ^Response) {
	response_body_destroy(&self.body, self.allocator)
	if etag, ok := self.etag.?; ok {
		delete(etag, self.allocator)
	}
	self^ = {}
}

@(require_results)
response_equal :: proc(a, b: ^Response) -> bool {
	return(
		response_body_equal(&a.body, &b.body) &&
		a.modified == b.modified &&
		a.etag == b.etag &&
		a.caching == b.caching &&
		a.no_store == b.no_store &&
		a.total_size == b.total_size \
	)
}

// An empty successful response (`Response_Body_No_Content`) with default
// caching metadata. It owns nothing; an `etag` set on it is from `allocator`.
@(require_results)
response_no_content :: proc(allocator := context.allocator) -> Response {
	return {allocator = allocator}
}

// A successful response carrying `data`. Takes ownership of `data`, a strong
// reference. An `etag` set on it is from `allocator`; free it with
// `response_destroy`.
@(require_results)
response_ok :: proc(data: Data, allocator := context.allocator) -> Response {
	return {body = Response_Body_Data(data), allocator = allocator}
}

// The answer for a tile that the tileset or archive doesn't have. It owns
// nothing; an `etag` set on it is from `allocator`.
@(require_results)
response_absent_tile :: proc(allocator := context.allocator) -> Response {
	return {body = Response_Body_Absent_Tile{}, allocator = allocator}
}

// A 304 Not Modified answer. It owns nothing; an `etag` set on it is from
// `allocator`.
@(require_results)
response_not_modified :: proc(allocator := context.allocator) -> Response {
	return {body = Response_Body_Not_Modified{}, allocator = allocator}
}

// A failed answer. Copies `error`. Returns memory from `allocator`; free it
// with `response_destroy`.
@(require_results)
response_error :: proc(error: Resource_Error, allocator := context.allocator) -> Response {
	return {body = resource_error_clone(error, allocator), allocator = allocator}
}

// A failed answer with `Reason.Not_Found`. Copies `message`. Returns memory
// from `allocator`; free it with `response_destroy`.
@(require_results)
response_not_found :: proc(message: string, allocator := context.allocator) -> Response {
	return response_error(resource_error_make(.Not_Found, message), allocator)
}

// The response body bytes, if this is `Response_Body_Data`, else nil.
// Borrowed: valid while `self` holds them.
@(require_results)
response_data :: proc(self: ^Response) -> Data {
	return Data(self.body.(Response_Body_Data) or_else nil)
}

// The error, if the request failed, else nil. Borrowed: valid while `self`
// holds it.
@(require_results)
response_error_ref :: proc(self: ^Response) -> Resource_Error {
	return self.body.(Resource_Error) or_else nil
}

@(require_results)
response_is_error :: proc(self: ^Response) -> bool {
	_, ok := self.body.(Resource_Error)
	return ok
}

@(require_results)
response_is_not_modified :: proc(self: ^Response) -> bool {
	_, ok := self.body.(Response_Body_Not_Modified)
	return ok
}

@(require_results)
response_is_no_content :: proc(self: ^Response) -> bool {
	_, ok := self.body.(Response_Body_No_Content)
	return ok
}

@(require_results)
response_is_absent_tile :: proc(self: ^Response) -> bool {
	_, ok := self.body.(Response_Body_Absent_Tile)
	return ok
}

// How a copy of a resource may be reused (RFC 9111): when it stops being
// fresh, and whether it may be used once it is stale.
//
// The map accepts a stale copy of any age, as RFC 9111 §5.2.1.2 lets a
// client (`max-stale` without a value): it shows the copy while it
// revalidates, and while the server can't be reached. Only the server can
// forbid that, with `must-revalidate` or `no-cache`. Its
// `stale-while-revalidate` and `stale-if-error` (RFC 5861) permit what the
// map accepts anyway, so they aren't read.
//
// `==` compares two.
Caching :: struct {
	// When it stops being fresh; nil if it never does.
	expires:         Maybe(Timestamp),
	// Once stale, it may not be used until it revalidates, not even while
	// the server can't be reached.
	must_revalidate: bool,
}

// Whether the copy is fresh at `now`: it may be used without asking the
// server.
@(require_results)
caching_is_fresh :: proc(self: ^Caching, now: Timestamp) -> bool {
	expires, ok := self.expires.?
	return !ok || expires > now
}

// Whether the copy may be used at `now`: it is fresh, or it may be used
// stale.
@(require_results)
caching_is_usable :: proc(self: ^Caching, now: Timestamp) -> bool {
	return !self.must_revalidate || caching_is_fresh(self, now)
}

// Until when the copy may be used; nil if it always may.
@(require_results)
caching_usable_until :: proc(self: ^Caching) -> Maybe(Timestamp) {
	return self.expires if self.must_revalidate else nil
}
