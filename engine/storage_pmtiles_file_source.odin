package mln_engine

import "base:intrinsics"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "mln:support"
import pmtiles "mln:third_party/pmtiles"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// A request starts on a thread pool: header, metadata and directories are
// read with range requests through the upstream file source (which handles
// caching and HTTP revalidation), and each step continues on the thread that
// answers the one before. A request's sub-request replaces the one before,
// and goes when the request is cancelled.
//
// The first read takes the archive's first 16 KiB, which hold the header and
// the root directory. A cache-only request reads only the cache, and a miss
// at any step answers with `Reason.Not_Found`, as the cache does.

// https://github.com/protomaps/PMTiles/blob/main/spec/v3/spec.md#3-header
@(private = "file")
PMTILES_HEADER_OFFSET :: u64(0)
@(private)
PMTILES_HEADER_LENGTH :: u64(127)
// The bytes that hold the header and the root directory: the spec keeps
// both in the first 16 KiB.
@(private = "file")
PMTILES_FIRST_READ :: u64(16_384)
@(private = "file")
MAX_DIRECTORY_DEPTH :: u32(3)

@(private = "file")
HEADER_CACHE_CAPACITY :: 64
@(private = "file")
METADATA_CACHE_CAPACITY :: 64
@(private)
DIRECTORY_CACHE_CAPACITY :: 256

// Key for a cached PMTiles directory slice.
//
// It holds no allocator, as it compares and hashes as a map key does
// (`Lru`): `directory_key_clone` and `directory_key_destroy` take it. A key
// that only looks one up borrows its URL.
@(private)
Directory_Key :: struct {
	url:    string, // Owned.
	offset: u64,
	length: u64,
}

// Returns memory from `allocator`; free it with `directory_key_destroy`.
@(private = "file", require_results)
directory_key_clone :: proc(self: ^Directory_Key, allocator := context.allocator) -> Directory_Key {
	return {url = strings.clone(self.url, allocator), offset = self.offset, length = self.length}
}

// The URL came from `allocator`.
@(private = "file")
directory_key_destroy :: proc(self: ^Directory_Key, allocator := context.allocator) {
	delete(self.url, allocator)
	self^ = {}
}

// The text of `err`, in temp memory.
@(private = "file", require_results)
pmt_error_text :: proc(err: pmtiles.Pmt_Error) -> string {
	text := strings.builder_make(context.temp_allocator)
	pmtiles.pmt_error_format(&text, err)
	return strings.to_string(text)
}

// Parses a version 3 PMTiles header. A compression or a tile type that the
// spec doesn't define is an error, whose text lives in temp memory.
@(private)
deserialize_header :: proc(s: []u8) -> (header: pmtiles.Header, err: Maybe(string)) {
	if !strings.has_prefix(string(s), "PMTiles") {
		return {}, "not a PMTiles archive"
	}
	if len(s) != int(PMTILES_HEADER_LENGTH) || s[7] != 0x3 {
		return {}, "PMTiles version must be 3"
	}
	parsed, parse_err := pmtiles.header_try_from_bytes(s)
	if parse_err != nil {
		if _, ok := parse_err.(pmtiles.Pmt_Error_Invalid_Compression); ok {
			return {}, "Compression method not supported"
		}
		return {}, pmt_error_text(parse_err)
	}
	supported :: proc(c_: pmtiles.Compression) -> bool {
		return c_ == .None || c_ == .Gzip
	}
	if !supported(parsed.internal_compression) || !supported(parsed.tile_compression) {
		return {}, "Compression method not supported"
	}
	return parsed, nil
}

// The tile id of `z/x/y`, or why it has none.
@(private = "file")
zxy_to_tileid :: proc(z: u8, x, y: u32) -> (tile_id: pmtiles.Tile_Id, err: Maybe(string)) {
	coord, coord_err := pmtiles.tile_coord_make(z, x, y)
	if coord_err != nil {
		return 0, "tile zoom exceeds 64-bit limit" if z > 31 else "tile x/y outside zoom level bounds"
	}
	return pmtiles.tile_id_from_tile_coord(coord), nil
}

@(private = "file", require_results)
accepts_url :: proc(url: string) -> bool {
	return strings.has_prefix(url, PMTILES_PROTOCOL)
}

// The archive's URL. Borrowed: valid while `url` is.
@(private = "file", require_results)
extract_url :: proc(url: string) -> string {
	return url[min(len(PMTILES_PROTOCOL), len(url)):]
}

// The inclusive byte range of `length` bytes at `offset`, or none if empty
// or overflowing `u64`.
@(private = "file", require_results)
byte_range :: proc(offset, length: u64) -> (range: [2]u64, ok: bool) {
	if length == 0 {
		return {}, false
	}
	last, overflows := intrinsics.overflow_add(offset, length - 1)
	if overflows {
		return {}, false
	}
	return {offset, last}, true
}

// How archive metadata/directory reads load: cache-only when the caller asked
// for cache-only, otherwise cache and network.
@(private = "file", require_results)
read_method :: proc(requested: Loading_Method) -> Loading_Method {
	return .All if loading_method_allows_network(requested) else .Cache_Only
}

