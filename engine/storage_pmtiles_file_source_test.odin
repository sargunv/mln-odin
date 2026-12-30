#+test
#+private file
package mln_engine

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import "mln:support"
import "mln:support/testkit"
import pmtiles "mln:third_party/pmtiles"
import mln_wire "mln:wire"

// Holds the archive's reads until the test answers them.
Held :: distinct ^Stub_File_Source // Strong.

held_destroy :: proc(self: ^Held) {
	support.arc_release(self^)
	self^ = nil
}

// A read that waits.
Held_Waiting_Result :: struct {
	range:  [2]u64,
	method: Loading_Method,
}

// The reads waiting, as their ranges and loading methods. In temp memory.
held_waiting :: proc(self: ^Held) -> []Held_Waiting_Result {
	resources := stub_file_source_held((^Stub_File_Source)(self^))
	defer stub_file_source_resources_destroy(&resources)
	waiting := make([]Held_Waiting_Result, len(resources), context.temp_allocator)
	for res, i in resources {
		range, ok := res.data_range.?
		assert(ok, "a read of the archive has a range")
		waiting[i] = {range, res.loading_method}
	}
	return waiting
}

// Answers the reads waiting from the archive, or with `error`.
held_answer :: proc(self: ^Held, error: Maybe(Reason)) {
	taken := stub_file_source_take_held((^Stub_File_Source)(self^))
	defer delete(taken, context.allocator)
	for &request in taken {
		defer stub_file_source_take_held_result_destroy(&request)
		response: Response
		if reason, ok := error.?; ok {
			response = response_error(resource_error_make(reason, "down"))
		} else {
			bytes_, err := read_file(path(), request.resource.data_range)
			assert(err == nil, "read the archive")
			response = response_ok(mln_wire.shared_bytes_create(bytes_))
		}
		responder_send(&request.responder, response)
	}
}

// In temp memory.
path :: proc() -> string {
	return fixture("storage/pmtiles/geography-class-png.pmtiles")
}

// In temp memory.
archive_url :: proc() -> string {
	return fmt.tprintf("%s%s%s", PMTILES_PROTOCOL, FILE_PROTOCOL, path())
}

// Always behind an Arc.
Answers :: ^Shared_Answers

Shared_Answers :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	responses: [dynamic]Response, // guarded by mutex. Owned.
}

answers_make :: proc() -> Answers {
	return support.arc_create(Shared_Answers{responses = make([dynamic]Response)}, proc(self: ^Shared_Answers) {
		support.destroy_list(&self.responses, response_destroy)
	})
}

// How many answers came.
answers_len :: proc(answers: Answers) -> int {
	sync.mutex_lock(&answers.mutex)
	defer sync.mutex_unlock(&answers.mutex)
	return len(answers.responses)
}

// Runs `resource` synchronously on the current thread so held sub-requests
// can be inspected deterministically. Takes ownership of `resource`; the
// caller frees the request, and releases the answers.
start_sync :: proc(source: ^PM_Tiles_File_Source, resource: Resource) -> (request: Request, answers: Answers) {
	answers = answers_make()
	saved := support.arc_clone(answers)
	responder: Responder
	request, responder = request_make(support.closure_create(saved, proc(env: rawptr, response: Response) {
			saved := (^Answers)(env)^
			sync.mutex_lock(&saved.mutex)
			defer sync.mutex_unlock(&saved.mutex)
			append(&saved.responses, response)
		}, proc(env: ^Answers) {
			support.arc_release(env^)
		}))
	defer responder_destroy(&responder)
	runner := runner_create(support.arc_clone(source.state), resource, &responder)
	defer support.arc_release(runner)
	runner_start(runner)
	return request, answers
}

request_tile :: proc(
	source: ^PM_Tiles_File_Source,
	x, y: u32,
	method: Loading_Method,
) -> (
	request: Request,
	answers: Answers,
) {
	resource := resource_tile(archive_url(), 1.0, x, y, 1, tile_addressing_from_scheme(.Xyz), .Image, method)
	return start_sync(source, resource)
}

// The caller frees the held reads, and releases the source before them.
source :: proc() -> (held: Held, archive: ^PM_Tiles_File_Source) {
	held = Held(stub_file_source_create(.Manual))
	file_source := file_source_retain(&held.file_source)
	return held, pm_tiles_file_source_create(file_source, storage_tests_pool())
}

