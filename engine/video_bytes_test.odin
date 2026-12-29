#+test
#+private file
package mln_engine

import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import "mln:sys/platform"
import mln_wire "mln:wire"

Mode :: union #no_nil {
	Mode_Known,
	// Answers from a cache at once, and from the network when it is asked.
	[dynamic]u8, // Owned.
	Mode_Cache_Only,
}

Mode_Known :: struct {}

Mode_Cache_Only :: struct {}

mode_destroy :: proc(self: ^Mode) {
	if fresh, ok := self.([dynamic]u8); ok {
		delete(fresh)
	}
	self^ = {}
}

// Serves `bytes` with `total_size` under `Mode_Known`, or serves `bytes`
// from cache without a size and handles `.Network_Only` requests per `mode`.
Bytes :: struct {
	using arc:     support.Arc,
	file_source:   File_Source,
	bytes:         [dynamic]u8, // Owned.
	mode:          Mode, // Owned.
	threads_mutex: sync.Mutex,
	// The threads that answer, joined when the source is destroyed, so that the
	// test ends after them.
	threads:       [dynamic]Join_Handle(struct {}), // guarded by threads_mutex. Owned.
}

@(rodata)
bytes_vtable := File_Source_VTable {
	load                = bytes_load,
	can_request         = bytes_can_request,
	supports_cache_only = bytes_supports_cache_only,
}

// Takes ownership of `bytes_` and `mode`.
bytes_source :: proc(bytes_: [dynamic]u8, mode: Mode) -> ^File_Source {
	value := Bytes {
		bytes   = bytes_,
		mode    = mode,
		threads = make([dynamic]Join_Handle(struct {})),
	}
	return file_source_of(value, &bytes_vtable, bytes_destroy)
}

bytes_destroy :: proc(self: ^Bytes) {
	for thread in self.threads {
		_ = join_handle_join(thread)
	}
	delete(self.threads)
	delete(self.bytes)
	mode_destroy(&self.mode)
}

// What a thread of `bytes_load` sends, and to whom.
Bytes_Answer :: struct {
	responder: Responder, // Owned.
	response:  Response, // Owned.
}

bytes_load :: proc(self: ^File_Source, resource: ^Resource, responder: Responder) {
	responder := responder
	self := container_of(self, Bytes, "file_source")
	range := resource.data_range.?
	first, last := range[0], range[1]
	net := resource.loading_method == .Network_Only
	_, known := self.mode.(Mode_Known)
	known_size := known || net
	source := self.bytes[:]
	if net {
		switch &mode in self.mode {
		case Mode_Known:
		case [dynamic]u8:
			source = mode[:]
		case Mode_Cache_Only:
			responder_send(&responder, response_error(resource_error_make(.Other, "unsupported request")))
			responder_destroy(&responder)
			return
		}
	}
	total := u64(len(source))
	response: Response
	if first >= total {
		if known_size {
			response = response_error(resource_error_make(.Other, "range not satisfiable"))
		} else {
			response = response_ok(mln_wire.shared_bytes_create(make([dynamic]u8)))
		}
	} else {
		data := slice.clone_to_dynamic(source[first:min(last + 1, total)])
		response = Response {
			body = Response_Body_Data(mln_wire.shared_bytes_create(data)),
		}
	}
	if known_size {
		response.total_size = total
	}
	thread, err := spawn(
		"video-bytes",
		support.job_make(Bytes_Answer{responder, response}, proc(answer: ^Bytes_Answer) {
				responder_send(&answer.responder, answer.response)
				answer.response = {}
			}, proc(answer: ^Bytes_Answer) {
				responder_destroy(&answer.responder)
				response_destroy(&answer.response)
			}),
	)
	assert(err == platform.NO_ERROR)
	sync.mutex_lock(&self.threads_mutex)
	append(&self.threads, thread)
	sync.mutex_unlock(&self.threads_mutex)
}

bytes_can_request :: proc(self: ^File_Source, resource: ^Resource) -> bool {
	self := container_of(self, Bytes, "file_source")
	_, cache_only := self.mode.(Mode_Cache_Only)
	return !cache_only || loading_method_allows_cache(resource.loading_method)
}

bytes_supports_cache_only :: proc(_: ^File_Source) -> bool {
	return true
}