// Copies `message`. Returns memory from `allocator`; free it with
// `response_destroy`.
@(private = "file", require_results)
err_response :: proc(message: string, allocator := context.allocator) -> Response {
	return response_error(resource_error_make(.Other, message), allocator)
}

// Returns memory from `allocator`; free it with `response_destroy`.
@(private = "file", require_results)
wrap_error :: proc(prefix: string, err: Resource_Error, allocator := context.allocator) -> Response {
	message := fmt.tprintf("%s: %s", prefix, err.message)
	return response_error(resource_error_with_retry_after(err.reason, message, err.retry_after), allocator)
}

// What a PMTiles file source's requests share: the upstream file source and
// bounded in-memory parse caches for headers, TileJSON metadata, and
// directories.
//
// Always behind an Arc: `support.arc_create(state_make(..), ..)`, whose
// `arc.allocator` the caches' keys and values come from, and which each cache
// has as its own, as `Lru` runs its destroy procs with it as
// `context.allocator`. Crosses threads.
@(private = "file")
State :: struct {
	using arc:             support.Arc,
	file_source:           ^File_Source, // Strong.
	header_cache_mutex:    sync.Mutex,
	header_cache:          Lru(string, ^pmtiles.Shared_Header), // guarded by header_cache_mutex. Owned, each value Strong.
	metadata_cache_mutex:  sync.Mutex,
	metadata_cache:        Lru(string, Data), // guarded by metadata_cache_mutex. Owned, each value Strong.
	directory_cache_mutex: sync.Mutex,
	// guarded by directory_cache_mutex. Owned, each value Strong.
	directory_cache:       Lru(Directory_Key, ^pmtiles.Shared_Directory),
}

// Takes ownership of `file_source`, a strong reference. Returns memory from
// `allocator`; free it with `state_destroy`.
@(private = "file", require_results)
state_make :: proc(file_source: ^File_Source, allocator := context.allocator) -> State {
	destroy_url :: proc(url: ^string) {delete(url^)}
	return {
		file_source = file_source,
		header_cache = lru_with_capacity(
			string,
			^pmtiles.Shared_Header,
			HEADER_CACHE_CAPACITY,
			destroy_url,
			proc(header: ^^pmtiles.Shared_Header) {support.arc_release(header^)},
			allocator,
		),
		metadata_cache = lru_with_capacity(
			string,
			Data,
			METADATA_CACHE_CAPACITY,
			destroy_url,
			proc(data: ^Data) {support.arc_release(data^)},
			allocator,
		),
		directory_cache = lru_with_capacity(
			Directory_Key,
			^pmtiles.Shared_Directory,
			DIRECTORY_CACHE_CAPACITY,
			proc(key: ^Directory_Key) {directory_key_destroy(key)},
			proc(directory: ^^pmtiles.Shared_Directory) {support.arc_release(directory^)},
			allocator,
		),
	}
}

@(private = "file")
state_destroy :: proc(self: ^State) {
	file_source_release(self.file_source)
	lru_destroy(&self.header_cache)
	lru_destroy(&self.metadata_cache)
	lru_destroy(&self.directory_cache)
}

// Parses and caches the root directory from the initial 16 KiB read if
// present; one that doesn't parse is left for its own read, which reports
// why. Copies `url`.
@(private = "file")
state_store_root_directory :: proc(self: ^State, url: string, header: ^pmtiles.Header, first: []u8) {
	allocator := self.arc.allocator
	offset, length := header.root_offset, header.root_length
	end, overflows := intrinsics.overflow_add(offset, length)
	if overflows || end > u64(len(first)) {
		return
	}
	slice_ := first[offset:end]
	directory_data: [dynamic]u8
	if header.internal_compression == .Gzip {
		decompressed, err := decompress(slice_, allocator)
		if err != nil {
			return
		}
		directory_data = decompressed
	} else {
		directory_data = slice.clone_to_dynamic(slice_, allocator)
	}
	directory, _ := state_store_directory(self, url, offset, length, directory_data)
	support.arc_release(directory)
}

// Parses and caches a directory slice, deduplicating concurrent loads of
// the same `(url, offset, length)`.
//
// Copies `url`, and takes ownership of `directory_data` on every path. Returns
// a new strong reference; an error's text lives in temp memory.
@(private)
state_store_directory :: proc(
	self: ^State,
	url: string,
	offset: u64,
	length: u64,
	directory_data: [dynamic]u8,
) -> (
	directory: ^pmtiles.Shared_Directory,
	err: Maybe(string),
) {
	allocator := self.arc.allocator
	parsed, parse_err := pmtiles.directory_try_from_bytes(directory_data[:], allocator)
	delete(directory_data)
	if parse_err != nil {
		return nil, pmt_error_text(parse_err)
	}
	key := Directory_Key {
		url    = url,
		offset = offset,
		length = length,
	}
	sync.mutex_lock(&self.directory_cache_mutex)
	if existing := lru_get(&self.directory_cache, key); existing != nil {
		directory = support.arc_clone(existing^)
		sync.mutex_unlock(&self.directory_cache_mutex)
		pmtiles.directory_destroy(&parsed)
		return directory, nil
	}
	directory = pmtiles.shared_directory_create(parsed, allocator)
	lru_try_insert(&self.directory_cache, directory_key_clone(&key, allocator), support.arc_clone(directory), 1)
	sync.mutex_unlock(&self.directory_cache_mutex)
	return directory, nil
}

