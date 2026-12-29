package mln_tools_bench

// feature: bench
@(require) import "base:intrinsics"
// feature: bench
@(require) import "base:runtime"
// feature: bench
@(require) import "core:fmt"
// feature: bench
@(require) import "core:os"
// feature: bench
@(require) import "core:slice"
// feature: bench
@(require) import "core:strings"
// feature: bench
@(require) import "core:sync"
// feature: bench
@(require) import "core:time"

import mln_engine "mln:engine"
// feature: bench
@(require) import mln_style "mln:style"
// feature: bench
@(require) import "mln:support"
// feature: bench
@(require) import percent_encoding "mln:third_party/percent_encoding"
// feature: bench
@(require) import pmtiles "mln:third_party/pmtiles"
// feature: bench
@(require) import serde_json "mln:third_party/serde_json"
// feature: bench
@(require) import mln_bench_workload "mln:tools/bench/workload"
// feature: bench
@(require) import common "mln:tools/common"

// A network that only frames advance, under the real online file source:
// a server that answers from the fixtures, links of a round-trip time and
// a bandwidth that the transfers in flight share, and faults drawn from a
// fixed seed, so that each transfer takes the same frames on every run.
//
// The online file source runs as an application's does, its limit on
// transfers in flight, their priorities, cancellation, retries after
// errors and revalidations included, through the engine's
// storage_simulated_network.odin: its transfers come to `Simulator`, and
// its deadlines go by the network's clock, one 60 Hz frame per
// `network_advance`.
//
// A failure crashes, which fails the scenario's process (`Scenario`).