// The reason of an answer's error; nil for an answer without one.
expect_reason :: proc(t: ^testing.T, response: ^Response, reason: Reason, loc := #caller_location) {
	error := response_error_ref(response)
	if testing.expect(t, error != nil, "no error", loc = loc) {
		testing.expect_value(t, error.reason, reason, loc)
	}
}

// A tile reads the header and the root directory in one read of the
// archive's first 16 KiB, then its own range.
@(test)
storage__pmtiles_file_source__tests__a_tile_reads_the_header_and_root_directory_at_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	held, archive := source()
	defer held_destroy(&held)
	defer support.arc_release(archive)
	request, answers := request_tile(archive, 0, 0, .All)
	defer support.arc_release(answers)
	defer request_destroy(&request)
	testing.expect(t, slice.equal(held_waiting(&held), []Held_Waiting_Result{{{0, 16_383}, .All}}))
	held_answer(&held, nil)
	tile := held_waiting(&held)
	testing.expectf(t, len(tile) == 1 && tile[0].range[0] > 16_383, "the tile's range, not a directory: %v", tile)
	held_answer(&held, nil)
	sync.mutex_lock(&answers.mutex)
	defer sync.mutex_unlock(&answers.mutex)
	if testing.expect(t, len(answers.responses) > 0) {
		testing.expect(t, response_data(&answers.responses[0]) != nil)
	}
}

// A cache-only request reads only the cache, at every step, and a miss
// there answers as a cache miss (`Reason.Not_Found`).
@(test)
storage__pmtiles_file_source__tests__a_cache_only_request_reads_only_the_cache :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		held, archive := source()
		defer held_destroy(&held)
		defer support.arc_release(archive)
		request, answers := request_tile(archive, 0, 0, .Cache_Only)
		defer support.arc_release(answers)
		defer request_destroy(&request)
		testing.expect(t, slice.equal(held_waiting(&held), []Held_Waiting_Result{{{0, 16_383}, .Cache_Only}}))
		held_answer(&held, nil)
		tile := held_waiting(&held)
		testing.expectf(t, len(tile) == 1 && tile[0].range[0] > 16_383 && tile[0].method == .Cache_Only, "%v", tile)
		held_answer(&held, .Not_Found)
		sync.mutex_lock(&answers.mutex)
		defer sync.mutex_unlock(&answers.mutex)
		if testing.expect(t, len(answers.responses) > 0) {
			expect_reason(t, &answers.responses[0], .Not_Found)
		}
	}

	held, archive := source()
	defer held_destroy(&held)
	defer support.arc_release(archive)
	request, answers := request_tile(archive, 0, 0, .Cache_Only)
	defer support.arc_release(answers)
	defer request_destroy(&request)
	resource, responder, ok := stub_file_source_take_newest((^Stub_File_Source)(held))
	defer resource_destroy(&resource)
	defer responder_destroy(&responder)
	testing.expect(t, ok)
	responder_send(&responder, response_no_content())
	sync.mutex_lock(&answers.mutex)
	defer sync.mutex_unlock(&answers.mutex)
	if testing.expect(t, len(answers.responses) > 0) {
		expect_reason(t, &answers.responses[0], .Not_Found)
	}
}

// The archive's bytes, in temp memory.
read_archive :: proc(t: ^testing.T) -> []u8 {
	archive, err := os.read_entire_file(path(), context.temp_allocator)
	testing.expectf(t, err == nil, "read %s: %s", path(), os.error_string(err))
	return archive
}