@(private = "file")
Directory_Walk :: struct {
	header:  ^pmtiles.Shared_Header, // Strong.
	tile_id: pmtiles.Tile_Id,
	offset:  u64,
	length:  u32,
	depth:   u32,
}

// Shares the header. Free it with `directory_walk_destroy`.
@(private = "file", require_results)
directory_walk_clone :: proc(self: ^Directory_Walk) -> Directory_Walk {
	copied := self^
	copied.header = support.arc_clone(self.header)
	return copied
}

@(private = "file")
directory_walk_destroy :: proc(self: ^Directory_Walk) {
	support.arc_release(self.header)
	self^ = {}
}

@(private = "file")
Step :: union #no_nil {
	Step_Header,
	Step_Metadata,
	// Reading the directory that the walk is at.
	Directory_Walk, // Owned.
	Step_Tile,
	Step_Done,
}

@(private = "file")
Step_Header :: struct {}

@(private = "file")
Step_Metadata :: struct {
	header: ^pmtiles.Shared_Header, // Strong.
	range:  [2]u64,
}

@(private = "file")
Step_Tile :: distinct ^pmtiles.Shared_Header // Strong.

@(private = "file")
Step_Done :: struct {}

// Shares the header. Free it with `step_destroy`.
@(private = "file", require_results)
step_clone :: proc(self: ^Step) -> Step {
	switch &step in self {
	case Step_Header:
		return step
	case Step_Metadata:
		return Step_Metadata{support.arc_clone(step.header), step.range}
	case Directory_Walk:
		return directory_walk_clone(&step)
	case Step_Tile:
		return Step_Tile(support.arc_clone((^pmtiles.Shared_Header)(step)))
	case Step_Done:
	}
	return Step_Done{}
}

// Releases the header that the step holds, if any, and leaves `Step_Done`.
@(private = "file")
step_destroy :: proc(self: ^Step) {
	switch &step in self {
	case Step_Header, Step_Done:
	case Step_Metadata:
		support.arc_release(step.header)
	case Directory_Walk:
		directory_walk_destroy(&step)
	case Step_Tile:
		support.arc_release((^pmtiles.Shared_Header)(step))
	}
	self^ = Step_Done{}
}

@(private = "file")
Next :: union #no_nil {
	Next_Fetch,
	Next_Deliver,
	Next_Finish,
	Next_Ignore,
}

// The step to take next, and the sub-request whose response it handles.
@(private = "file")
Next_Fetch_Data :: struct {
	step:     Step, // Owned.
	resource: Resource, // Owned.
}

@(private = "file")
Next_Fetch :: distinct ^Next_Fetch_Data // Owned.

@(private = "file")
Next_Deliver :: distinct Response // Owned.

@(private = "file")
Next_Finish :: distinct Response // Owned.

@(private = "file")
Next_Ignore :: struct {}

// Frees what `self` holds and leaves `Next_Ignore`. The box of a `Next_Fetch`
// came from `allocator`.
@(private = "file")
next_destroy :: proc(self: ^Next, allocator := context.allocator) {
	switch &next in self {
	case Next_Fetch:
		if boxed := (^Next_Fetch_Data)(next); boxed != nil {
			step_destroy(&boxed.step)
			resource_destroy(&boxed.resource)
			free(boxed, allocator)
		}
	case Next_Deliver:
		response_destroy((^Response)(&next))
	case Next_Finish:
		response_destroy((^Response)(&next))
	case Next_Ignore:
	}
	self^ = Next_Ignore{}
}

// Takes ownership of `step` and `sub`. Returns memory from `allocator`; free
// it with `next_destroy`.
@(private = "file", require_results)
next_fetch :: proc(step: Step, sub: Resource, allocator := context.allocator) -> Next {
	boxed := new(Next_Fetch_Data, allocator)
	boxed^ = {step, sub}
	return Next_Fetch(boxed)
}

@(private = "file")
Runner_Inner :: struct {
	step:      Step, // Owned.
	seq:       u64,
	active:    Maybe(Request), // Owned.
	cancelled: bool,
}

// Cancels the sub-request.
@(private = "file")
runner_inner_destroy :: proc(self: ^Runner_Inner) {
	step_destroy(&self.step)
	if active, ok := &self.active.?; ok {
		request_destroy(active)
	}
	self^ = {}
}

// Flat state machine driving one PMTiles request through header, metadata or
// directory traversal, and final tile byte-range fetch.
//
// Always behind an Arc, as `runner_create` returns it, whose `arc.allocator`
// its sub-requests and responses come from, on whichever thread it runs.
// Crosses threads.
@(private = "file")
Runner :: struct {
	using arc:   support.Arc,
	state:       ^State, // Strong.
	url:         string, // Borrowed: valid while `resource` is, whose URL it is a part of.
	resource:    Resource, // Owned.
	responder:   Responder, // Owned.
	inner_mutex: sync.Mutex,
	inner:       Runner_Inner, // guarded by inner_mutex. Owned.
}