bytes_ :: proc(length: int) -> [dynamic]u8 {
	out := make([dynamic]u8, length)
	for &byte_, i in out {
		byte_ = u8(i % 251)
	}
	return out
}

filled :: proc(value: u8, length: int) -> [dynamic]u8 {
	out := make([dynamic]u8, length)
	slice.fill(out[:], value)
	return out
}

full_chunk :: proc(value: u8) -> Response {
	return response_ok(mln_wire.shared_bytes_create(filled(value, int(CHUNK_SIZE))))
}

// Returns a strong reference. `T` embeds `arc` and `file_source`.
file_source_of :: proc {
	file_source_of_plain,
	file_source_of_destroy,
}

file_source_of_destroy :: proc(value: $T, vtable: ^File_Source_VTable, $destroy: proc(self: ^T)) -> ^File_Source {
	return file_source_set(support.arc_create(value, destroy), vtable)
}

file_source_of_plain :: proc(value: $T, vtable: ^File_Source_VTable) -> ^File_Source {
	return file_source_set(support.arc_create(value), vtable)
}

file_source_set :: proc(source: ^$T, vtable: ^File_Source_VTable) -> ^File_Source {
	source.file_source = {
		owner  = &source.arc,
		vtable = vtable,
	}
	return &source.file_source
}

always_can_request :: proc(_: ^File_Source, _: ^Resource) -> bool {
	return true
}

expect_size :: proc(
	t: ^testing.T,
	expected: Maybe(u64),
	size: u64,
	ok: bool,
	err: Maybe(Io_Error),
	loc := #caller_location,
) {
	testing.expect_value(t, err, nil, loc = loc)
	testing.expect_value(t, Maybe(u64)(size) if ok else nil, expected, loc = loc)
}

expect_read :: proc(t: ^testing.T, expected: int, count: int, err: Maybe(Io_Error), loc := #caller_location) {
	testing.expect_value(t, err, nil, loc = loc)
	testing.expect_value(t, count, expected, loc = loc)
}

expect_error :: proc(
	t: ^testing.T,
	expected: Io_Error_Kind,
	count: int,
	err: Maybe(Io_Error),
	loc := #caller_location,
) {
	error, failed_ := err.?
	testing.expectf(t, failed_, "read %d bytes", count, loc = loc)
	testing.expect_value(t, error.kind, expected, loc = loc)
}

@(test)
video__bytes__tests__reads_cross_chunks_and_stop_at_the_end :: proc(t: ^testing.T) {
	testkit.begin(t)
	content := bytes_(int(CHUNK_SIZE) * 2 + 100)
	defer delete(content)
	source := byte_source_make(bytes_source(slice.clone_to_dynamic(content[:]), Mode_Known{}), "file://video")
	defer byte_source_destroy(&source)
	expect_size(t, u64(len(content)), byte_source_size(&source))
	buf: [300]u8
	offset := CHUNK_SIZE - 50
	expect_read(t, 300, byte_source_read_full(&source, offset, buf[:]))
	testing.expect(t, slice.equal(buf[:], content[offset:][:300]))
	uninit: [16]u8 = ---
	expect_read(t, 16, byte_source_read_at(&source, 10, uninit[:]))
	testing.expect(t, slice.equal(uninit[:], content[10:26]))
	end := u64(len(content))
	expect_read(t, 40, byte_source_read_full(&source, end - 40, buf[:]))
	expect_read(t, 0, byte_source_read_at(&source, end, buf[:]))

	aligned := bytes_(int(CHUNK_SIZE))
	boundary := byte_source_make(bytes_source(aligned, Mode_Known{}), "https://video")
	defer byte_source_destroy(&boundary)
	expect_read(t, 0, byte_source_read_at(&boundary, CHUNK_SIZE, buf[:]))
}

@(test)
video__bytes__tests__the_first_read_uses_one_version_even_without_a_size_query :: proc(t: ^testing.T) {
	testkit.begin(t)
	cached := filled(1, int(CHUNK_SIZE) + 100)
	fresh := filled(2, int(CHUNK_SIZE) + 250)
	fresh_len := u64(len(fresh))
	source := byte_source_make(bytes_source(cached, fresh), "https://video")
	defer byte_source_destroy(&source)
	buf: [4]u8
	expect_read(t, 4, byte_source_read_full(&source, CHUNK_SIZE - 2, buf[:]))
	testing.expect_value(t, buf, [4]u8{2, 2, 2, 2})
	expect_size(t, fresh_len, byte_source_size(&source))
}

