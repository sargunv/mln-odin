package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:strings"
import "core:sync"
import "mln:support"
import mln_wire "mln:wire"

// A video's bytes, read through the map's storage.

// The bytes a chunk read asks for. Players read a little at a time, so each
// chunk serves many reads, and the cache keys chunks of fixed ranges.
@(private)
CHUNK_SIZE :: u64(512 * 1024)
// The chunks kept in memory, most recently read last.
@(private = "file")
CACHED_CHUNKS :: 8

// Why a read of a `Byte_Source` failed. Every message is a constant, so an
// error owns nothing.
Io_Error :: struct {
	kind:    Io_Error_Kind,
	message: string, // Borrowed: a constant.
}

Io_Error_Kind :: enum u8 {
	Not_Found,
	Connection_Aborted,
	Invalid_Data,
	Interrupted,
	Other,
}

// A video resource that players read like a file, from any thread but the
// map's, in aligned chunks fetched through a `File_Source` with range
// requests. Treating the URL as a `Kind.Source` resource applies the map's
// URL transforms, header rules, provider routes and cache to video too.
//
// The first read selects the live resource or, if unavailable, the cached
// copy for the entire session. A change in validators or length fails the
// read. A provider without validators must keep its bytes stable.
//
// Share it as `support.arc_create(byte_source_make(..), byte_source_destroy,
// allocator)`; `arc` is zero when it is held by value. Crosses threads.
Byte_Source :: struct {
	using arc:          support.Arc,
	file_source:        ^File_Source, // Strong.
	url:                string, // Owned.
	state:              ^State, // Strong.
	// That of `url`, `state` and the requests.
	contents_allocator: runtime.Allocator,
}

// Leaves the zero value but for `arc`.
byte_source_destroy :: proc(self: ^Byte_Source) {
	file_source_release(self.file_source)
	delete(self.url, self.contents_allocator)
	support.arc_release(self.state)
	arc := self.arc
	self^ = {}
	self.arc = arc
}

// Ranges already handed to the decoder cannot be replaced. Every later
// range must come from the same source and agree with its validators.
@(private = "file")
Version :: struct {
	method:    Loading_Method,
	etag:      Maybe(string), // Owned.
	modified:  Maybe(Timestamp),
	// What `etag` is from. Not compared.
	allocator: runtime.Allocator,
}

@(private = "file")
version_destroy :: proc(self: ^Version) {
	if etag, ok := self.etag.?; ok {
		delete(etag, self.allocator)
	}
	self^ = {}
}

@(private = "file", require_results)
version_equal :: proc(a, b: ^Version) -> bool {
	return a.method == b.method && a.etag == b.etag && a.modified == b.modified
}

@(private = "file")
Fetch_State :: union #no_nil {
	Fetch_State_Pending,
	Fetch_State_Ready, // Owned.
	Fetch_State_Dropped,
}

@(private = "file")
Fetch_State_Pending :: struct {}

@(private = "file")
Fetch_State_Ready :: distinct Response

@(private = "file")
Fetch_State_Dropped :: struct {}

@(private = "file")
fetch_state_destroy :: proc(self: ^Fetch_State) {
	if ready, ok := &self.(Fetch_State_Ready); ok {
		response_destroy((^Response)(ready))
	}
	self^ = {}
}

// What a `Byte_Source` and the `Pending` of each of its requests share. Always
// behind an Arc. Crosses threads.
@(private = "file")
State :: struct {
	using arc:  support.Arc,
	mutex:      sync.Mutex,
	wake:       sync.Cond,
	version:    Maybe(Version), // guarded by mutex. Owned.
	size:       Maybe(u64), // guarded by mutex
	cancelled:  bool, // guarded by mutex
	generation: u64, // guarded by mutex
	chunks:     [dynamic]State_Chunk, // guarded by mutex. Owned.
	next_fetch: u64, // guarded by mutex
	in_flight:  [dynamic]State_In_Flight, // guarded by mutex. Owned.
}

// A chunk's index and its bytes.
@(private = "file")
State_Chunk :: struct {
	index: u64,
	bytes: Data, // Strong.
}

// A request's ID and what became of it.
@(private = "file")
State_In_Flight :: struct {
	id:    u64,
	state: Fetch_State, // Owned.
}