// A directory stored again keeps its one place in the order, and the
// directory used most recently stays when capacity is exceeded.
@(test)
storage__pmtiles_file_source__tests__a_directory_goes_once_the_cache_has_used_the_others_since :: proc(t: ^testing.T) {
	testkit.begin(t)
	held, archive_source := source()
	defer held_destroy(&held)
	defer support.arc_release(archive_source)
	archive := read_archive(t)
	if !testing.expect(t, len(archive) > int(PMTILES_HEADER_LENGTH)) {
		return
	}
	header, header_err := deserialize_header(archive[:PMTILES_HEADER_LENGTH])
	testing.expect_value(t, header_err, nil)
	offset, length := int(header.root_offset), int(header.root_length)
	if !testing.expect(t, offset + length <= len(archive)) {
		return
	}
	root := slice.clone_to_dynamic(archive[offset:][:length])
	defer delete(root)
	if header.internal_compression == .Gzip {
		decompressed, err := decompress(root[:])
		testing.expect_value(t, err, nil)
		delete(root)
		root = decompressed
	}

	// The caller releases the directory.
	store :: proc(t: ^testing.T, source: ^PM_Tiles_File_Source, root: []u8, at: u64) -> ^pmtiles.Shared_Directory {
		directory, err := state_store_directory(source.state, "archive", at, 1, slice.clone_to_dynamic(root))
		testing.expect_value(t, err, nil)
		return directory
	}
	// Whether the cache has the directory at `at`, which it uses.
	has :: proc(source: ^PM_Tiles_File_Source, at: u64) -> bool {
		return lru_get(&source.state.directory_cache, Directory_Key{url = "archive", offset = at, length = 1}) != nil
	}

	first := store(t, archive_source, root[:], 0)
	defer support.arc_release(first)
	again := store(t, archive_source, root[:], 0)
	defer support.arc_release(again)
	testing.expect(t, first == again, "stored again, it's the one held")
	support.arc_release(store(t, archive_source, root[:], 1))
	for at in u64(2) ..< u64(DIRECTORY_CACHE_CAPACITY) {
		support.arc_release(store(t, archive_source, root[:], at))
	}
	{
		sync.mutex_lock(&archive_source.state.directory_cache_mutex)
		defer sync.mutex_unlock(&archive_source.state.directory_cache_mutex)
		testing.expect(t, has(archive_source, 0), "stored twice, listed once")
	}
	support.arc_release(store(t, archive_source, root[:], u64(DIRECTORY_CACHE_CAPACITY)))
	sync.mutex_lock(&archive_source.state.directory_cache_mutex)
	defer sync.mutex_unlock(&archive_source.state.directory_cache_mutex)
	testing.expect(t, !has(archive_source, 1), "the least recently used went")
	testing.expect(t, has(archive_source, 0), "used since, it stays")
}

// A tile request forwards its caching validators, update interval, and
// priority to the archive's byte-range request, and forwards full caching
// metadata and 304 responses back to the caller.
@(test)
storage__pmtiles_file_source__tests__a_tile_forwards_caching_validators_and_not_modified :: proc(t: ^testing.T) {
	testkit.begin(t)
	held, archive := source()
	defer held_destroy(&held)
	defer support.arc_release(archive)
	prior_caching := Caching {
		expires         = Timestamp(2000),
		must_revalidate = true,
	}
	prior_modified := Maybe(Timestamp)(Timestamp(1000))
	resource := resource_tile(archive_url(), 1.0, 0, 0, 1, tile_addressing_from_scheme(.Xyz), .Image, .Network_Only)
	resource.prior = Prior {
		modified  = prior_modified,
		etag      = strings.clone("\"v1\""),
		caching   = prior_caching,
		withheld  = nil,
		allocator = context.allocator,
	}
	resource.minimum_update_interval = 60 * time.Second
	resource.priority = .Low

	request, answers := start_sync(archive, resource)
	defer support.arc_release(answers)
	defer request_destroy(&request)
	// Header + root directory read first (does not carry tile validators).
	held_answer(&held, nil)

	tile_resource, tile_responder, ok := stub_file_source_take_newest((^Stub_File_Source)(held))
	defer resource_destroy(&tile_resource)
	defer responder_destroy(&tile_responder)
	if !testing.expect(t, ok) {
		return
	}
	prior, has_prior := tile_resource.prior.?
	testing.expect(t, has_prior, "tile range request carries prior")
	testing.expect_value(t, prior.caching, prior_caching)
	testing.expect_value(t, prior.modified, prior_modified)
	testing.expect_value(t, prior.etag, Maybe(string)("\"v1\""))
	testing.expect_value(t, tile_resource.minimum_update_interval, 60 * time.Second)
	testing.expect_value(t, tile_resource.priority, Resource_Priority.Low)

	renewed := Caching {
		expires         = Timestamp(3000),
		must_revalidate = true,
	}
	not_modified := response_not_modified()
	not_modified.caching = renewed
	not_modified.etag = strings.clone("\"v1\"")
	responder_send(&tile_responder, not_modified)

	sync.mutex_lock(&answers.mutex)
	defer sync.mutex_unlock(&answers.mutex)
	if testing.expect_value(t, len(answers.responses), 1) {
		answer := &answers.responses[0]
		testing.expect(t, response_is_not_modified(answer))
		testing.expect_value(t, answer.caching, renewed)
		testing.expect_value(t, answer.etag, Maybe(string)("\"v1\""))
	}
}