// Takes ownership of `state`, a strong reference, and of `resource`, and
// clones `responder`, whose cancel hook it sets. Returns a strong reference to
// memory from `allocator`; release it with `support.arc_release`.
@(private, require_results)
runner_create :: proc(
	state: ^State,
	resource: Resource,
	responder: ^Responder,
	allocator := context.allocator,
) -> ^Runner {
	runner := support.arc_create(
		Runner {
			state = state,
			url = extract_url(resource.url),
			resource = resource,
			responder = responder_clone(responder),
			inner = {step = Step_Done{}},
		},
		runner_destroy,
		allocator,
	)
	cancel_runner := support.arc_downgrade(runner)
	responder_on_cancel(responder, support.job_make(cancel_runner, proc(cancel_runner: ^support.Weak(Runner)) {
				if upgraded := support.weak_upgrade(cancel_runner^); upgraded != nil {
					runner_cancel(upgraded)
					support.arc_release(upgraded)
				}
			}, proc(cancel_runner: ^support.Weak(Runner)) {
				support.weak_release(cancel_runner)
			}, allocator))
	return runner
}

@(private = "file")
runner_destroy :: proc(self: ^Runner) {
	support.arc_release(self.state)
	resource_destroy(&self.resource)
	responder_destroy(&self.responder)
	runner_inner_destroy(&self.inner)
}

@(private = "file")
runner_cancel :: proc(self: ^Runner) {
	sync.mutex_lock(&self.inner_mutex)
	self.inner.cancelled = true
	step := self.inner.step
	self.inner.step = Step_Done{}
	previous := self.inner.active
	self.inner.active = nil
	sync.mutex_unlock(&self.inner_mutex)
	step_destroy(&step)
	if active, ok := &previous.?; ok {
		request_destroy(active)
	}
}

@(private)
runner_start :: proc(self: ^Runner) {
	if !responder_is_cancelled(&self.responder) {
		next := runner_initial_step(self)
		runner_apply(self, next)
	}
}

// The sub-request of the archive's bytes `range`. Free it with
// `resource_destroy`.
@(private = "file", require_results)
runner_meta_resource :: proc(self: ^Runner, range: [2]u64) -> Resource {
	sub := resource_make(.Source, self.url, self.arc.allocator)
	sub.loading_method = read_method(self.resource.loading_method)
	sub.storage_policy = self.resource.storage_policy
	sub.usage = self.resource.usage
	sub.data_range = range
	return sub
}

@(private = "file", require_results)
runner_initial_step :: proc(self: ^Runner) -> Next {
	allocator := self.arc.allocator
	if self.resource.kind == .Tile && self.resource.tile_data == nil {
		return Next_Finish(err_response("tile resource without tile data", allocator))
	}
	sync.mutex_lock(&self.state.header_cache_mutex)
	cached: ^pmtiles.Shared_Header
	if header := lru_get(&self.state.header_cache, self.url); header != nil {
		cached = support.arc_clone(header^)
	}
	sync.mutex_unlock(&self.state.header_cache_mutex)
	if cached != nil {
		return runner_after_header(self, cached)
	}
	sub := runner_meta_resource(self, {PMTILES_HEADER_OFFSET, PMTILES_HEADER_OFFSET + PMTILES_FIRST_READ - 1})
	return next_fetch(Step_Header{}, sub, allocator)
}

// Takes ownership of `next`.
@(private = "file")
runner_apply :: proc(self: ^Runner, next: Next) {
	next := next
	allocator := self.arc.allocator
	switch held in next {
	case Next_Ignore:
	case Next_Deliver:
		runner_send_answer(self, Response(held))
	case Next_Finish:
		sync.mutex_lock(&self.inner_mutex)
		step := self.inner.step
		self.inner.step = Step_Done{}
		previous := self.inner.active
		self.inner.active = nil
		sync.mutex_unlock(&self.inner_mutex)
		step_destroy(&step)
		if active, ok := &previous.?; ok {
			request_destroy(active)
		}
		runner_send_answer(self, Response(held))
	case Next_Fetch:
		// The box goes on the early return too, with its step.
		defer next_destroy(&next, allocator)
		boxed := (^Next_Fetch_Data)(held)
		sync.mutex_lock(&self.inner_mutex)
		if self.inner.cancelled || responder_is_cancelled(&self.responder) {
			sync.mutex_unlock(&self.inner_mutex)
			return
		}
		self.inner.seq += 1
		// The step before goes with the box.
		self.inner.step, boxed.step = boxed.step, self.inner.step
		seq := self.inner.seq
		previous := self.inner.active
		self.inner.active = nil
		sync.mutex_unlock(&self.inner_mutex)
		if active, ok := &previous.?; ok {
			request_destroy(active)
		}

		Captures :: struct {
			runner: ^Runner, // Strong.
			seq:    u64,
		}
		request, responder := request_make(
			support.closure_create(Captures{support.arc_clone(self), seq}, proc(env: rawptr, response: Response) {
					captures := (^Captures)(env)
					runner_on_response(captures.runner, captures.seq, response)
				}, proc(env: ^Captures) {
					support.arc_release(env.runner)
				}, allocator),
			allocator,
		)
		sync.mutex_lock(&self.inner_mutex)
		if self.inner.cancelled || self.inner.seq != seq || responder_is_cancelled(&self.responder) {
			sync.mutex_unlock(&self.inner_mutex)
			request_destroy(&request)
			responder_destroy(&responder)
			return
		}
		self.inner.active = request
		sync.mutex_unlock(&self.inner_mutex)
		file_source_load(self.state.file_source, &boxed.resource, responder)
	}
}