@(private = "file")
state_destroy :: proc(self: ^State) {
	if version, ok := &self.version.?; ok {
		version_destroy(version)
	}
	for chunk in self.chunks {
		support.arc_release(chunk.bytes)
	}
	delete(self.chunks)
	for &request in self.in_flight {
		fetch_state_destroy(&request.state)
	}
	delete(self.in_flight)
}

// The caller holds the mutex.
@(private = "file", require_results)
state_interrupted :: proc(self: ^State, generation: Maybe(u64)) -> bool {
	wanted, ok := generation.?
	return self.cancelled || ok && wanted != self.generation
}

// Chunk `index`, which becomes the most recently read, or nil. The caller
// holds the mutex and owns the result, a new strong reference.
@(private = "file", require_results)
state_get_chunk :: proc(self: ^State, index: u64) -> Data {
	for chunk, position in self.chunks {
		if chunk.index != index {
			continue
		}
		entry := chunk
		ordered_remove(&self.chunks, position)
		append(&self.chunks, entry)
		return support.arc_clone(entry.bytes)
	}
	return nil
}

// Borrows `data` and keeps a reference of its own. The caller holds the mutex.
@(private = "file")
state_put_chunk :: proc(self: ^State, index: u64, data: Data) {
	for position := 0; position < len(self.chunks); {
		if self.chunks[position].index != index {
			position += 1
			continue
		}
		support.arc_release(self.chunks[position].bytes)
		ordered_remove(&self.chunks, position)
	}
	if len(data.bytes) != 0 {
		if len(self.chunks) == CACHED_CHUNKS {
			support.arc_release(self.chunks[0].bytes)
			ordered_remove(&self.chunks, 0)
		}
		append(&self.chunks, State_Chunk{index, support.arc_clone(data)})
	}
}

// Signals a waiting `byte_source_fetch` whether its responder replies or is
// destroyed first.
@(private = "file")
Pending :: struct {
	request: Maybe(Pending_Request), // Owned. nil once finished.
}

// The ID of the request that `Pending` finishes, and the state with its
// condition variable.
@(private = "file")
Pending_Request :: struct {
	id:    u64,
	state: ^State, // Strong.
}

// Takes ownership of `result`.
@(private = "file")
pending_finish :: proc(self: ^Pending, result: Fetch_State) {
	result := result
	defer fetch_state_destroy(&result)
	pending, ok := self.request.?
	if !ok {
		return
	}
	self.request = nil
	id, state := pending.id, pending.state
	defer support.arc_release(state)
	sync.guard(&state.mutex)
	for &request in state.in_flight {
		if request.id == id {
			fetch_state_destroy(&request.state)
			request.state = result
			result = {}
			sync.cond_broadcast(&state.wake)
			break
		}
	}
}

// Finishes an unfinished one with `Fetch_State_Dropped`.
@(private = "file")
pending_destroy :: proc(self: ^Pending) {
	pending_finish(self, Fetch_State_Dropped{})
}

@(private = "file")
INTERRUPTED :: Io_Error{.Interrupted, "the video read was cancelled"}

// A queued read. A seek can interrupt it before or during a storage request.
// Free it with `byte_read_destroy`. Crosses threads.
Byte_Read :: struct {
	source:     ^Byte_Source, // Strong.
	generation: u64,
}

byte_read_destroy :: proc(self: ^Byte_Read) {
	support.arc_release(self.source)
	self^ = {}
}

// Reads across chunks until the buffer is full or the video ends. It doesn't
// read `buf`, which may be uninitialized: only the first `count` bytes are
// written.
//
// Fails when storage failed, or the read was cancelled.
@(require_results)
byte_read_read_full_uninit :: proc(self: ^Byte_Read, offset: u64, buf: []u8) -> (count: int, err: Maybe(Io_Error)) {
	return byte_source_fill(self.source, offset, buf, self.generation)
}

// Reserves a read that `byte_source_cancel_pending` can interrupt, even while
// the decoder has it queued behind another read. `self` must be a strong
// reference, of which the read holds another; free it with `byte_read_destroy`.
@(require_results)
byte_source_begin_read :: proc(self: ^Byte_Source) -> Byte_Read {
	sync.guard(&self.state.mutex)
	return {source = support.arc_clone(self), generation = self.state.generation}
}