@(test)
video__bytes__tests__a_changed_etag_rejects_the_next_range_even_at_the_same_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	Replaced :: struct {
		using arc:   support.Arc,
		file_source: File_Source,
	}
	@(static, rodata)
	replaced_vtable := File_Source_VTable {
		load = proc(_: ^File_Source, resource: ^Resource, responder: Responder) {
			responder := responder
			start := resource.data_range.?[0]
			response := full_chunk(0)
			response.etag = strings.clone("old" if start == 0 else "new", response.allocator)
			response.total_size = 2 * CHUNK_SIZE
			responder_send(&responder, response)
			responder_destroy(&responder)
		},
		can_request = always_can_request,
	}
	source := byte_source_make(file_source_of(Replaced{}, &replaced_vtable), "https://video")
	defer byte_source_destroy(&source)
	buf: [2]u8
	expect_error(t, .Invalid_Data, byte_source_read_full(&source, CHUNK_SIZE - 1, buf[:]))
}

@(test)
video__bytes__tests__a_missing_offline_chunk_cannot_be_filled_from_a_newer_video :: proc(t: ^testing.T) {
	testkit.begin(t)
	Prefix :: struct {
		using arc:   support.Arc,
		file_source: File_Source,
	}
	@(static, rodata)
	prefix_vtable := File_Source_VTable {
		load = proc(_: ^File_Source, resource: ^Resource, responder: Responder) {
			responder := responder
			start := resource.data_range.?[0]
			response: Response
			if start == 0 && resource.loading_method == .Network_Only {
				response = response_error(resource_error_make(.Connection, "offline"))
			} else if start == 0 {
				response = full_chunk(1)
			} else if resource.loading_method == .Cache_Only {
				response = response_not_found("missing chunk")
			} else {
				response = full_chunk(2)
			}
			responder_send(&responder, response)
			responder_destroy(&responder)
		},
		can_request = always_can_request,
		supports_cache_only = proc(_: ^File_Source) -> bool {return true},
	}
	source := byte_source_make(file_source_of(Prefix{}, &prefix_vtable), "https://video")
	defer byte_source_destroy(&source)
	expect_size(t, nil, byte_source_size(&source))
	buf: [2]u8
	expect_error(t, .Not_Found, byte_source_read_full(&source, CHUNK_SIZE - 1, buf[:]))
}

@(test)
video__bytes__tests__resolve_size_reads_to_the_end_of_a_cache_only_source_without_a_length :: proc(t: ^testing.T) {
	testkit.begin(t)
	cached := bytes_(int(CHUNK_SIZE) + 123)
	cached_len := u64(len(cached))
	source := byte_source_make(bytes_source(cached, Mode_Cache_Only{}), "https://v")
	defer byte_source_destroy(&source)
	expect_size(t, nil, byte_source_size(&source))
	expect_size(t, nil, byte_source_resolve_size(&source, proc(cancelled: bool) -> bool {return cancelled}, true))
	expect_size(
		t,
		cached_len,
		byte_source_resolve_size(&source, proc(cancelled: bool) -> bool {return cancelled}, false),
	)
	expect_size(t, cached_len, byte_source_size(&source))
}

// What a read on another thread returned.
Read_Result :: struct {
	count: int,
	err:   Maybe(Io_Error),
}

join_read :: proc(read: Join_Handle(Read_Result)) -> (count: int, err: Maybe(Io_Error)) {
	result := join_handle_join(read)
	return result.count, result.err
}

// A file source that hands each responder to the test.
Sending :: struct {
	using arc:   support.Arc,
	file_source: File_Source,
	responders:  support.Sender(Responder), // Owned.
}

@(rodata)
sending_vtable := File_Source_VTable {
	load = proc(self: ^File_Source, _: ^Resource, responder: Responder) {
		sending := container_of(self, Sending, "file_source")
		assert(support.sender_send(sending.responders, responder))
	},
	can_request = always_can_request,
}

// Takes ownership of `responders`.
sending_source :: proc(responders: support.Sender(Responder)) -> ^Byte_Source {
	file_source := file_source_of(Sending{responders = responders}, &sending_vtable, proc(self: ^Sending) {
		support.sender_destroy(&self.responders)
	})
	return support.arc_create(byte_source_make(file_source, "https://video"), byte_source_destroy)
}