// Sends `response` to the caller. For a `.Cache_Only` request, an error at
// any step means the cache lacks what the request needs, so answer as a
// cache miss (`Reason.Not_Found`). Takes ownership of `response`.
@(private = "file")
runner_send_answer :: proc(self: ^Runner, response: Response) {
	response := response
	if self.resource.loading_method == .Cache_Only && response_is_error(&response) {
		response_destroy(&response)
		responder_send(
			&self.responder,
			response_not_found("PMTiles archive data not in the cache", self.arc.allocator),
		)
	} else {
		responder_send(&self.responder, response)
	}
}

// Takes ownership of `response`.
@(private = "file")
runner_on_response :: proc(self: ^Runner, seq: u64, response: Response) {
	response := response
	sync.mutex_lock(&self.inner_mutex)
	if self.inner.cancelled || self.inner.seq != seq {
		sync.mutex_unlock(&self.inner_mutex)
		response_destroy(&response)
		return
	}
	step := step_clone(&self.inner.step)
	sync.mutex_unlock(&self.inner_mutex)
	next: Next
	switch held in step {
	case Step_Header:
		next = runner_on_header_response(self, response)
	case Step_Metadata:
		next = runner_on_metadata_response(self, &held.header.header, held.range, response)
		step_destroy(&step)
	case Directory_Walk:
		next = runner_on_directory_response(self, held, response)
	case Step_Tile:
		header := (^pmtiles.Shared_Header)(held)
		next = Next_Deliver(decode_tile_response(&header.header, response, self.arc.allocator))
		step_destroy(&step)
	case Step_Done:
		response_destroy(&response)
		next = Next_Ignore{}
	}
	runner_apply(self, next)
}

// Reports an upstream error from a preliminary read (header, metadata, or
// directory). Transient errors keep the upstream request alive so
// `Online_File_Source`'s scheduled retry can still complete the step. Takes
// ownership of `response`.
@(private = "file", require_results)
runner_upstream_error :: proc(self: ^Runner, reason: Reason, response: Response) -> Next {
	if self.resource.loading_method != .Cache_Only && reason_retries(reason) {
		return Next_Deliver(response)
	}
	return Next_Finish(response)
}

// Takes ownership of `response`.
@(private = "file", require_results)
runner_on_header_response :: proc(self: ^Runner, response: Response) -> Next {
	response := response
	defer response_destroy(&response)
	allocator := self.arc.allocator
	switch body in response.body {
	case Resource_Error:
		message := strings.builder_make(context.temp_allocator)
		strings.write_string(&message, "Error fetching PMTiles header: ")
		strings.write_string(&message, body.message)
		if body.message == "" && body.reason == .Not_Found {
			if path, ok := support.strip_prefix(self.url, FILE_PROTOCOL); ok {
				strings.write_string(&message, "path not found: ")
				strings.write_string(&message, path)
			} else {
				strings.write_string(&message, "url not found: ")
				strings.write_string(&message, self.url)
			}
		}
		error := resource_error_with_retry_after(body.reason, strings.to_string(message), body.retry_after)
		return runner_upstream_error(self, body.reason, response_error(error, allocator))
	case Response_Body_Not_Modified:
	case Response_Body_Data:
		data := Data(body).bytes[:]
		parsed, err := deserialize_header(data[:min(len(data), int(PMTILES_HEADER_LENGTH))])
		if text, failed := err.?; failed {
			message := fmt.tprintf("Error parsing PMTiles header: %s", text)
			return Next_Finish(err_response(message, allocator))
		}
		state_store_root_directory(self.state, self.url, &parsed, data)
		header: ^pmtiles.Shared_Header
		sync.mutex_lock(&self.state.header_cache_mutex)
		if existing := lru_get(&self.state.header_cache, self.url); existing != nil {
			header = support.arc_clone(existing^)
		} else {
			header = pmtiles.shared_header_create(parsed, allocator)
			lru_try_insert(&self.state.header_cache, strings.clone(self.url, allocator), support.arc_clone(header), 1)
		}
		sync.mutex_unlock(&self.state.header_cache_mutex)
		return runner_after_header(self, header)
	case Response_Body_No_Content, Response_Body_Absent_Tile:
		return Next_Finish(err_response("PMTiles header response has no data", allocator))
	}
	return Next_Ignore{}
}