// Interrupts outstanding `Byte_Read`s, preserving the cached chunks
// and the pinned resource version for subsequent reads.
byte_source_cancel_pending :: proc(self: ^Byte_Source) {
	sync.guard(&self.state.mutex)
	self.state.generation += 1
	sync.cond_broadcast(&self.state.wake)
}

// Takes ownership of `file_source`, a strong reference; copies `url`. Returns
// memory from `allocator`, which any thread that reads also uses; free it with
// `byte_source_destroy`.
@(require_results)
byte_source_make :: proc(file_source: ^File_Source, url: string, allocator := context.allocator) -> Byte_Source {
	state := State {
		chunks    = make([dynamic]State_Chunk, allocator),
		in_flight = make([dynamic]State_In_Flight, allocator),
	}
	return {
		file_source = file_source,
		url = strings.clone(url, allocator),
		state = support.arc_create(state, state_destroy, allocator),
		contents_allocator = allocator,
	}
}

// The resource's size in bytes; `ok` is false when storage supplies no
// length and the end hasn't been read yet.
//
// Fails when the resource's first chunk failed to load, or the source was
// cancelled.
@(require_results)
byte_source_size :: proc(self: ^Byte_Source) -> (size: u64, ok: bool, err: Maybe(Io_Error)) {
	{
		sync.guard(&self.state.mutex)
		if self.state.cancelled {
			return 0, false, INTERRUPTED
		}
		if self.state.version != nil || self.state.size != nil {
			size, ok = self.state.size.?
			return size, ok, nil
		}
	}
	chunk := byte_source_chunk(self, 0, nil) or_return
	support.arc_release(chunk)
	sync.guard(&self.state.mutex)
	size, ok = self.state.size.?
	return size, ok, nil
}

// The resource's total size in bytes, stepping through chunks if storage
// couldn't report it up front. `ok` is false if `is_cancelled` fires
// before the end is reached.
//
// Fails when a chunk failed to load, or the source was cancelled.
@(require_results)
byte_source_resolve_size :: proc(
	self: ^Byte_Source,
	is_cancelled: proc(data: $D) -> bool,
	data: D,
) -> (
	size: u64,
	ok: bool,
	err: Maybe(Io_Error),
) {
	if is_cancelled(data) {
		return 0, false, nil
	}
	size, ok = byte_source_size(self) or_return
	if ok {
		return size, true, nil
	}
	for index := u64(0);; index += 1 {
		if is_cancelled(data) {
			return 0, false, nil
		}
		chunk := byte_source_chunk(self, index, nil) or_return
		defer support.arc_release(chunk)
		sync.guard(&self.state.mutex)
		if len(chunk.bytes) == 0 && self.state.size == nil {
			// A sequential scan can also recognize an exact chunk boundary.
			self.state.size = support.saturating_mul(index, CHUNK_SIZE)
		}
		if size, ok = self.state.size.?; ok {
			return size, true, nil
		}
	}
}

// Reads bytes from `offset` into `buf`, as many as the chunk at
// `offset` has: zero at the end of the resource. It blocks until the
// chunk arrives, so it must not run on the map's thread.
//
// Fails when the chunk failed to load, or the source was cancelled.
@(require_results)
byte_source_read_at :: proc(self: ^Byte_Source, offset: u64, buf: []u8) -> (count: int, err: Maybe(Io_Error)) {
	chunk, start, length, ok := byte_source_read_slice(self, offset, len(buf), nil) or_return
	if !ok {
		return 0, nil
	}
	defer support.arc_release(chunk)
	return copy(buf, chunk.bytes[start:][:length]), nil
}

// Fills `buf` from `offset`, across chunks, up to the end of the
// resource; the count read.
//
// Fails as `byte_source_read_at` does.
@(require_results)
byte_source_read_full :: proc(self: ^Byte_Source, offset: u64, buf: []u8) -> (count: int, err: Maybe(Io_Error)) {
	return byte_source_fill(self, offset, buf, nil)
}