@(test)
video__bytes__tests__cancelling_pending_reads_interrupts_the_queue_and_keeps_the_pinned_version :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	tx, rx := support.channel_make(Responder, responder_destroy)
	defer support.receiver_destroy(&rx)
	source := sending_source(tx)
	defer support.arc_release(source)
	Start :: struct {
		read:   Byte_Read, // Owned.
		offset: u64,
	}
	start :: proc(source: ^Byte_Source, offset: u64) -> Join_Handle(Read_Result) {
		captures := Start {
			read   = byte_source_begin_read(source),
			offset = offset,
		}
		thread, err := spawn("video-read", support.task_make(captures, proc(captured: ^Start, out: ^Read_Result) {
				buf: [1]u8 = ---
				out.count, out.err = byte_read_read_full_uninit(&captured.read, captured.offset, buf[:])
			}, proc(captured: ^Start) {
				byte_read_destroy(&captured.read)
			}))
		assert(err == platform.NO_ERROR)
		return thread
	}
	chunk :: proc(tag: string) -> Response {
		response := full_chunk(1)
		response.etag = strings.clone(tag, response.allocator)
		return response
	}
	answer_next :: proc(t: ^testing.T, rx: support.Receiver(Responder), response: Response) {
		responder, ok := support.receiver_recv(rx)
		testing.expect(t, ok)
		responder_send(&responder, response)
		responder_destroy(&responder)
	}
	first := start(source, 0)
	answer_next(t, rx, chunk("v1"))
	expect_read(t, 1, join_read(first))
	active := start(source, CHUNK_SIZE)
	pending, ok := support.receiver_recv(rx)
	defer responder_destroy(&pending)
	testing.expect(t, ok)
	queued := byte_source_begin_read(source)
	defer byte_read_destroy(&queued)
	byte_source_cancel_pending(source)
	expect_error(t, .Interrupted, join_read(active))
	testing.expect(t, responder_is_cancelled(&pending))
	buf: [1]u8 = ---
	expect_error(t, .Interrupted, byte_read_read_full_uninit(&queued, 0, buf[:]))
	expect_read(t, 1, join_read(start(source, 0)))
	next := start(source, CHUNK_SIZE)
	answer_next(t, rx, chunk("v2"))
	expect_error(t, .Invalid_Data, join_read(next))
}

@(test)
video__bytes__tests__a_cancelled_source_stops_reading :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Takes the one responder that the read asks for.
	loading, loads := support.channel_make(Responder, responder_destroy)
	defer support.receiver_destroy(&loads)
	source := sending_source(loading)
	defer support.arc_release(source)
	reader := support.arc_clone(source)
	read, err := spawn("video-read", support.task_make(reader, proc(reader: ^^Byte_Source, out: ^Read_Result) {
			buf: [4]u8
			out.count, out.err = byte_source_read_at(reader^, 0, buf[:])
		}, proc(reader: ^^Byte_Source) {
			support.arc_release(reader^)
		}))
	testing.expect_value(t, err, platform.NO_ERROR)
	pending, ok := support.receiver_recv(loads)
	defer responder_destroy(&pending)
	testing.expect(t, ok)
	byte_source_cancel(source)
	expect_error(t, .Interrupted, join_read(read))
	testing.expect(t, responder_is_cancelled(&pending))
}

// A file source that destroys each responder without an answer.
Drop_Network :: struct {
	using arc:   support.Arc,
	file_source: File_Source,
}

@(rodata)
drop_network_vtable := File_Source_VTable {
	load = proc(_: ^File_Source, _: ^Resource, responder: Responder) {
		responder := responder
		responder_destroy(&responder)
	},
	can_request = always_can_request,
}