// Dropping the caller's request cancels any in-flight sub-request.
@(test)
storage__pmtiles_file_source__tests__cancelling_request_drops_in_flight_sub_request :: proc(t: ^testing.T) {
	testkit.begin(t)
	held, archive := source()
	defer held_destroy(&held)
	defer support.arc_release(archive)
	request, answers := request_tile(archive, 0, 0, .All)
	defer support.arc_release(answers)
	testing.expect_value(t, len(held_waiting(&held)), 1)
	request_destroy(&request)
	held_answer(&held, nil)
	testing.expect_value(t, answers_len(answers), 0)
	testing.expect_value(t, len(held_waiting(&held)), 0)
}

// A transient error on the header read reports the error to the caller
// without cancelling the upstream request, so a later retry completes the
// tile load.
@(test)
storage__pmtiles_file_source__tests__transient_header_error_preserves_upstream_retry :: proc(t: ^testing.T) {
	testkit.begin(t)
	held, archive := source()
	defer held_destroy(&held)
	defer support.arc_release(archive)
	request, answers := request_tile(archive, 0, 0, .All)
	defer support.arc_release(answers)
	defer request_destroy(&request)
	sub, responder, ok := stub_file_source_take_newest((^Stub_File_Source)(held))
	defer resource_destroy(&sub)
	defer responder_destroy(&responder)
	testing.expect(t, ok)
	responder_send(&responder, response_error(resource_error_make(.Connection, "offline")))
	testing.expect(t, !responder_is_cancelled(&responder))
	testing.expect_value(t, answers_len(answers), 1)
	{
		sync.mutex_lock(&answers.mutex)
		defer sync.mutex_unlock(&answers.mutex)
		if testing.expect(t, len(answers.responses) > 0) {
			expect_reason(t, &answers.responses[0], .Connection)
		}
	}

	archive_bytes := read_archive(t)
	range, ranged := sub.data_range.?
	testing.expect(t, ranged)
	start, end := int(range[0]), int(range[1])
	bytes_ := slice.clone_to_dynamic(archive_bytes[start:min(end, len(archive_bytes) - 1) + 1])
	responder_send(&responder, response_ok(mln_wire.shared_bytes_create(bytes_)))
	// Tile range request now follows on the same runner.
	held_answer(&held, nil)
	sync.mutex_lock(&answers.mutex)
	defer sync.mutex_unlock(&answers.mutex)
	if testing.expect_value(t, len(answers.responses), 2) {
		testing.expect(t, response_data(&answers.responses[1]) != nil)
	}
}

// An archive of a header, a root directory of `root`, a leaf directory of
// `leaf`, `metadata` and `tiles`, uncompressed and in that order, whose header
// `change` changes last. In temp memory.
Built_Archive :: struct {
	bytes:  []u8,
	header: pmtiles.Header,
}

build_archive :: proc(
	root, leaf: []pmtiles.Dir_Entry,
	metadata, tiles: string,
	change: proc(header: ^pmtiles.Header) = nil,
) -> Built_Archive {
	varint :: proc(b: ^[dynamic]u8, value: u64) {
		rest := value
		for rest >= 0x80 {
			append(b, u8(rest & 0x7f) | 0x80)
			rest >>= 7
		}
		append(b, u8(rest))
	}
	directory :: proc(entries: []pmtiles.Dir_Entry) -> []u8 {
		b := make([dynamic]u8, context.temp_allocator)
		varint(&b, u64(len(entries)))
		last: u64
		for entry in entries {
			varint(&b, entry.tile_id - last)
			last = entry.tile_id
		}
		for entry in entries {
			varint(&b, u64(entry.run_length))
		}
		for entry in entries {
			varint(&b, u64(entry.length))
		}
		for entry in entries {
			varint(&b, entry.offset + 1)
		}
		return b[:]
	}
	root_bytes, leaf_bytes := directory(root), directory(leaf)
	header := pmtiles.Header {
		version              = 3,
		root_offset          = PMTILES_HEADER_LENGTH,
		root_length          = u64(len(root_bytes)),
		leaf_length          = u64(len(leaf_bytes)),
		metadata_length      = u64(len(metadata)),
		data_length          = u64(len(tiles)),
		internal_compression = .None,
		tile_compression     = .None,
		tile_type            = .Mlt,
		min_zoom             = 0,
		max_zoom             = 1,
		min_longitude        = -180.0,
		min_latitude         = -85.0,
		max_longitude        = 180.0,
		max_latitude         = 85.0,
		center_zoom          = 1,
		center_longitude     = 0.5,
		center_latitude      = 2.0,
	}
	header.leaf_offset = header.root_offset + header.root_length
	header.metadata_offset = header.leaf_offset + header.leaf_length
	header.data_offset = header.metadata_offset + header.metadata_length
	if change != nil {
		change(&header)
	}

	number :: proc(b: ^[dynamic]u8, value: $T) {
		rest := u64(value)
		for _ in 0 ..< size_of(T) {
			append(b, u8(rest & 0xff))
			rest >>= 8
		}
	}
	degrees :: proc(b: ^[dynamic]u8, value: f64) {
		number(b, u32(support.saturating_cast(i32, value * 10_000_000)))
	}
	b := make([dynamic]u8, context.temp_allocator)
	append(&b, "PMTiles")
	append(&b, header.version)
	for value in ([]u64{header.root_offset, header.root_length, header.metadata_offset, header.metadata_length, header.leaf_offset, header.leaf_length, header.data_offset, header.data_length, 0, 0, 0}) {
		number(&b, value)
	}
	append(&b, 1, u8(header.internal_compression), u8(header.tile_compression), u8(header.tile_type))
	append(&b, header.min_zoom, header.max_zoom)
	degrees(&b, header.min_longitude)
	degrees(&b, header.min_latitude)
	degrees(&b, header.max_longitude)
	degrees(&b, header.max_latitude)
	append(&b, header.center_zoom)
	degrees(&b, header.center_longitude)
	degrees(&b, header.center_latitude)
	assert(len(b) == int(PMTILES_HEADER_LENGTH))
	append(&b, ..root_bytes)
	append(&b, ..leaf_bytes)
	append(&b, metadata)
	append(&b, tiles)
	return {b[:], header}
}