// Takes ownership of `header`, a strong reference.
@(private = "file", require_results)
runner_after_header :: proc(self: ^Runner, header: ^pmtiles.Shared_Header) -> Next {
	header := header
	// What moves it on zeroes it.
	defer support.arc_release(header)
	allocator := self.arc.allocator
	if self.resource.kind != .Tile {
		sync.mutex_lock(&self.state.metadata_cache_mutex)
		cached: Data
		if bytes_ := lru_get(&self.state.metadata_cache, self.url); bytes_ != nil {
			cached = support.arc_clone(bytes_^)
		}
		sync.mutex_unlock(&self.state.metadata_cache_mutex)
		if cached != nil {
			return Next_Finish(response_ok(cached, allocator))
		}
		if header.header.metadata_length == 0 {
			return runner_finish_metadata(self, &header.header, nil)
		}
		range, ok := byte_range(header.header.metadata_offset, header.header.metadata_length)
		if !ok {
			return Next_Finish(err_response("PMTiles metadata range overflows", allocator))
		}
		step := Step_Metadata {
			header = header,
			range  = range,
		}
		header = nil
		return next_fetch(step, runner_meta_resource(self, range), allocator)
	}

	tile_data, ok := &self.resource.tile_data.?
	if !ok {
		return Next_Finish(err_response("tile resource without tile data", allocator))
	}
	if tile_data.z < header.header.min_zoom || tile_data.z > header.header.max_zoom {
		return Next_Finish(response_absent_tile(allocator))
	}
	tile_id, err := zxy_to_tileid(tile_data.z, tile_data.x, tile_data.y)
	if text, failed := err.?; failed {
		return Next_Finish(err_response(fmt.tprintf("Invalid tile: %s", text), allocator))
	}
	length, fits := support.try_int_cast(u32, header.header.root_length)
	if !fits {
		return Next_Finish(err_response("Error fetching PMTiles tile: root directory too long", allocator))
	}
	walk := Directory_Walk {
		header  = header,
		tile_id = tile_id,
		offset  = header.header.root_offset,
		length  = length,
		depth   = 0,
	}
	header = nil
	return runner_walk_directories(self, walk)
}

// Takes ownership of `response`.
@(private = "file", require_results)
runner_on_metadata_response :: proc(
	self: ^Runner,
	header: ^pmtiles.Header,
	range: [2]u64,
	response: Response,
) -> Next {
	response := response
	defer response_destroy(&response)
	allocator := self.arc.allocator
	switch body in response.body {
	case Resource_Error:
		return runner_upstream_error(self, body.reason, wrap_error("Error fetching PMTiles metadata", body, allocator))
	case Response_Body_Not_Modified:
	case Response_Body_Data:
		bytes_ := Data(body).bytes[:]
		if header.internal_compression == .Gzip {
			decompressed, err := decompress(bytes_, allocator)
			if text, failed := err.?; failed {
				message := fmt.tprintf("Error decompressing PMTiles metadata: %s", text)
				return Next_Finish(err_response(message, allocator))
			}
			defer delete(decompressed)
			return runner_finish_metadata(self, header, decompressed[:])
		}
		return runner_finish_metadata(self, header, bytes_)
	case Response_Body_No_Content, Response_Body_Absent_Tile:
		message := fmt.tprintf("PMTiles metadata response has no data (range=%d-%d)", range[0], range[1])
		return Next_Finish(err_response(message, allocator))
	}
	return Next_Ignore{}
}

@(private = "file", require_results)
runner_finish_metadata :: proc(self: ^Runner, header: ^pmtiles.Header, data: []u8) -> Next {
	allocator := self.arc.allocator
	temp := context.temp_allocator
	array :: proc(values: ..serde_json.Value) -> serde_json.Value {
		list := make(serde_json.Array, 0, len(values), context.temp_allocator)
		append(&list, ..values)
		return list
	}
	// The header's members win over the metadata's, which may be stale or
	// name another tile URL.
	members := make([dynamic]serde_json.Member, 0, 6, temp)
	append(
		&members,
		serde_json.Member{"tiles", array(strings.concatenate({PMTILES_PROTOCOL, self.url}, temp))},
		serde_json.Member{"minzoom", u64(header.min_zoom)},
		serde_json.Member{"maxzoom", u64(header.max_zoom)},
		serde_json.Member {
			"bounds",
			array(header.min_longitude, header.min_latitude, header.max_longitude, header.max_latitude),
		},
		serde_json.Member{"center", array(header.center_longitude, header.center_latitude, u64(header.center_zoom))},
	)
	if header.tile_type == .Mlt {
		append(&members, serde_json.Member{"encoding", "mlt"})
	}
	metadata: serde_json.Object
	if len(data) != 0 {
		if err, ok := support.utf8_validate(data); !ok {
			message := strings.concatenate(
				{"Error parsing PMTiles metadata: ", support.utf8_error_text(err, temp)},
				temp,
			)
			return Next_Finish(err_response(message, allocator))
		}
		parsed, err := serde_json.from_str(string(data), temp)
		if err != nil {
			message := strings.builder_make(temp)
			strings.write_string(&message, "Error parsing PMTiles metadata: ")
			serde_json.error_format(&message, err)
			return Next_Finish(err_response(strings.to_string(message), allocator))
		}
		ok: bool
		metadata, ok = parsed.(serde_json.Object)
		if !ok {
			return Next_Finish(err_response("Error parsing PMTiles metadata: not a JSON object", allocator))
		}
	}
	tilejson := archive_tilejson(members[:], metadata[:], temp)
	bytes_ := mln_wire.shared_bytes_create(slice.clone_to_dynamic(transmute([]u8)tilejson, allocator), allocator)
	sync.mutex_lock(&self.state.metadata_cache_mutex)
	lru_try_insert(&self.state.metadata_cache, strings.clone(self.url, allocator), support.arc_clone(bytes_), 1)
	sync.mutex_unlock(&self.state.metadata_cache_mutex)
	return Next_Finish(response_ok(bytes_, allocator))
}