when HAS_AMBIENT_CACHE {
	@(test)
	video__bytes__tests__an_abandoned_cached_loader_read_returns_an_error :: proc(t: ^testing.T) {
		testkit.begin(t)
		Miss_Cache :: struct {
			using arc: support.Arc,
			cache:     Cache,
		}
		@(static, rodata)
		miss_cache_vtable := Cache_VTable {
			file_source = {load = proc(_: ^File_Source, _: ^Resource, responder: Responder) {
					responder := responder
					responder_send(&responder, response_not_found("miss"))
					responder_destroy(&responder)
				}, can_request = always_can_request},
			put = proc(_: ^Cache, _: ^Resource, _: ^Response) {},
		}
		miss := support.arc_create(Miss_Cache{})
		miss.cache = {
			owner  = &miss.arc,
			vtable = &miss_cache_vtable,
		}

		pool := pool_make(1)
		defer pool_destroy(&pool)
		builder_ := loader_builder(&pool)
		builder_ = loader_builder_database(builder_, &miss.cache)
		builder_ = loader_builder_network(builder_, file_source_of(Drop_Network{}, &drop_network_vtable))
		loader: ^Loader = loader_builder_build(builder_)
		source := byte_source_make(&loader.file_source, "https://example.test/video.mp4")
		defer byte_source_destroy(&source)
		buf: [4]u8
		expect_error(t, .Other, byte_source_read_at(&source, 0, buf[:]))
	}
}

// A responder destroyed without an answer ends the read, whatever cache the
// build has.
@(test)
port__video__bytes__a_dropped_responder_ends_the_read :: proc(t: ^testing.T) {
	testkit.begin(t)
	source := byte_source_make(file_source_of(Drop_Network{}, &drop_network_vtable), "https://video")
	defer byte_source_destroy(&source)
	buf: [4]u8
	count, err := byte_source_read_at(&source, 0, buf[:])
	expect_error(t, .Other, count, err)
	testing.expect_value(t, (err.? or_else {}).message, "the video resource produced no response")
}

// The nine first chunks of a longer video, of which the cache keeps the eight
// that were read last.
@(test)
port__video__bytes__the_cache_keeps_the_chunks_read_last :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A video of ten chunks that counts the requests.
	Counted :: struct {
		using arc:   support.Arc,
		file_source: File_Source,
		loads:       ^int, // Borrowed: valid until the test ends.
	}
	@(static, rodata)
	counted_vtable := File_Source_VTable {
		load = proc(self: ^File_Source, _: ^Resource, responder: Responder) {
			responder := responder
			container_of(self, Counted, "file_source").loads^ += 1
			response := full_chunk(0)
			response.total_size = 10 * CHUNK_SIZE
			responder_send(&responder, response)
			responder_destroy(&responder)
		},
		can_request = always_can_request,
	}
	loads := 0
	source := byte_source_make(file_source_of(Counted{loads = &loads}, &counted_vtable), "https://video")
	defer byte_source_destroy(&source)
	buf: [1]u8
	for index in u64(0) ..< 8 {
		expect_read(t, 1, byte_source_read_at(&source, index * CHUNK_SIZE, buf[:]))
	}
	testing.expect_value(t, loads, 8)
	expect_read(t, 1, byte_source_read_at(&source, 0, buf[:]))
	testing.expect_value(t, loads, 8)
	expect_read(t, 1, byte_source_read_at(&source, 8 * CHUNK_SIZE, buf[:]))
	testing.expect_value(t, loads, 9)
	expect_read(t, 1, byte_source_read_at(&source, 0, buf[:]))
	testing.expect_value(t, loads, 9)
	expect_read(t, 1, byte_source_read_at(&source, 1 * CHUNK_SIZE, buf[:]))
	testing.expect_value(t, loads, 10)
}

// A file source that answers each request through `answer`, which gets the
// request's first byte, its loading method and how many came before.
Scripted :: struct {
	using arc:   support.Arc,
	file_source: File_Source,
	answer:      proc(start: u64, method: Loading_Method, before: int) -> Response,
	loads:       ^int, // Borrowed: valid until the test ends.
}

@(rodata)
scripted_vtable := File_Source_VTable {
	load = proc(self: ^File_Source, resource: ^Resource, responder: Responder) {
		responder := responder
		scripted := container_of(self, Scripted, "file_source")
		response := scripted.answer(resource.data_range.?[0], resource.loading_method, scripted.loads^)
		scripted.loads^ += 1
		responder_send(&responder, response)
		responder_destroy(&responder)
	},
	can_request = always_can_request,
	supports_cache_only = proc(_: ^File_Source) -> bool {return true},
}

// A source of the responses that `answer` makes, counted in `loads`.
scripted_source :: proc(
	loads: ^int,
	answer: proc(start: u64, method: Loading_Method, before: int) -> Response,
) -> Byte_Source {
	return byte_source_make(
		file_source_of(Scripted{loads = loads, answer = answer}, &scripted_vtable),
		"https://video",
	)
}