// Answers the reads waiting from `archive`, once after another until none
// waits, and returns them, in temp memory.
held_serve :: proc(self: ^Held, archive: []u8) -> []Held_Waiting_Result {
	served := make([dynamic]Held_Waiting_Result, context.temp_allocator)
	for {
		waiting := held_waiting(self)
		if len(waiting) == 0 {
			return served[:]
		}
		append(&served, ..waiting)
		taken := stub_file_source_take_held((^Stub_File_Source)(self^))
		defer delete(taken, context.allocator)
		for &request in taken {
			defer stub_file_source_take_held_result_destroy(&request)
			range := request.resource.data_range.?
			start := min(range[0], u64(len(archive)))
			end := min(range[1], u64(len(archive)) - 1) + 1
			part := slice.clone_to_dynamic(archive[start:max(start, end)])
			responder_send(&request.responder, response_ok(mln_wire.shared_bytes_create(part)))
		}
	}
}

// The one answer to `resource`, which this takes, of `archive`, whose file is
// `file`, and the reads it took, in temp memory. The caller owns the answer.
answer_from :: proc(
	t: ^testing.T,
	held: ^Held,
	source: ^PM_Tiles_File_Source,
	file: []u8,
	resource: Resource,
	loc := #caller_location,
) -> (
	got: Response,
	served: []Held_Waiting_Result,
) {
	request, answers := start_sync(source, resource)
	defer support.arc_release(answers)
	defer request_destroy(&request)
	served = held_serve(held, file)
	sync.mutex_lock(&answers.mutex)
	defer sync.mutex_unlock(&answers.mutex)
	if testing.expect_value(t, len(answers.responses), 1, loc) {
		got = pop(&answers.responses)
	}
	return got, served
}

// The tile `z/x/y` of the archive `pmtiles://file:///a`.
synthetic_tile :: proc(z: u8, x, y: u32) -> Resource {
	return resource_tile("pmtiles://file:///a", 1.0, x, y, z, tile_addressing_from_scheme(.Xyz), .Image, .All)
}