// Fills `buf` from `offset`, across chunks, up to the end of the resource; the
// count read. Fails when a read of `generation` was cancelled.
@(private = "file", require_results)
byte_source_fill :: proc(
	self: ^Byte_Source,
	offset: u64,
	buf: []u8,
	generation: Maybe(u64),
) -> (
	filled: int,
	err: Maybe(Io_Error),
) {
	done := 0
	for done < len(buf) {
		next, overflowed := intrinsics.overflow_add(offset, u64(done))
		if overflowed {
			break
		}
		chunk, start, count, ok := byte_source_read_slice(self, next, len(buf) - done, generation) or_return
		if !ok {
			break
		}
		copy(buf[done:], chunk.bytes[start:][:count])
		support.arc_release(chunk)
		done += count
	}
	return done, nil
}

// Ends every read, now and later, with an error: the player closes.
byte_source_cancel :: proc(self: ^Byte_Source) {
	sync.mutex_lock(&self.state.mutex)
	self.state.cancelled = true
	sync.mutex_unlock(&self.state.mutex)
	sync.cond_broadcast(&self.state.wake)
}

// The part of the chunk at `offset` that a read of `max_len` bytes takes:
// `count` bytes from `start`. The caller owns `chunk`, a new strong reference;
// `ok` is false at the end of the resource.
@(private = "file", require_results)
byte_source_read_slice :: proc(
	self: ^Byte_Source,
	offset: u64,
	max_len: int,
	generation: Maybe(u64),
) -> (
	chunk: Data,
	start: int,
	count: int,
	ok: bool,
	err: Maybe(Io_Error),
) {
	{
		sync.guard(&self.state.mutex)
		if state_interrupted(self.state, generation) {
			return nil, 0, 0, false, INTERRUPTED
		}
		size, sized := self.state.size.?
		if max_len == 0 || sized && offset >= size {
			return nil, 0, 0, false, nil
		}
	}
	index := offset / CHUNK_SIZE
	chunk = byte_source_chunk(self, index, generation) or_return
	start = int(offset - index * CHUNK_SIZE)
	count = min(len(chunk.bytes) - start, max_len)
	if count <= 0 {
		support.arc_release(chunk)
		return nil, 0, 0, false, nil
	}
	return chunk, start, count, true, nil
}

// Chunk `index`, from memory or storage, cut at the resource's end. The caller
// owns `data`, a new strong reference, which is never nil without an `err`:
// past the end it holds no bytes.
@(private = "file", require_results)
byte_source_chunk :: proc(
	self: ^Byte_Source,
	index: u64,
	generation: Maybe(u64),
) -> (
	data: Data,
	err: Maybe(Io_Error),
) {
	state := self.state
	method: Maybe(Loading_Method)
	{
		sync.guard(&state.mutex)
		if state_interrupted(state, generation) {
			return nil, INTERRUPTED
		}
		if cached := state_get_chunk(state, index); cached != nil {
			return cached, nil
		}
		if version, ok := &state.version.?; ok {
			method = version.method
		}
	}
	offset := support.saturating_mul(index, CHUNK_SIZE)
	selected := method.? or_else .Network_Only
	response, fetch_err := byte_source_fetch(self, offset, selected, generation)
	defer response_destroy(&response)
	if error, failed := fetch_err.?; failed {
		if method != nil || error.kind != .Connection_Aborted || !file_source_supports_cache_only(self.file_source) {
			return nil, error
		}
		selected = .Cache_Only
		response = byte_source_fetch(self, offset, selected, generation) or_return
	}
	if selected == .Cache_Only && !caching_is_usable(&response.caching, now()) {
		return nil, Io_Error{.Other, "the cached video range requires revalidation"}
	}
	// Declared before the lock, so that they are freed after it.
	unused: Data
	defer support.arc_release(unused)
	version: Version
	defer version_destroy(&version)
	sync.guard(&state.mutex)
	if state_interrupted(state, generation) {
		return nil, INTERRUPTED
	}
	held := support.arc_clone(response_data(&response))
	if held == nil {
		held = mln_wire.shared_bytes_create(make([dynamic]u8, self.contents_allocator), self.contents_allocator)
	}
	unused = held
	length := u64(len(held.bytes))
	total := response.total_size if response.total_size != nil else state.size
	expected: Maybe(u64)
	if size, ok := total.?; ok {
		expected = min(intrinsics.saturating_sub(size, offset), CHUNK_SIZE)
	}
	version = {
		method    = selected,
		etag      = response.etag,
		modified  = response.modified,
		allocator = response.allocator,
	}
	response.etag = nil
	// Concurrent first reads also have to agree before either can add
	// to the cache. A past-end response may omit its validators.
	if length > CHUNK_SIZE || expected != nil && length != expected || state.size != nil && total != state.size {
		return nil, Io_Error{.Invalid_Data, "inconsistent video range length"}
	}
	if length != 0 {
		pinned, ok := &state.version.?
		if ok && !version_equal(pinned, &version) {
			return nil, Io_Error{.Invalid_Data, "video changed during playback"}
		}
		if !ok {
			state.version = version
			version = {}
		}
	}
	state.size = total
	if total == nil && length < CHUNK_SIZE && (length > 0 || offset == 0) {
		state.size = intrinsics.saturating_add(offset, length)
	}
	state_put_chunk(state, index, held)
	unused = nil
	return held, nil
}