// A range that is shorter or longer than the resource's size leaves for it, or
// that tells of another size than the ranges before, isn't the video's.
@(test)
port__video__bytes__a_range_must_have_the_length_its_size_leaves :: proc(t: ^testing.T) {
	testkit.begin(t)
	loads := 0
	cut_short := scripted_source(&loads, proc(_: u64, _: Loading_Method, _: int) -> Response {
		response := response_ok(mln_wire.shared_bytes_create(filled(0, 50)))
		response.total_size = 100
		return response
	})
	defer byte_source_destroy(&cut_short)
	buf: [1]u8
	count, err := byte_source_read_at(&cut_short, 0, buf[:])
	expect_error(t, .Invalid_Data, count, err)
	testing.expect_value(t, (err.? or_else {}).message, "inconsistent video range length")

	resized := scripted_source(&loads, proc(start: u64, _: Loading_Method, _: int) -> Response {
		response := full_chunk(0)
		response.total_size = 3 * CHUNK_SIZE if start == 0 else 4 * CHUNK_SIZE
		return response
	})
	defer byte_source_destroy(&resized)
	expect_read(t, 1, byte_source_read_at(&resized, 0, buf[:]))
	expect_error(t, .Invalid_Data, byte_source_read_at(&resized, CHUNK_SIZE, buf[:]))
	expect_size(t, 3 * CHUNK_SIZE, byte_source_size(&resized))
}

// Only a network that can't be reached makes the first read select the cache,
// and only a cached range that needs no revalidation is used.
@(test)
port__video__bytes__the_cache_serves_only_what_it_may :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf: [1]u8
	loads := 0
	missing := scripted_source(&loads, proc(_: u64, method: Loading_Method, _: int) -> Response {
		return response_not_found("missing") if method == .Network_Only else full_chunk(1)
	})
	defer byte_source_destroy(&missing)
	expect_error(t, .Not_Found, byte_source_read_at(&missing, 0, buf[:]))
	testing.expect_value(t, loads, 1)

	stale := scripted_source(&loads, proc(_: u64, method: Loading_Method, _: int) -> Response {
		if method == .Network_Only {
			return response_error(resource_error_make(.Connection, "offline"))
		}
		response := full_chunk(1)
		response.caching = {
			expires         = Timestamp(0),
			must_revalidate = true,
		}
		return response
	})
	defer byte_source_destroy(&stale)
	count, err := byte_source_read_at(&stale, 0, buf[:])
	expect_error(t, .Other, count, err)
	testing.expect_value(t, (err.? or_else {}).message, "the cached video range requires revalidation")
}

// A source without a length ends at its first short range: an empty first one,
// or, for a video that ends with a chunk, the empty range that a scan for the
// size reads past it. An empty range isn't kept.
@(test)
port__video__bytes__a_short_range_ends_a_source_without_a_length :: proc(t: ^testing.T) {
	testkit.begin(t)
	loads := 0
	empty := scripted_source(&loads, proc(_: u64, _: Loading_Method, _: int) -> Response {
		return response_ok(mln_wire.shared_bytes_create(filled(0, 0)))
	})
	defer byte_source_destroy(&empty)
	expect_size(t, 0, byte_source_size(&empty))

	loads = 0
	one_chunk := scripted_source(&loads, proc(start: u64, _: Loading_Method, _: int) -> Response {
		return full_chunk(1) if start == 0 else response_ok(mln_wire.shared_bytes_create(filled(0, 0)))
	})
	defer byte_source_destroy(&one_chunk)
	buf: [1]u8
	expect_read(t, 1, byte_source_read_at(&one_chunk, 0, buf[:]))
	expect_read(t, 0, byte_source_read_at(&one_chunk, CHUNK_SIZE, buf[:]))
	expect_read(t, 0, byte_source_read_at(&one_chunk, CHUNK_SIZE, buf[:]))
	testing.expect_value(t, loads, 3)
	expect_size(t, nil, byte_source_size(&one_chunk))
	// It gives up after ten chunks, where a scan that sees no end would go on.
	left := 10
	is_cancelled :: proc(left: ^int) -> bool {
		left^ -= 1
		return left^ < 0
	}
	expect_size(t, CHUNK_SIZE, byte_source_resolve_size(&one_chunk, is_cancelled, &left))
	expect_size(t, CHUNK_SIZE, byte_source_size(&one_chunk))
}