// A tile behind a leaf directory reads the header with the root directory, the
// leaf directory, then exactly its own bytes; the next tile reads only its own.
// A tile that no directory lists, or outside the header's zooms, is absent.
@(test)
port__storage__pmtiles_file_source__a_tile_is_found_through_a_leaf_directory :: proc(t: ^testing.T) {
	testkit.begin(t)
	held, source_ := source()
	defer held_destroy(&held)
	defer support.arc_release(source_)
	leaf := []pmtiles.Dir_Entry {
		{tile_id = 0, offset = 0, length = 5, run_length = 1},
		{tile_id = 1, offset = 5, length = 3, run_length = 1},
		{tile_id = 5, offset = 8, length = 2, run_length = 1},
	}
	// The leaf directory's length, from an archive whose root doesn't name it.
	leaf_length := u32(build_archive({}, leaf, "", "").header.leaf_length)
	root := []pmtiles.Dir_Entry{{tile_id = 0, offset = 0, length = leaf_length, run_length = 0}}
	archive := build_archive(root, leaf, "", "worldNW.z2")
	leaf_at, data_at := archive.header.leaf_offset, archive.header.data_offset

	resource := synthetic_tile(1, 0, 0)
	resource.loading_method = .Network_Only
	resource.usage, resource.storage_policy = .Offline, .Volatile
	order := request_order_clone(&resource.order)
	defer request_order_destroy(&order)
	{
		// Each read is for the same usage and by the same storage policy, and the
		// tile's own stands where its requester's does.
		probe, probe_answers := start_sync(source_, resource_clone(&resource))
		defer support.arc_release(probe_answers)
		defer request_destroy(&probe)
		for step in 0 ..< 3 {
			sub, responder, ok := stub_file_source_take_newest((^Stub_File_Source)(held))
			defer resource_destroy(&sub)
			defer responder_destroy(&responder)
			if !testing.expect(t, ok) {
				break
			}
			testing.expect_value(t, sub.usage, Usage.Offline)
			testing.expect_value(t, sub.storage_policy, Storage_Policy.Volatile)
			testing.expect_value(t, sub.order == order, step == 2)
			range := sub.data_range.?
			part := archive.bytes[range[0]:min(range[1] + 1, u64(len(archive.bytes)))]
			responder_send(&responder, response_ok(mln_wire.shared_bytes_create(slice.clone_to_dynamic(part))))
		}
	}
	// A source that has read nothing yet.
	support.arc_release(source_)
	source_ = pm_tiles_file_source_create(file_source_retain(&held.file_source), storage_tests_pool())
	first, served := answer_from(t, &held, source_, archive.bytes, resource)
	defer response_destroy(&first)
	testing.expect_value(t, len(served), 3)
	if len(served) == 3 {
		testing.expect_value(t, served[0], Held_Waiting_Result{{0, 16_383}, .All})
		testing.expect_value(t, served[1], Held_Waiting_Result{{leaf_at, leaf_at + u64(leaf_length) - 1}, .All})
		testing.expect_value(t, served[2], Held_Waiting_Result{{data_at + 5, data_at + 7}, .Network_Only})
	}
	if data := response_data(&first); testing.expect(t, data != nil) {
		testing.expect_value(t, string(data.bytes[:]), "NW.")
	}

	second, second_served := answer_from(t, &held, source_, archive.bytes, synthetic_tile(0, 0, 0))
	defer response_destroy(&second)
	testing.expect(t, slice.equal(second_served, []Held_Waiting_Result{{{data_at, data_at + 4}, .All}}))
	if data := response_data(&second); testing.expect(t, data != nil) {
		testing.expect_value(t, string(data.bytes[:]), "world")
	}

	// Not in the leaf directory, and past the header's last zoom.
	for id in ([][3]u32{{1, 1, 1}, {2, 0, 0}}) {
		absent, absent_served := answer_from(t, &held, source_, archive.bytes, synthetic_tile(u8(id[0]), id[1], id[2]))
		defer response_destroy(&absent)
		testing.expectf(t, response_is_absent_tile(&absent), "%v: %v", id, absent)
		testing.expectf(t, len(absent_served) == 0, "%v: %v", id, absent_served)
	}

	// Nor before its first.
	support.arc_release(source_)
	source_ = pm_tiles_file_source_create(file_source_retain(&held.file_source), storage_tests_pool())
	from_one := build_archive(root, leaf, "", "worldNW.z2", proc(header: ^pmtiles.Header) {header.min_zoom = 1})
	absent, header_served := answer_from(t, &held, source_, from_one.bytes, synthetic_tile(0, 0, 0))
	defer response_destroy(&absent)
	testing.expect(t, response_is_absent_tile(&absent) && len(header_served) == 1)
}