// Takes ownership of `walk`.
@(private = "file", require_results)
runner_walk_directories :: proc(self: ^Runner, walk: Directory_Walk) -> Next {
	walk := walk
	// What moves its header on zeroes it.
	defer directory_walk_destroy(&walk)
	allocator := self.arc.allocator
	for {
		if walk.depth > MAX_DIRECTORY_DEPTH {
			message := "Error fetching PMTiles tile address: Maximum directory depth exceeded"
			return Next_Finish(err_response(message, allocator))
		}
		key := Directory_Key {
			url    = self.url,
			offset = walk.offset,
			length = u64(walk.length),
		}
		sync.mutex_lock(&self.state.directory_cache_mutex)
		directory: ^pmtiles.Shared_Directory
		if cached := lru_get(&self.state.directory_cache, key); cached != nil {
			directory = support.arc_clone(cached^)
		}
		sync.mutex_unlock(&self.state.directory_cache_mutex)
		if directory == nil {
			range, ok := byte_range(walk.offset, u64(walk.length))
			if !ok {
				message := fmt.tprintf("Invalid PMTiles directory range: %d bytes at %d", walk.length, walk.offset)
				return Next_Finish(err_response(message, allocator))
			}
			step := walk
			walk = {}
			return next_fetch(step, runner_meta_resource(self, range), allocator)
		}
		defer support.arc_release(directory)
		entry := pmtiles.directory_find_tile_id(&directory.directory, walk.tile_id)
		if entry == nil {
			return Next_Finish(response_absent_tile(allocator))
		}
		is_tile := entry.run_length > 0
		header := &walk.header.header
		base := header.data_offset if is_tile else header.leaf_offset
		entry_offset, overflows := intrinsics.overflow_add(base, entry.offset)
		if overflows {
			message := "Error fetching PMTiles tile address: entry offset overflows"
			return Next_Finish(err_response(message, allocator))
		}
		if is_tile {
			owned := walk.header
			walk.header = nil
			return runner_fetch_tile(self, owned, entry_offset, entry.length)
		}
		walk.offset = entry_offset
		walk.length = entry.length
		walk.depth += 1
	}
}

// Takes ownership of `walk` and `response`.
@(private = "file", require_results)
runner_on_directory_response :: proc(self: ^Runner, walk: Directory_Walk, response: Response) -> Next {
	walk, response := walk, response
	// What moves the walk on zeroes it.
	defer directory_walk_destroy(&walk)
	defer response_destroy(&response)
	allocator := self.arc.allocator
	switch body in response.body {
	case Resource_Error:
		return runner_upstream_error(
			self,
			body.reason,
			wrap_error("Error fetching PMTiles directory", body, allocator),
		)
	case Response_Body_Not_Modified:
	case Response_Body_Data:
		data := Data(body).bytes[:]
		directory_data: [dynamic]u8
		if walk.header.header.internal_compression == .Gzip {
			decompressed, err := decompress(data, allocator)
			if text, failed := err.?; failed {
				message := fmt.tprintf("Error decompressing PMTiles directory: %s", text)
				return Next_Finish(err_response(message, allocator))
			}
			directory_data = decompressed
		} else {
			directory_data = slice.clone_to_dynamic(data, allocator)
		}
		directory, err := state_store_directory(self.state, self.url, walk.offset, u64(walk.length), directory_data)
		if text, failed := err.?; failed {
			message := fmt.tprintf("Error parsing PMTiles directory: %s", text)
			return Next_Finish(err_response(message, allocator))
		}
		support.arc_release(directory)
		owned := walk
		walk = {}
		return runner_walk_directories(self, owned)
	case Response_Body_No_Content, Response_Body_Absent_Tile:
		return Next_Finish(err_response("PMTiles directory response has no data", allocator))
	}
	return Next_Ignore{}
}