when mln_engine.HAS_CACHE_DATABASE && (ODIN_TEST || mln_engine.FEATURE_BENCH) {
	// The interval of a frame, in nanoseconds: a 60 Hz display's.
	@(private)
	FRAME :: u64(16_666_667)

	// Where the server's resources are.
	@(private = "file")
	ORIGIN :: "https://bench.invalid/"

	// The bytes of a response's status line and headers, which every answer
	// takes on the wire before its body.
	@(private)
	HEADER_BYTES :: u64(300)

	// The seed of the faults: which transfers fail.
	@(private = "file")
	SEED :: u64(0x6d6c_6e2d_6e65_7477)

	// A link between the map and the server, and the faults on it.
	@(private)
	Profile :: struct {
		// From a transfer's start to the first byte of its answer.
		rtt:           time.Duration,
		// Bytes per second, which the transfers receiving share equally;
		// nil takes no time.
		bandwidth:     Maybe(u64),
		// The share of transfers that fail with a connection error after a
		// round trip, in thousandths.
		failures:      u64,
		// The share of transfers that the server answers with a 503, and the
		// share it answers with a 429, in thousandths each. Neither says when
		// to retry: a `Retry-After` in seconds counts from the system's clock,
		// which the network's doesn't follow.
		server_errors: u64,
		// A time, from `network_begin_faults`, from which until another
		// every transfer fails: those in flight at its start fail at once, and
		// those whose answer would come during it fail then.
		outage:        Maybe(Profile_Outage),
	}

	// A time in which the network is down.
	@(private)
	Profile_Outage :: struct {
		from:  time.Duration,
		until: time.Duration,
	}

	@(private, require_results)
	profile_link :: proc "contextless" (rtt_ms: u64, bandwidth: Maybe(u64)) -> Profile {
		return {rtt = time.Duration(rtt_ms) * time.Millisecond, bandwidth = bandwidth}
	}

	// Bytes per second of `mbit` megabits per second, in tenths.
	@(private, require_results)
	mbit :: proc "contextless" (tenths: u64) -> u64 {
		return tenths * 100_000 / 8
	}

	// The profiles below spell out what `profile_link` and `mbit` compute,
	// which `port__support__network__const_asserts` checks.

	// A server on the same machine: no time at all, so that each answer
	// comes the frame after its request.
	@(private)
	LOCAL :: Profile{}
	// A CDN's edge near the user, over a fast link.
	@(private)
	CDN :: Profile {
		rtt       = 50 * time.Millisecond,
		bandwidth = u64(6_250_000),
	}
	// A mobile 4G link, as browsers' throttling presets model one.
	@(private)
	MOBILE_4G :: Profile {
		rtt       = 170 * time.Millisecond,
		bandwidth = u64(1_125_000),
	}
	// A slow mobile link (browsers' "slow 4G" / "fast 3G").
	@(private)
	SLOW :: Profile {
		rtt       = 300 * time.Millisecond,
		bandwidth = u64(200_000),
	}
	// `MOBILE_4G` that drops: 2% of transfers fail, and for 3 seconds,
	// from a second after `network_begin_faults`, every transfer does.
	@(private)
	FLAKY :: Profile {
		rtt       = 170 * time.Millisecond,
		bandwidth = u64(1_125_000),
		failures  = 20,
		outage    = Profile_Outage{1 * time.Second, 4 * time.Second},
	}

	// What went over the network.
	@(private)
	Counts :: struct {
		// Transfers started.
		requests:  u64,
		// Transfers that the map no longer wanted before their answer came.
		cancelled: u64,
		// Bytes received, headers included.
		bytes:     u64,
		// Bytes received of transfers that were cancelled or failed, a 5xx
		// or 429 answer's included.
		wasted:    u64,
		// Transfers of a resource (a URL, and a byte range of it) whose last
		// transfer failed.
		retries:   u64,
		// Transfers of a resource that an earlier transfer brought.
		refetches: u64,
	}

	// Declares the counts in `bench`, since `before`.
	@(private)
	counts_declare :: proc(self: ^Counts, bench: ^Bench, before: Counts) {
		bench_count(bench, "requests", self.requests - before.requests)
		bench_count(bench, "requests_cancelled", self.cancelled - before.cancelled)
		bench_count(bench, "retries", self.retries - before.retries)
		bench_count(bench, "refetches", self.refetches - before.refetches)
		bench_bytes(bench, "bytes_transferred", self.bytes - before.bytes)
		bench_bytes(bench, "bytes_wasted", self.wasted - before.wasted)
	}

	// What answers the network's transfers: the `Server`, or a test's.
	//
	// It is a member of its implementation; let go of it with
	// `network_origin_release`. Crosses threads.
	@(private)
	Network_Origin :: struct {
		owner:  ^support.Arc, // the implementation's header
		vtable: ^Network_Origin_VTable,
	}

	// The methods of `Network_Origin`.
	@(private)
	Network_Origin_VTable :: struct {
		// The answer is the caller's, from `allocator`.
		answer: proc(self: ^Network_Origin, resource: ^mln_engine.Resource, allocator: runtime.Allocator) -> Answer,
	}

	// Releases the implementation. Nil is allowed.
	@(private)
	network_origin_release :: proc(self: ^Network_Origin) {
		if self != nil {
			support.arc_release(self.owner)
		}
	}

	// Returns memory from `allocator`; free it with `answer_destroy`.
	@(private, require_results)
	network_origin_answer :: proc(
		self: ^Network_Origin,
		resource: ^mln_engine.Resource,
		allocator := context.allocator,
	) -> Answer {
		return self.vtable.answer(self, resource, allocator)
	}

	// What the server answers.
	//
	// It holds no allocator: what it owns comes from one, which
	// `answer_destroy` takes.
	@(private)
	Answer :: struct {
		status:  u16,
		headers: [dynamic]Answer_Header, // Owned.
		// Decoded, as an HTTP stack hands it over.
		body:    [dynamic]u8, // Owned.
		// The bytes on the wire, headers included: an archive's tiles as it
		// holds them, compressed.
		wire:    u64,
	}

	// A header's name and value, both owned: an element of
	// `mln_engine.Http_Headers`, which `mln_engine.transfer_respond` takes.
	@(private)
	Answer_Header :: intrinsics.type_elem_type(mln_engine.Http_Headers)

	// Frees the answer's memory, which is from `allocator`.
	@(private)
	answer_destroy :: proc(self: ^Answer, allocator := context.allocator) {
		for header in self.headers {
			delete(header.name, allocator)
			delete(header.value, allocator)
		}
		delete(self.headers)
		delete(self.body)
		self^ = {}
	}

	// Crashes with `what` and the text of `err`, unless it is nil.
	@(private = "file")
	expect_io :: proc(err: os.Error, what: string) {
		if message, failed := common.path_error(what, err).?; failed {
			panic(message)
		}
	}

	// The bytes of a copy of `text`. Returns memory from `allocator`.
	@(private = "file", require_results)
	string_to_dynamic :: proc(text: string, allocator: runtime.Allocator) -> [dynamic]u8 {
		return slice.clone_to_dynamic(transmute([]u8)text, allocator)
	}

	// How a server serves a tile set.
	@(private)
	Serve :: enum {
		// A TileJSON and a URL per tile, `z/x/y`.
		Tiles,
		// The PMTiles archive, whose byte ranges the map reads
		// (`pmtiles://https://...`).
		Archive,
	}

	// A tile set the server serves, from an archive of the snapshot. Free it
	// with `tile_set_destroy`.
	@(private = "file")
	Tile_Set :: struct {
		// The archive's path in the snapshot without its extension, such as
		// `tiles/street`, which the set's URLs start with.
		name:         string, // Owned.
		archive_path: string, // Owned.
		archive:      pmtiles.Pm_Tiles_Reader, // Owned.
		tilejson:     string, // Owned.
		allocator:    runtime.Allocator,
	}

	// The set of the snapshot's archive at `archive`, such as
	// `tiles/street.pmtiles`; crashes for a path without the extension, and an
	// archive that can't be read. Returns memory from `allocator`; free it with
	// `tile_set_destroy`.
	@(private = "file", require_results)
	tile_set_make :: proc(fixtures: ^Fixtures, archive: string, allocator := context.allocator) -> Tile_Set {
		name, ok := support.strip_suffix(archive, ".pmtiles")
		ensure(ok, "a PMTiles archive")
		archive_path := mln_bench_workload.snapshot_path(fixtures, archive, allocator)
		reader, err := pmtiles.pm_tiles_reader_make_with_path(archive_path, allocator)
		expect_archive(archive_path, err)
		header := &reader.header
		template := strings.concatenate({ORIGIN, name, "/{z}/{x}/{y}"}, context.temp_allocator)
		tilejson := serde_json.json_object(
			{"tilejson", "3.0.0"},
			{"scheme", "xyz"},
			{"tiles", serde_json.json_array(template, allocator = context.temp_allocator)},
			{"minzoom", u64(header.min_zoom)},
			{"maxzoom", u64(header.max_zoom)},
			{
				"bounds",
				serde_json.json_array(
					serde_json.value_from_f64(header.min_longitude),
					serde_json.value_from_f64(header.min_latitude),
					serde_json.value_from_f64(header.max_longitude),
					serde_json.value_from_f64(header.max_latitude),
					allocator = context.temp_allocator,
				),
			},
			allocator = context.temp_allocator,
		)
		return {
			name = strings.clone(name, allocator),
			archive_path = archive_path,
			archive = reader,
			tilejson = serde_json.to_string(tilejson, allocator),
			allocator = allocator,
		}
	}

	@(private = "file")
	tile_set_destroy :: proc(self: ^Tile_Set) {
		delete(self.name, self.allocator)
		delete(self.archive_path, self.allocator)
		pmtiles.pm_tiles_reader_destroy(&self.archive)
		delete(self.tilejson, self.allocator)
		self^ = {}
	}

	// The source URL of the set, served as `serve` says. Returns memory from
	// `allocator`.
	@(private = "file", require_results)
	tile_set_url :: proc(self: ^Tile_Set, serve: Serve, allocator := context.allocator) -> string {
		switch serve {
		case .Tiles:
			return strings.concatenate({ORIGIN, self.name, ".json"}, allocator)
		case .Archive:
			return strings.concatenate({"pmtiles://", ORIGIN, self.name, ".pmtiles"}, allocator)
		}
		return ""
	}

	// The bytes `first` to `last` of the archive, as many as it has. Returns
	// memory from `allocator`.
	@(private = "file", require_results)
	tile_set_read_range :: proc(self: ^Tile_Set, first, last: u64, allocator := context.allocator) -> [dynamic]u8 {
		file, open_err := os.open(self.archive_path)
		expect_io(open_err, "the archive opens")
		defer os.close(file)
		start, in_range := support.try_int_cast(i64, first)
		ensure(in_range, "the archive seeks")
		size, size_err := os.file_size(file)
		expect_io(size_err, "the archive reads")
		length := min(last + 1 - first, u64(max(size - start, 0)))
		bytes_ := make([dynamic]u8, int(length), allocator)
		_, read_err := os.read_full_at(file, bytes_[:], start)
		expect_io(read_err, "the archive reads")
		return bytes_
	}

	// The set's TileJSON or tile at `path`, and its size on the wire. Returns
	// memory from `allocator`.
	@(private = "file", require_results)
	tile_set_read :: proc(
		self: ^Tile_Set,
		path: string,
		allocator := context.allocator,
	) -> (
		body: [dynamic]u8,
		wire: u64,
		ok: bool,
	) {
		path_ := support.strip_prefix(path, self.name) or_return
		if path_ == ".json" {
			return string_to_dynamic(self.tilejson, allocator), u64(len(self.tilejson)), true
		}
		rest := support.strip_prefix(path_, "/") or_return
		zxy: [3]u32
		more := true
		for &part in zxy {
			if !more {
				return nil, 0, false
			}
			text: string
			text, rest, more = support.split_once(rest, "/")
			is_number: bool
			part, is_number = support.parse_int(u32, text)
			ensure(is_number, "a tile's z/x/y")
		}
		z := support.try_int_cast(u8, zxy[0]) or_return
		coord, coord_err := pmtiles.tile_coord_make(z, zxy[1], zxy[2])
		ensure(coord_err == nil, "a tile in the world")
		id := pmtiles.tile_id_from_tile_coord(coord)
		maybe_raw, raw_err := pmtiles.pm_tiles_reader_get_tile(&self.archive, id, allocator)
		expect_archive("the archive reads", raw_err)
		raw := maybe_raw.? or_return
		defer delete(raw, allocator)
		maybe_tile, tile_err := pmtiles.pm_tiles_reader_get_tile_decompressed(&self.archive, id, allocator)
		expect_archive("the archive reads", tile_err)
		tile := maybe_tile.? or_return
		return bytes_to_dynamic(tile, allocator), u64(len(raw)), true
	}

	// A server of a style over the fixtures, at `ORIGIN`: the style, the tile
	// sets of its sources as `Serve` says, and the snapshot's sprite and
	// glyphs.
	// Every answer carries an `ETag`, which a revalidation that sends it back
	// gets a 304 for, and a `Cache-Control: max-age` of `SERVER_MAX_AGE`, or an
	// `Expires` long past after `server_set_expired`.
	// Either is a day or more from the system's clock, which times the
	// expiries, so that whether one has passed never depends on when a run
	// started.
	//
	// `&self.network_origin` is the `Network_Origin` of it, which shares the
	// one reference count. What it keeps is from `arc.allocator`. Crosses
	// threads.
	@(private)
	Server :: struct {
		using arc:      support.Arc,
		network_origin: Network_Origin,
		dir:            string, // Owned.
		style:          string, // Owned.
		sets:           [dynamic]Tile_Set, // Owned.
		expired:        bool, // atomic
	}

	// `style`, a style over the snapshot such as
	// `mln_bench_workload.snapshot_style` gives, with every
	// URL the server's: each source of an archive of the snapshot
	// (`pmtiles://asset://...`) served as `serve` says.
	//
	// Returns a strong reference to memory from `allocator`; release it with
	// `support.arc_release`.
	@(private, require_results)
	server_create :: proc(
		fixtures: ^Fixtures,
		style: string,
		serve: Serve,
		allocator := context.allocator,
	) -> ^Server {
		value, parse_err := serde_json.from_str(style, allocator)
		if parse_err != nil {
			fmt.panicf("the style is JSON: %s", serde_json.error_text(parse_err))
		}
		defer serde_json.value_destroy(&value, allocator)
		// Puts `text`, of which it takes ownership, in the place of `value`.
		// Both are from `allocator`.
		replace_string :: proc(value: ^serde_json.Value, text: string, allocator: runtime.Allocator) {
			serde_json.value_destroy(value, allocator)
			value^ = text
		}
		sets := make([dynamic]Tile_Set, allocator)
		sources, ok := &serde_json.value_member(&value, "sources").(serde_json.Object)
		ensure(ok, "a style's sources")
		for &member in sources {
			source := &member.value
			source_url := serde_json.value_as_str(serde_json.value_index(source^, "url")) or_continue
			archive := support.strip_prefix(source_url, "pmtiles://asset://") or_continue
			set := tile_set_make(fixtures, archive, allocator)
			replace_string(serde_json.value_member(source, "url"), tile_set_url(&set, serve, allocator), allocator)
			append(&sets, set)
		}
		for url in ([]string{"sprite", "glyphs"}) {
			local, is_string := serde_json.value_as_str(serde_json.value_index(value, url))
			ensure(is_string, "the style's sprite and glyphs")
			replaced, allocated := strings.replace(local, "asset://", ORIGIN, 1, allocator)
			if !allocated {
				replaced = strings.clone(replaced, allocator)
			}
			replace_string(serde_json.value_member(&value, url), replaced, allocator)
		}
		self := support.arc_create(
			Server {
				dir = strings.clone(fixtures.dir, allocator),
				style = serde_json.to_string(value, allocator),
				sets = sets,
			},
			server_destroy,
			allocator,
		)
		self.network_origin = {
			owner  = &self.arc,
			vtable = &server_vtable,
		}
		return self
	}

	@(private = "file")
	server_destroy :: proc(self: ^Server) {
		delete(self.dir, self.arc.allocator)
		delete(self.style, self.arc.allocator)
		support.destroy_list(&self.sets, tile_set_destroy)
	}

	// How long a client may use what the server answers, in seconds: a
	// week, longer than any scenario runs.
	@(private)
	SERVER_MAX_AGE :: u64(7 * 24 * 3600)

	// The style's URL.
	@(private)
	SERVER_STYLE_URL :: ORIGIN + "style.json"

	// Whether what the server answers from now on has expired already.
	@(private)
	server_set_expired :: proc(self: ^Server, expired: bool) {
		sync.atomic_store_explicit(&self.expired, expired, .Relaxed)
	}

	// The body at `path`, and its size on the wire. Returns memory from
	// `allocator`.
	@(private = "file", require_results)
	server_read :: proc(
		self: ^Server,
		path: string,
		allocator := context.allocator,
	) -> (
		body: [dynamic]u8,
		wire: u64,
		ok: bool,
	) {
		if path == "style.json" {
			return string_to_dynamic(self.style, allocator), u64(len(self.style)), true
		}
		for &set in self.sets {
			if body, wire, ok = tile_set_read(&set, path, allocator); ok {
				return body, wire, true
			}
		}
		decoded, _, is_utf8 := percent_encoding.percent_decode_decode_utf8(
			percent_encoding.percent_decode_str(path),
			context.temp_allocator,
		)
		ensure(is_utf8, "a UTF-8 path")
		data, err := os.read_entire_file(support.path_join(self.dir, decoded, context.temp_allocator), allocator)
		if err != nil {
			return nil, 0, false
		}
		return bytes_to_dynamic(data, allocator), u64(len(data)), true
	}

	@(private = "file", rodata)
	server_vtable := Network_Origin_VTable {
		answer = server_answer,
	}

	// `Network_Origin_VTable.answer` of a `Server`.
	@(private = "file", require_results)
	server_answer :: proc(
		network_origin: ^Network_Origin,
		resource: ^mln_engine.Resource,
		allocator: runtime.Allocator,
	) -> Answer {
		self := container_of(network_origin, Server, "network_origin")
		url := resource.url
		etag := fmt.tprintf("\"%016x\"", fnv({transmute([]u8)url}))
		expiry: Answer_Header
		if sync.atomic_load_explicit(&self.expired, .Relaxed) {
			// The same date in every answer: a server that answers a
			// revalidation with a later one than before, as one counted
			// from the system's clock would once a second had passed, has
			// the online file source take its clock for skewed and the data
			// for fresh.
			expiry = {strings.clone("Expires", allocator), strings.clone("Wed, 01 Jan 2025 00:00:00 GMT", allocator)}
		} else {
			max_age := fmt.aprintf("max-age=%d", SERVER_MAX_AGE, allocator = allocator)
			expiry = {strings.clone("Cache-Control", allocator), max_age}
		}
		headers := make([dynamic]Answer_Header, 0, 2, allocator)
		append(&headers, expiry, Answer_Header{strings.clone("ETag", allocator), strings.clone(etag, allocator)})
		if prior, ok := &resource.prior.?; ok && prior.etag == etag {
			return {status = 304, headers = headers, body = make([dynamic]u8, allocator), wire = HEADER_BYTES}
		}
		path, on_server := support.strip_prefix(url, ORIGIN)
		fmt.ensuref(on_server, "a request off the server: %s", url)
		if archive, ok := support.strip_suffix(path, ".pmtiles"); ok {
			for &set in self.sets {
				if set.name != archive {
					continue
				}
				range, has_range := resource.data_range.?
				ensure(has_range, "a range of the archive")
				body := tile_set_read_range(&set, range[0], range[1], allocator)
				return {status = 206, headers = headers, body = body, wire = HEADER_BYTES + u64(len(body))}
			}
		}
		body, wire, found := server_read(self, path, allocator)
		if !found {
			for header in headers {
				delete(header.name, allocator)
				delete(header.value, allocator)
			}
			clear(&headers)
			return {status = 404, headers = headers, body = make([dynamic]u8, allocator), wire = HEADER_BYTES}
		}
		return {status = 200, headers = headers, body = body, wire = HEADER_BYTES + wire}
	}

	// What names a resource among transfers: its URL, and the byte range of it,
	// as a PMTiles archive's header, directories and tiles are ranges of one URL.
	// Returns memory from `allocator`.
	@(private = "file", require_results)
	key :: proc(resource: ^mln_engine.Resource, allocator := context.allocator) -> string {
		if range, ok := resource.data_range.?; ok {
			return fmt.aprintf("%s %d-%d", resource.url, range[0], range[1], allocator = allocator)
		}
		return strings.clone(resource.url, allocator)
	}

	// FNV-1a over `parts`.
	@(private = "file", require_results)
	fnv :: proc(parts: [][]u8) -> u64 {
		hash := u64(0xcbf2_9ce4_8422_2325)
		for part in parts {
			for byte_ in part {
				hash = (hash ~ u64(byte_)) * 0x0100_0000_01b3
			}
			// Parts that run together differently hash differently.
			hash = (hash ~ 0xff) * 0x0100_0000_01b3
		}
		return hash
	}

	// Nanobytes: bytes times 10^9, so that a bandwidth in bytes per second
	// over nanoseconds moves whole units.
	@(private = "file")
	NANO :: u128(1_000_000_000)

	// A transfer the network carries. Its answer's memory is from an allocator
	// that `in_flight_destroy` takes.
	@(private)
	In_Flight :: struct {
		// In the order the transfers started.
		seq:        u64,
		transfer:   mln_engine.Transfer, // Owned.
		// When its answer's first byte comes, in nanoseconds of the network's
		// clock.
		first_byte: u64,
		// nil fails it with a connection error then.
		answer:     Maybe(Answer), // Owned.
		// Whether its first byte has come.
		receiving:  bool,
		// Its wire bytes, and those still to come, in nanobytes.
		size:       u128,
		left:       u128,
	}

	// Frees the transfer, which goes unanswered, and the answer, whose memory
	// is from `allocator`.
	@(private = "file")
	in_flight_destroy :: proc(self: ^In_Flight, allocator := context.allocator) {
		mln_engine.transfer_destroy(&self.transfer)
		if answer, ok := &self.answer.?; ok {
			answer_destroy(answer, allocator)
		}
		self^ = {}
	}

	@(private = "file", require_results)
	in_flight_received :: proc(self: ^In_Flight) -> u64 {
		return u64((self.size - self.left) / NANO)
	}

	// How a transfer ended, at a time of the network's clock.
	@(private)
	Ended :: union #no_nil {
		Answer, // Owned.
		Ended_Failed,
	}

	@(private)
	Ended_Failed :: struct {}

	// Frees the answer, if any, whose memory is from `allocator`.
	@(private = "file")
	ended_destroy :: proc(self: ^Ended, allocator := context.allocator) {
		switch &ended in self {
		case Answer:
			answer_destroy(&ended, allocator)
		case Ended_Failed:
		}
		self^ = {}
	}

	// What the network carries. Make it with `state_make`; free it with
	// `state_destroy`.
	@(private)
	State :: struct {
		// The network's clock, in nanoseconds.
		now:         u64,
		profile:     Profile,
		// When the faults' clock started (`network_begin_faults`); no fault
		// happens before.
		faults_from: Maybe(u64),
		// Transfers started since the last advance, at `now`.
		started:     [dynamic]mln_engine.Transfer, // Owned.
		seq:         u64,
		flight:      [dynamic]In_Flight, // Owned.
		// Transfers that ended, for `network_pump`, with when and in which
		// order.
		ended:       [dynamic]State_Ended, // Owned.
		// Transfers per resource (`key`), and the resources whose last
		// transfer failed or brought data. Each owns its keys.
		attempts:    map[string]u64,
		failed:      map[string]struct{},
		brought:     map[string]struct{},
		counts:      Counts,
		allocator:   runtime.Allocator,
	}

	// A transfer that ended: when, and its `In_Flight.seq`.
	@(private)
	State_Ended :: struct {
		at:       u64,
		seq:      u64,
		transfer: mln_engine.Transfer, // Owned.
		outcome:  Ended, // Owned.
	}

	// Adds `name` to `set`. Takes ownership of `name`, from the set's
	// allocator, and frees it if the set has it.
	@(private = "file")
	string_set_insert :: proc(set: ^map[string]struct{}, name: string) {
		if name in set {
			delete(name, set.allocator)
			return
		}
		set[name] = {}
	}

	// Removes `name` from `set`, and frees the set's own copy of it.
	@(private = "file")
	string_set_remove :: proc(set: ^map[string]struct{}, name: string) {
		removed, _ := delete_key(set, name)
		delete(removed, set.allocator)
	}

	// The transport of the online file source: it takes each transfer, and
	// `network_advance` carries it.
	//
	// `&self.transport` is the engine's `Transport` of it, which shares the one
	// reference count. Crosses threads.
	@(private)
	Simulator :: struct {
		using arc:   support.Arc,
		transport:   mln_engine.Transport,
		origin:      ^Network_Origin, // Strong.
		state_mutex: sync.Mutex,
		state:       State, // guarded by state_mutex. Owned.
	}

	@(private = "file")
	simulator_destroy :: proc(self: ^Simulator) {
		network_origin_release(self.origin)
		state_destroy(&self.state)
	}

	@(private = "file", rodata)
	simulator_vtable := mln_engine.Transport_VTable {
		start = simulator_start,
	}

	// `Transport_VTable.start` of a `Simulator`. Takes ownership of `transfer`.
	@(private = "file")
	simulator_start :: proc(transport: ^mln_engine.Transport, transfer: mln_engine.Transfer) {
		self := container_of(transport, Simulator, "transport")
		// What the transfer is, its answer and its faults are found when
		// the network advances, outside the frame's work.
		sync.guard(&self.state_mutex)
		append(&self.state.started, transfer)
	}

	// Returns memory from `allocator`, which what the state takes in later also
	// uses; free it with `state_destroy`.
	@(private, require_results)
	state_make :: proc(profile: Profile, allocator := context.allocator) -> State {
		return {
			profile = profile,
			started = make([dynamic]mln_engine.Transfer, allocator),
			flight = make([dynamic]In_Flight, allocator),
			ended = make([dynamic]State_Ended, allocator),
			attempts = make(map[string]u64, allocator),
			failed = make(map[string]struct{}, allocator),
			brought = make(map[string]struct{}, allocator),
			allocator = allocator,
		}
	}

	// Frees the state and its transfers, which go unanswered.
	@(private)
	state_destroy :: proc(self: ^State) {
		support.destroy_list(&self.started, mln_engine.transfer_destroy)
		support.destroy_list(&self.flight, in_flight_destroy, self.allocator)
		for &ended in self.ended {
			mln_engine.transfer_destroy(&ended.transfer)
			ended_destroy(&ended.outcome, self.allocator)
		}
		delete(self.ended)
		for name in self.attempts {
			delete(name, self.allocator)
		}
		delete(self.attempts)
		for name in self.failed {
			delete(name, self.allocator)
		}
		delete(self.failed)
		for name in self.brought {
			delete(name, self.allocator)
		}
		delete(self.brought)
		self^ = {}
	}

	// From when until when the outage lasts, on the network's clock; `ok` is
	// false without one, and before the faults' clock starts.
	@(private = "file", require_results)
	state_outage :: proc(self: ^State) -> (from, until: u64, ok: bool) {
		outage := self.profile.outage.? or_return
		origin := self.faults_from.? or_return
		return origin + u64(outage.from), origin + u64(outage.until), true
	}

	@(private = "file", require_results)
	state_in_outage :: proc(self: ^State, at: u64) -> bool {
		from, until := state_outage(self) or_return
		return from <= at && at < until
	}

	// Whether the `attempt`th transfer of resource `url` (`key`) draws a fault
	// of `rate` thousandths, of the kind `salt` names. The draw depends on the
	// transfer alone, so that a change in what else the map requests, or in
	// what order, doesn't move the faults.
	@(private, require_results)
	state_draws :: proc(self: ^State, url: string, attempt: u64, salt: u8, rate: u64) -> bool {
		if self.faults_from == nil {
			return false
		}
		seed_, attempt_ := transmute([8]u8)u64le(SEED), transmute([8]u8)u64le(attempt)
		salt_ := [1]u8{salt}
		return fnv({seed_[:], transmute([]u8)url, attempt_[:], salt_[:]}) % 1000 < rate
	}

	// Ends `flight` at `at`. Takes ownership of `flight` and `ended`, whose
	// answers are from the state's allocator.
	@(private = "file")
	state_end :: proc(self: ^State, at: u64, flight: In_Flight, ended: Ended) {
		flight := flight
		url := key(mln_engine.transfer_resource(&flight.transfer), self.allocator)
		ended := ended
		switch &how in ended {
		case Answer:
			self.counts.bytes += how.wire
			if how.status >= 500 || how.status == 429 {
				self.counts.wasted += how.wire
				string_set_insert(&self.failed, url)
			} else {
				string_set_remove(&self.failed, url)
				if how.status == 200 || how.status == 206 {
					string_set_insert(&self.brought, url)
				} else {
					delete(url, self.allocator)
				}
			}
		case Ended_Failed:
			received := in_flight_received(&flight)
			self.counts.bytes += received
			self.counts.wasted += received
			string_set_insert(&self.failed, url)
		}
		append(&self.ended, State_Ended{at, flight.seq, flight.transfer, ended})
		flight.transfer = {}
		in_flight_destroy(&flight, self.allocator)
	}

	// Takes in the transfers started since the last advance.
	@(private = "file")
	state_take_started :: proc(self: ^State, origin: ^Network_Origin) {
		profile := self.profile
		rtt := u64(profile.rtt)
		started := self.started
		defer delete(started)
		self.started = make([dynamic]mln_engine.Transfer, self.allocator)
		for &transfer in started {
			self.counts.requests += 1
			if mln_engine.transfer_is_cancelled(&transfer) {
				self.counts.cancelled += 1
				mln_engine.transfer_destroy(&transfer)
				continue
			}
			url := key(mln_engine.transfer_resource(&transfer), self.allocator)
			defer delete(url, self.allocator)
			if url not_in self.attempts {
				self.attempts[strings.clone(url, self.allocator)] = 0
			}
			self.attempts[url] += 1
			attempt := self.attempts[url]
			if url in self.failed {
				self.counts.retries += 1
			}
			if url in self.brought {
				self.counts.refetches += 1
			}
			// An answer without headers and body.
			refusal :: proc(status: u16, allocator: runtime.Allocator) -> Answer {
				return {
					status = status,
					headers = make([dynamic]Answer_Header, allocator),
					body = make([dynamic]u8, allocator),
					wire = HEADER_BYTES,
				}
			}
			answer: Maybe(Answer)
			if state_draws(self, url, attempt, 0, profile.failures) {
				answer = nil
			} else if state_draws(self, url, attempt, 1, profile.server_errors) {
				answer = refusal(503, self.allocator)
			} else if state_draws(self, url, attempt, 2, profile.server_errors) {
				answer = refusal(429, self.allocator)
			} else {
				answer = network_origin_answer(origin, mln_engine.transfer_resource(&transfer), self.allocator)
			}
			size := u128((answer.? or_else {}).wire) * NANO
			self.seq += 1
			append(
				&self.flight,
				In_Flight {
					seq = self.seq,
					transfer = transfer,
					first_byte = self.now + rtt,
					answer = answer,
					receiving = false,
					size = size,
					left = size,
				},
			)
			transfer = {}
		}
	}

	// Ends what ends at `at`: every transfer at an outage's start, a
	// transfer whose first byte comes during an outage or that drew a
	// failure, and a transfer whose last byte came.
	@(private = "file")
	state_events_at :: proc(self: ^State, at: u64) {
		if from, _, ok := state_outage(self); ok && from == at {
			flights := self.flight
			defer delete(flights)
			self.flight = make([dynamic]In_Flight, self.allocator)
			for flight in flights {
				state_end(self, at, flight, Ended_Failed{})
			}
		}
		unlimited := self.profile.bandwidth == nil
		down := state_in_outage(self, at)
		index := 0
		for index < len(self.flight) {
			flight := &self.flight[index]
			if !flight.receiving && flight.first_byte == at {
				if flight.answer == nil || down {
					failed := flight^
					ordered_remove(&self.flight, index)
					state_end(self, at, failed, Ended_Failed{})
					continue
				}
				flight.receiving = true
			}
			if flight.receiving && unlimited {
				flight.left = 0
			}
			if flight.receiving && flight.left == 0 {
				done := flight^
				ordered_remove(&self.flight, index)
				answer, answered := done.answer.?
				ensure(answered, "an answer")
				done.answer = nil
				state_end(self, at, done, answer)
				continue
			}
			index += 1
		}
	}

	// Carries the transfers to `to`.
	@(private = "file")
	state_advance :: proc(self: ^State, origin: ^Network_Origin, to: u64) {
		{
			flights := self.flight
			defer delete(flights)
			self.flight = make([dynamic]In_Flight, self.allocator)
			for &flight in flights {
				if mln_engine.transfer_is_cancelled(&flight.transfer) {
					self.counts.cancelled += 1
					received := in_flight_received(&flight)
					self.counts.bytes += received
					self.counts.wasted += received
					in_flight_destroy(&flight, self.allocator)
				} else {
					append(&self.flight, flight)
				}
			}
		}
		state_take_started(self, origin)
		bandwidth_, limited := self.profile.bandwidth.?
		bandwidth := u128(bandwidth_)
		at := self.now
		for {
			state_events_at(self, at)
			if at >= to {
				break
			}
			receiving: u128
			least: u128 // the fewest nanobytes left of a transfer receiving
			next := to
			for flight in self.flight {
				if flight.receiving {
					least = flight.left if receiving == 0 else min(least, flight.left)
					receiving += 1
				} else {
					next = min(next, flight.first_byte)
				}
			}
			if limited && receiving > 0 {
				// When the first of the transfers receiving has its last byte.
				next = min(next, at + u64(support.div_ceil(least * receiving, bandwidth)))
			}
			if from, _, ok := state_outage(self); ok && from > at {
				next = min(next, from)
			}
			if limited && receiving > 0 {
				each := bandwidth * u128(next - at) / receiving
				for &flight in self.flight {
					if flight.receiving {
						flight.left -= min(flight.left, each)
					}
				}
			}
			at = next
		}
		self.now = to
		slice.stable_sort_by_cmp(self.ended[:], proc(a, b: State_Ended) -> slice.Ordering {
			order := slice.cmp(a.at, b.at)
			return order if order != .Equal else slice.cmp(a.seq, b.seq)
		})
	}

	// The network, and the online file source over it. A movable value; free it
	// with `network_destroy`.
	@(private)
	Network :: struct {
		simulator: ^Simulator, // Strong.
		driver:    mln_engine.Online_Driver, // Owned.
		source:    ^mln_engine.File_Source, // Strong.
	}

	// A network over `profile` to `server`, its clock at zero.
	//
	// Takes ownership of `server`, a strong reference. Returns memory from
	// `allocator`; free it with `network_destroy`.
	@(private, require_results)
	network_make :: proc(server: ^Server, profile: Profile, allocator := context.allocator) -> Network {
		return network_to(&server.network_origin, profile, allocator)
	}

	// Takes ownership of `origin`, a strong reference. Returns memory from
	// `allocator`; free it with `network_destroy`.
	@(private, require_results)
	network_to :: proc(origin: ^Network_Origin, profile: Profile, allocator := context.allocator) -> Network {
		simulator := support.arc_create(
			Simulator{origin = origin, state = state_make(profile, allocator)},
			simulator_destroy,
			allocator,
		)
		simulator.transport = {
			owner  = &simulator.arc,
			vtable = &simulator_vtable,
		}
		Captures :: struct {
			base:      time.Tick,
			simulator: ^Simulator, // Strong.
		}
		captures := Captures {
			base      = mln_style.clock_now(nil),
			simulator = support.arc_clone(simulator),
		}
		clock: mln_engine.Simulated_Network_Clock = support.arc_closure_create(
			captures,
			proc(env: rawptr) -> time.Tick {
				captures := (^Captures)(env)
				sync.guard(&captures.simulator.state_mutex)
				return time.tick_add(captures.base, time.Duration(captures.simulator.state.now))
			},
			proc(env: ^Captures) {
				support.arc_release(env.simulator)
			},
			allocator,
		)
		status := support.arc_create(
			mln_engine.network_status_make(allocator),
			mln_engine.network_status_destroy,
			allocator,
		)
		transport := mln_engine.transport_retain(&simulator.transport)
		source, driver := mln_engine.online_file_source(status, transport, clock, allocator)
		support.arc_release(status)
		return {simulator = simulator, driver = driver, source = &source.file_source}
	}

	@(private)
	network_destroy :: proc(self: ^Network) {
		support.arc_release(self.simulator)
		mln_engine.online_driver_destroy(&self.driver)
		mln_engine.file_source_release(self.source)
		self^ = {}
	}

	// A loader over the network, and `cache` before it unless it is nil,
	// reading on `pool`.
	//
	// Takes a handle of its own to `pool`, and ownership of `cache`, a strong
	// reference. Returns a strong reference to memory from `allocator`; release
	// it with `mln_engine.file_source_release`.
	@(private, require_results)
	network_file_source :: proc(
		self: ^Network,
		pool: ^mln_engine.Pool,
		cache: ^mln_engine.Cache,
		allocator := context.allocator,
	) -> ^mln_engine.File_Source {
		builder_ := mln_engine.loader_builder(pool, allocator)
		builder_ = mln_engine.loader_builder_network(builder_, mln_engine.file_source_retain(self.source))
		if cache != nil {
			builder_ = mln_engine.loader_builder_database(builder_, cache)
		}
		return &mln_engine.loader_builder_build(builder_).file_source
	}

	// The online file source over the network, as an application hands its
	// database for offline downloads: a new strong reference, freed with
	// `mln_engine.file_source_release`.
	@(private, require_results)
	network_online :: proc(self: ^Network) -> ^mln_engine.File_Source {
		return mln_engine.file_source_retain(self.source)
	}

	// Carries the transfers from now on over `profile`.
	@(private)
	network_set_profile :: proc(self: ^Network, profile: Profile) {
		sync.guard(&self.simulator.state_mutex)
		self.simulator.state.profile = profile
	}

	// Starts the faults' clock: failures and outages happen from now on.
	@(private)
	network_begin_faults :: proc(self: ^Network) {
		sync.guard(&self.simulator.state_mutex)
		state := &self.simulator.state
		state.faults_from = state.now
	}

	// Moves the network's clock a frame on, and carries the transfers to
	// then. Their answers wait for `network_pump`.
	@(private)
	network_advance :: proc(self: ^Network) {
		sync.guard(&self.simulator.state_mutex)
		state := &self.simulator.state
		to := state.now + FRAME
		state_advance(state, self.simulator.origin, to)
	}

	// Hands the transfers that ended to the online file source, and runs
	// it: its requests, cancellations and deadlines. Returns whether it
	// had anything to do.
	@(private)
	network_pump :: proc(self: ^Network) -> bool {
		sync.mutex_lock(&self.simulator.state_mutex)
		allocator := self.simulator.state.allocator
		ended := self.simulator.state.ended
		self.simulator.state.ended = make([dynamic]State_Ended, allocator)
		sync.mutex_unlock(&self.simulator.state_mutex)
		defer delete(ended)
		delivered := len(ended) > 0
		for entry in ended {
			switch how in entry.outcome {
			case Answer:
				mln_engine.transfer_respond(entry.transfer, how.status, how.headers, how.body, allocator)
			case Ended_Failed:
				mln_engine.transfer_fail(entry.transfer, "the network is down")
			}
		}
		return mln_engine.online_driver_run(&self.driver) || delivered
	}

	// What has gone over the network so far, the bytes of the transfers
	// still receiving included.
	@(private, require_results)
	network_counts :: proc(self: ^Network) -> Counts {
		sync.guard(&self.simulator.state_mutex)
		state := &self.simulator.state
		receiving: u64
		for &flight in state.flight {
			receiving += in_flight_received(&flight)
		}
		counts := state.counts
		counts.bytes += receiving
		return counts
	}

	// Whether no transfer is in flight.
	@(private, require_results)
	network_is_idle :: proc(self: ^Network) -> bool {
		sync.guard(&self.simulator.state_mutex)
		state := &self.simulator.state
		return len(state.started) == 0 && len(state.flight) == 0 && len(state.ended) == 0
	}
}