// An archive without a tile URL answers with the header's members and its
// metadata's others.
@(test)
port__storage__pmtiles_file_source__the_headers_members_win_over_the_metadatas :: proc(t: ^testing.T) {
	testkit.begin(t)
	held, source_ := source()
	defer held_destroy(&held)
	defer support.arc_release(source_)
	archive := build_archive({}, {}, `{"minzoom": 9, "tiles": ["x"], "name": "n", "encoding": "mvt"}`, "")
	expected ::
		`{"tilejson":"3.0.0","scheme":"xyz","tiles":["pmtiles://file:///a"],"minzoom":0,"maxzoom":1,` +
		`"bounds":[-180.0,-85.0,180.0,85.0],"center":[0.5,2.0,1],"encoding":"mlt","name":"n"}`
	at, length := archive.header.metadata_offset, archive.header.metadata_length
	for reads in 0 ..< 2 {
		resource := resource_make(.Source, "pmtiles://file:///a")
		got, served := answer_from(t, &held, source_, archive.bytes, resource)
		defer response_destroy(&got)
		if data := response_data(&got); testing.expectf(t, data != nil, "%v", got) {
			testing.expect_value(t, string(data.bytes[:]), expected)
		}
		// The second answer is the one kept.
		if reads == 0 {
			testing.expect(
				t,
				slice.equal(served, []Held_Waiting_Result{{{0, 16_383}, .All}, {{at, at + length - 1}, .All}}),
			)
		} else {
			testing.expect_value(t, len(served), 0)
		}
	}
}

// What a broken archive answers with, by the step that finds it.
@(test)
port__storage__pmtiles_file_source__a_broken_archive_says_what_is_wrong :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		tile:     bool,
		x:        u32, // of the zoom 1 tile
		metadata: string,
		change:   proc(header: ^pmtiles.Header),
		message:  string,
	}
	cases := []Case {
		{tile = true, x = 2, message = "Invalid tile: tile x/y outside zoom level bounds"},
		{
			tile = true,
			change = proc(header: ^pmtiles.Header) {header.root_length = 0},
			message = "Invalid PMTiles directory range: 0 bytes at 127",
		},
		{
			tile = true,
			change = proc(header: ^pmtiles.Header) {header.root_length = u64(max(u32)) + 1},
			message = "Error fetching PMTiles tile: root directory too long",
		},
		{tile = true, message = "Error fetching PMTiles tile address: Maximum directory depth exceeded"},
		{
			tile = true,
			x = 1,
			change = proc(header: ^pmtiles.Header) {header.data_offset = max(u64) - 1},
			message = "Error fetching PMTiles tile address: entry offset overflows",
		},
		{
			tile = true,
			x = 1,
			change = proc(header: ^pmtiles.Header) {header.data_offset = max(u64) - 2},
			message = "Error fetching PMTiles tile: range overflows",
		},
		{
			change = proc(header: ^pmtiles.Header) {header.metadata_offset, header.metadata_length = max(u64), 2},
			message = "PMTiles metadata range overflows",
		},
		{metadata = "[]", message = "Error parsing PMTiles metadata: not a JSON object"},
		{
			metadata = "{\"a\xff",
			message = "Error parsing PMTiles metadata: invalid utf-8 sequence of 1 bytes from index 3",
		},
		{metadata = "{", message = "Error parsing PMTiles metadata: EOF while parsing an object at line 1 column 1"},
		{
			change = proc(header: ^pmtiles.Header) {header.internal_compression = .Brotli},
			message = "Error parsing PMTiles header: Compression method not supported",
		},
		{
			change = proc(header: ^pmtiles.Header) {header.tile_compression = .Zstd},
			message = "Error parsing PMTiles header: Compression method not supported",
		},
		{
			change = proc(header: ^pmtiles.Header) {header.version = 2},
			message = "Error parsing PMTiles header: PMTiles version must be 3",
		},
	}
	// The leaf directory names itself for the first tile, and a tile past the
	// end of its section for the other.
	entries :: proc(length: u32) -> [2]pmtiles.Dir_Entry {
		return {
			{tile_id = 0, offset = 0, length = length, run_length = 0},
			{tile_id = 4, offset = 2, length = 2, run_length = 1},
		}
	}
	self := entries(1)
	self = entries(u32(build_archive({}, self[:], "", "").header.leaf_length))
	for c_ in cases {
		held, source_ := source()
		defer held_destroy(&held)
		defer support.arc_release(source_)
		archive := build_archive(self[:1], self[:], c_.metadata, "", c_.change)
		resource := synthetic_tile(1, c_.x, 0) if c_.tile else resource_make(.Source, "pmtiles://file:///a")
		got, _ := answer_from(t, &held, source_, archive.bytes, resource)
		defer response_destroy(&got)
		error := response_error_ref(&got)
		if testing.expectf(t, error != nil, "%s: %v", c_.message, got) {
			testing.expect_value(t, error.reason, Reason.Other)
			testing.expect_value(t, error.message, c_.message)
		}
	}
}