// Takes ownership of `header`, a strong reference.
@(private = "file", require_results)
runner_fetch_tile :: proc(self: ^Runner, header: ^pmtiles.Shared_Header, offset: u64, length: u32) -> Next {
	allocator := self.arc.allocator
	range, ok := byte_range(offset, u64(length))
	if !ok {
		support.arc_release(header)
		return Next_Finish(err_response("Error fetching PMTiles tile: range overflows", allocator))
	}
	sub := resource_make(.Source, self.url, allocator)
	sub.loading_method = self.resource.loading_method
	sub.storage_policy = self.resource.storage_policy
	sub.usage = self.resource.usage
	if prior, has_prior := &self.resource.prior.?; has_prior {
		sub.prior = prior_clone(prior, allocator)
	}
	sub.minimum_update_interval = self.resource.minimum_update_interval
	sub.priority = self.resource.priority
	request_order_destroy(&sub.order)
	sub.order = request_order_clone(&self.resource.order)
	sub.data_range = range
	return next_fetch(Step_Tile(header), sub, allocator)
}

// Takes ownership of `response`. Returns memory from `allocator`, or
// `response` itself; free it with `response_destroy`.
@(private = "file", require_results)
decode_tile_response :: proc(header: ^pmtiles.Header, response: Response, allocator := context.allocator) -> Response {
	response := response
	switch body in response.body {
	case Resource_Error:
		wrapped := wrap_error("Error fetching PMTiles tile", body, allocator)
		response_destroy(&response)
		return wrapped
	case Response_Body_Not_Modified:
	case Response_Body_Data:
		// Support uncompressed tiles even when the archive header says gzip.
		data := Data(body)
		if header.tile_compression == .Gzip && is_compressed(data.bytes[:]) {
			decompressed, err := decompress(data.bytes[:], allocator)
			if text, failed := err.?; failed {
				response_destroy(&response)
				return err_response(fmt.tprintf("Error decompressing PMTiles tile: %s", text), allocator)
			}
			response.body = Response_Body_Data(mln_wire.shared_bytes_create(decompressed, allocator))
			support.arc_release(data)
		}
	case Response_Body_No_Content, Response_Body_Absent_Tile:
		response_destroy(&response)
		return err_response("Error fetching PMTiles tile: response has no data", allocator)
	}
	return response
}

// The `Pmtiles` file source: `pmtiles://` URLs of local or remote archives.
//
// Always behind an Arc, as `pm_tiles_file_source_create` returns it, whose one
// count its interface, `&source.file_source`, shares. Crosses threads.
@(private)
PM_Tiles_File_Source :: struct {
	using arc:   support.Arc,
	file_source: File_Source,
	state:       ^State, // Strong.
	pool:        Pool, // Owned.
}

// A PMTiles file source that reads archives through `archives`, and
// starts its requests on `pool`.
//
// Takes ownership of `archives`, a strong reference, and of `pool`. Returns a
// strong reference to memory from `allocator`, which its requests also use, on
// any thread; release it with `support.arc_release`.
@(private, require_results)
pm_tiles_file_source_create :: proc(
	archives: ^File_Source,
	pool: Pool,
	allocator := context.allocator,
) -> ^PM_Tiles_File_Source {
	self := support.arc_create(
		PM_Tiles_File_Source {
			state = support.arc_create(state_make(archives, allocator), state_destroy, allocator),
			pool = pool,
		},
		pm_tiles_file_source_destroy,
		allocator,
	)
	self.file_source = {
		owner  = &self.arc,
		vtable = &pm_tiles_file_source_vtable,
	}
	return self
}

@(private = "file")
pm_tiles_file_source_destroy :: proc(self: ^PM_Tiles_File_Source) {
	support.arc_release(self.state)
	pool_destroy(&self.pool)
}

@(private = "file", rodata)
pm_tiles_file_source_vtable := File_Source_VTable {
	load                = pm_tiles_file_source_load,
	can_request         = pm_tiles_file_source_can_request,
	supports_cache_only = pm_tiles_file_source_supports_cache_only,
}

// `File_Source_VTable.load` of a `PM_Tiles_File_Source`. Takes ownership of
// `responder`.
@(private = "file")
pm_tiles_file_source_load :: proc(file_source: ^File_Source, resource: ^Resource, responder: Responder) {
	self := container_of(file_source, PM_Tiles_File_Source, "file_source")
	allocator := self.arc.allocator
	responder := responder
	runner := runner_create(support.arc_clone(self.state), resource_clone(resource, allocator), &responder, allocator)
	pool_spawn(&self.pool, support.job_make(runner, proc(runner: ^^Runner) {
				runner_start(runner^)
			}, proc(runner: ^^Runner) {
				support.arc_release(runner^)
			}, allocator))
	responder_destroy(&responder)
}

// `File_Source_VTable.can_request` of a `PM_Tiles_File_Source`.
@(private = "file")
pm_tiles_file_source_can_request :: proc(file_source: ^File_Source, resource: ^Resource) -> bool {
	return accepts_url(resource.url)
}

// `File_Source_VTable.supports_cache_only` of a `PM_Tiles_File_Source`.
@(private = "file")
pm_tiles_file_source_supports_cache_only :: proc(file_source: ^File_Source) -> bool {
	self := container_of(file_source, PM_Tiles_File_Source, "file_source")
	return file_source_supports_cache_only(self.state.file_source)
}