// One response for the chunk at `offset`. The caller owns it.
@(private = "file", require_results)
byte_source_fetch :: proc(
	self: ^Byte_Source,
	offset: u64,
	method: Loading_Method,
	generation: Maybe(u64),
) -> (
	response: Response,
	err: Maybe(Io_Error),
) {
	state := self.state
	resource := resource_source(self.url, self.contents_allocator)
	defer resource_destroy(&resource)
	resource.data_range = [2]u64{offset, intrinsics.saturating_add(offset, CHUNK_SIZE - 1)}
	resource.loading_method = method
	if method == .Network_Only && !file_source_can_request(self.file_source, &resource) {
		return {}, Io_Error{.Connection_Aborted, "no route to the video resource"}
	}
	id: u64
	{
		sync.guard(&state.mutex)
		if state_interrupted(state, generation) {
			return {}, INTERRUPTED
		}
		id = state.next_fetch
		state.next_fetch += 1
		append(&state.in_flight, State_In_Flight{id, Fetch_State_Pending{}})
	}
	pending := Pending{Pending_Request{id, support.arc_clone(state)}}
	request, responder := request_once(support.task_make(pending, proc(pending: ^Pending, response: Response) {
				pending_finish(pending, Fetch_State_Ready(response))
			}, pending_destroy, self.contents_allocator), self.contents_allocator)
	defer request_destroy(&request)
	file_source_load(self.file_source, &resource, responder)
	outcome: Fetch_State
	{
		sync.guard(&state.mutex)
		wait: for {
			cancelled := state_interrupted(state, generation)
			for &in_flight, position in state.in_flight {
				if in_flight.id != id {
					continue
				}
				if cancelled {
					fetch_state_destroy(&in_flight.state)
					ordered_remove(&state.in_flight, position)
				} else if _, waiting := in_flight.state.(Fetch_State_Pending); !waiting {
					outcome = in_flight.state
					unordered_remove(&state.in_flight, position)
					break wait
				}
				break
			}
			if cancelled {
				return {}, INTERRUPTED
			}
			sync.cond_wait(&state.wake, &state.mutex)
		}
	}
	request_destroy(&request)
	ready, is_ready := outcome.(Fetch_State_Ready)
	if !is_ready {
		return {}, Io_Error{.Other, "the video resource produced no response"}
	}
	response = Response(ready)
	if error := response_error_ref(&response); error != nil {
		if total, ok := response.total_size.?; ok && offset >= total {
			return response, nil
		}
		failure := io_error_from_reason(error.reason)
		response_destroy(&response)
		return {}, failure
	}
	return response, nil
}

@(private = "file", require_results)
io_error_from_reason :: proc(reason: Reason) -> Io_Error {
	switch reason {
	case .Not_Found:
		return {.Not_Found, "the video resource was not found"}
	case .Connection:
		return {.Connection_Aborted, "could not reach the video resource"}
	case .Server:
		return {.Other, "the video server returned an error"}
	case .Rate_Limit:
		return {.Other, "the video request was rate limited"}
	case .Other:
		return {.Other, "could not load the video resource"}
	}
	return {}
}