// What the source says of a read that gives it nothing to read.
@(test)
port__storage__pmtiles_file_source__a_failed_read_says_which :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		url:      string,
		method:   Loading_Method,
		// How many reads the archive answers first.
		answered: int,
		// The read's error; nil: a response without data.
		reason:   Maybe(Reason),
		text:     string,
		expected: Reason,
		message:  string,
		// Whether the read stays open for the source's retry.
		open:     bool,
	}
	metadata := `{"name": "n"}`
	archive := build_archive({}, {}, metadata, "")
	at := archive.header.metadata_offset
	no_data := fmt.tprintf("PMTiles metadata response has no data (range=%d-%d)", at, at + u64(len(metadata)) - 1)
	A :: "pmtiles://file:///a"
	cases := []Case {
		{A, .All, 0, .Not_Found, "", .Not_Found, "Error fetching PMTiles header: path not found: /a", false},
		{
			"pmtiles://http://b/a",
			.All,
			0,
			.Not_Found,
			"",
			.Not_Found,
			"Error fetching PMTiles header: url not found: http://b/a",
			false,
		},
		{A, .All, 0, .Server, "", .Server, "Error fetching PMTiles header: ", true},
		{A, .All, 0, .Not_Found, "gone", .Not_Found, "Error fetching PMTiles header: gone", false},
		{A, .All, 0, nil, "", .Other, "PMTiles header response has no data", false},
		{A, .All, 1, .Connection, "down", .Connection, "Error fetching PMTiles metadata: down", true},
		{A, .Cache_Only, 1, .Connection, "down", .Not_Found, "PMTiles archive data not in the cache", false},
		{A, .All, 1, nil, "", .Other, no_data, false},
	}
	for c_ in cases {
		held, source_ := source()
		defer held_destroy(&held)
		defer support.arc_release(source_)
		resource := resource_make(.Source, c_.url)
		resource.loading_method = c_.method
		request, answers := start_sync(source_, resource)
		defer support.arc_release(answers)
		defer request_destroy(&request)
		for read in 0 ..= c_.answered {
			sub, responder, ok := stub_file_source_take_newest((^Stub_File_Source)(held))
			defer resource_destroy(&sub)
			defer responder_destroy(&responder)
			if !testing.expectf(t, ok, "%s: read %d", c_.message, read) {
				break
			}
			if read < c_.answered {
				responder_send(
					&responder,
					response_ok(mln_wire.shared_bytes_create(slice.clone_to_dynamic(archive.bytes))),
				)
			} else if reason, fails := c_.reason.?; fails {
				responder_send(&responder, response_error(resource_error_make(reason, c_.text)))
			} else {
				responder_send(&responder, response_no_content())
			}
			testing.expectf(
				t,
				responder_is_cancelled(&responder) == (read < c_.answered || !c_.open),
				"%s: read %d",
				c_.message,
				read,
			)
		}
		sync.mutex_lock(&answers.mutex)
		defer sync.mutex_unlock(&answers.mutex)
		if testing.expectf(t, len(answers.responses) == 1, "%s", c_.message) {
			error := response_error_ref(&answers.responses[0])
			if testing.expect(t, error != nil) {
				testing.expect_value(t, error.reason, c_.expected)
				testing.expect_value(t, error.message, c_.message)
			}
		}
	}
}

// A tile's bytes that look like gzip are left as they are in an archive whose
// tiles aren't compressed, and inflated in one whose are.
@(test)
port__storage__pmtiles_file_source__only_a_gzip_archives_tiles_are_inflated :: proc(t: ^testing.T) {
	testkit.begin(t)
	// `printf world | gzip -n`.
	GZIP :: "\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\x03\x2b\xcf\x2f\xca\x49\x01\x00\x43\x11\x77\x3a\x05\x00\x00\x00"
	root := []pmtiles.Dir_Entry{{tile_id = 0, offset = 0, length = u32(len(GZIP)), run_length = 1}}
	changes := [2]proc(header: ^pmtiles.Header){nil, proc(header: ^pmtiles.Header) {header.tile_compression = .Gzip}}
	for change, i in changes {
		held, source_ := source()
		defer held_destroy(&held)
		defer support.arc_release(source_)
		archive := build_archive(root, {}, "", GZIP, change)
		got, _ := answer_from(t, &held, source_, archive.bytes, synthetic_tile(0, 0, 0))
		defer response_destroy(&got)
		if data := response_data(&got); testing.expectf(t, data != nil, "%v", got) {
			testing.expect_value(t, string(data.bytes[:]), GZIP if i == 0 else "world")
		}
	}
}
